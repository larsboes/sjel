import AppKit
import Foundation
import Observation
import OSLog

private struct MobileDeployTargets: Decodable, Sendable {
    struct Device: Decodable, Sendable {
        let name: String
        let udid: String
    }

    let phone: Device?
    let watch: Device?
}

@MainActor
@Observable
final class AppUpdateChecker {
    var updateAvailable = false
    var readyToInstall: Bool { readyBuild != nil }
    var statusMessage: String?
    var updatePhase: String?
    var isUpdating = false
    var isDeployingIOS = false
    var iosDeployStatus: String?
    private(set) var deviceDiscoveryError: String?
    var availablePhoneName: String? { mobileDevices?.phone?.name }
    var availableWatchName: String? { mobileDevices?.watch?.name }
    var lastError: String?

    var shouldShowBanner: Bool {
        isUpdating || lastError != nil || (updateAvailable && dismissedChange != latestChange)
    }

    struct RepoFingerprint: Equatable, Sendable {
        let mainRef: String?
        let packedRefsMTime: TimeInterval?
        let packedRefsSize: Int?
        let receipt: String?
    }

    private var mobileDevices: MobileDeployTargets?
    private(set) var isDiscoveringDevices = false
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Sjel", category: "BuildsAndDevices")
    private let installedAt: TimeInterval
    private let installedCommit: String
    /// The newest app commit on main, or the ready release. Dismissing the banner hides it until this changes.
    private var latestChange: String?
    private var dismissedChange: String?
    private var readyBuild: MacBuildArtifact?
    private var monitorTask: Task<Void, Never>?
    private var isChecking = false
    private var lastFingerprint: RepoFingerprint?

    private let willRelaunch: (UUID) -> Void

    init(willRelaunch: @escaping (UUID) -> Void) {
        self.willRelaunch = willRelaunch
        let info = Bundle.main.infoDictionary
        if let ts = info?["SjelBuildTimestamp"] as? TimeInterval {
            self.installedAt = ts
        } else if let exe = Bundle.main.executableURL,
                  let attrs = try? FileManager.default.attributesOfItem(atPath: exe.path),
                  let mdate = attrs[.modificationDate] as? Date {
            self.installedAt = mdate.timeIntervalSince1970
        } else {
            self.installedAt = Date().timeIntervalSince1970
        }
        installedCommit = info?["SjelCommit"] as? String ?? ""

        startMonitoring()
    }

    func startMonitoring() {
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.checkForUpdates()
                try? await Task.sleep(for: .seconds(180), tolerance: .seconds(30))
            }
        }
    }

    func checkForUpdates(force: Bool = false) {
        Task { await refreshUpdateState(force: force) }
    }

    /// Cheap filesystem stamp of `main` and the built-app receipt so idle checks skip spawning Python
    /// when nothing in git or `.build/built-app` changed.
    nonisolated static func readFingerprint(repoRoot: URL = SjelPaths.repoRoot, releaseMacProject: URL = SjelPaths.releaseMacProject) -> RepoFingerprint {
        let gitDir = repoRoot.appending(path: ".git")
        let mainRef = (try? String(contentsOf: gitDir.appending(path: "refs/heads/main"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let packedURL = gitDir.appending(path: "packed-refs")
        let packedValues = try? packedURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let receipt = try? String(contentsOf: releaseMacProject.appending(path: ".build/built-app"), encoding: .utf8)
        return RepoFingerprint(
            mainRef: mainRef,
            packedRefsMTime: packedValues?.contentModificationDate?.timeIntervalSinceReferenceDate,
            packedRefsSize: packedValues?.fileSize,
            receipt: receipt
        )
    }

    /// Reads the finished work on main and the built release off the main actor. Returns a release that is ready to install.
    /// Unfinished files and other branches never count.
    @discardableResult
    private func refreshUpdateState(force: Bool = false) async -> MacBuildArtifact? {
        guard !isChecking else { return readyBuild }
        isChecking = true
        defer { isChecking = false }

        let previousFingerprint = lastFingerprint
        let bundleID = Bundle.main.bundleIdentifier
        let (installedAt, installedCommit) = (installedAt, installedCommit)
        let outcome = await Task.detached(priority: .utility) { () -> (skipped: Bool, fingerprint: RepoFingerprint, artifact: MacBuildArtifact?, changes: [String]?) in
            let fingerprint = Self.readFingerprint()
            if !force, let previousFingerprint, fingerprint == previousFingerprint {
                return (true, fingerprint, nil, [])
            }
            let changes = Self.pendingChanges(since: installedCommit)
            guard let bundleID,
                  let artifact = MacBuildArtifact.read(in: SjelPaths.releaseMacProject, bundleID: bundleID),
                  artifact.builtAt > installedAt else { return (false, fingerprint, nil, changes) }
            return (false, fingerprint, artifact, changes)
        }.value
        guard !outcome.skipped else { return readyBuild }
        // After a failed check the next one runs again, also without a change.
        lastFingerprint = outcome.changes == nil ? nil : outcome.fingerprint
        let artifact = outcome.artifact
        let changes = outcome.changes ?? []
        readyBuild = artifact
        updateAvailable = artifact != nil || !changes.isEmpty
        latestChange = artifact?.release ?? changes.first
        statusMessage = artifact.map { "Sjel \($0.release) is ready to install" }
            ?? (changes.isEmpty ? nil : changes.count == 1 ? "1 finished change to release" : "\(changes.count) finished changes to release")
        return artifact
    }

    /// The app commits on main that the installed build does not have, newest first.
    nonisolated private static func pendingChanges(since commit: String) -> [String]? {
        let arguments = [SjelPaths.releaseTool.path, "--pending"] + (commit.isEmpty ? [] : [commit])
        guard let result = try? Subprocess.run("/usr/bin/python3", arguments: arguments, in: SjelPaths.repoRoot),
              result.exitCode == 0 else { return nil }
        return result.stdoutText.split(whereSeparator: \.isNewline).map(String.init)
    }

    func dismissBanner() {
        lastError = nil
        dismissedChange = latestChange
    }

    func refreshDevices() async {
        guard !isDiscoveringDevices else { return }
        isDiscoveringDevices = true
        defer { isDiscoveringDevices = false }
        log.info("Discovering connected iPhone and Watch")
        let script = SjelPaths.mobileProject.appending(path: "device_discovery.py")
        let (devices, error) = await Task.detached(priority: .utility) { () -> (MobileDeployTargets?, String?) in
            do {
                let result = try Subprocess.run("/usr/bin/python3", arguments: [script.path])
                guard result.exitCode == 0 else {
                    let message = result.stderrText.split(whereSeparator: \.isNewline).last
                        ?? result.stdoutText.split(whereSeparator: \.isNewline).last
                    return (nil, message.map(String.init) ?? "Couldn’t check devices.")
                }
                return (try JSONDecoder().decode(MobileDeployTargets.self, from: result.stdout), nil)
            } catch {
                return (nil, "Couldn’t check devices. Check Xcode and the Sjel source checkout.")
            }
        }.value
        mobileDevices = devices
        deviceDiscoveryError = error
    }

    /// True after a deploy that reached the iPhone but not the Watch (for example a locked Watch).
    var watchRetryAvailable: Bool { iosDeployStatus?.contains("Apple Watch") == true && iosDeployStatus?.contains("error") == true }

    /// Installs on the iPhone, and on the Watch too when one is reachable. `deploy.sh` decides.
    func deployToPhone() {
        guard mobileDevices?.phone != nil else { return }
        requestRelease(.phone)
    }

    /// Installs the Watch app from the last iPhone build, without building again.
    func deployWatchOnly() {
        guard !isDeployingIOS, !isUpdating else { return }
        Task { _ = await runDeploy(plan: nil) }
    }

    /// iPhone (and Watch) first, then the Mac, because installing the Mac app relaunches Sjel.
    func deployEverywhere() {
        requestRelease(mobileDevices?.phone == nil ? .mac : .both)
    }

    func rebuildAndRelaunch() {
        requestRelease(.mac)
    }

    private enum Target {
        case mac, phone, both

        var arguments: [String] {
            switch self {
            case .mac: ["--mac"]
            case .phone: ["--phone"]
            case .both: []
            }
        }
    }

    struct ReleasePlan: Decodable, Sendable {
        let commit: String
        let details: String

        func arguments(for mode: String) -> [String] { [mode, "--expect", commit] }

        @MainActor func alert(relaunch: Bool) -> NSAlert {
            let alert = NSAlert()
            alert.messageText = "Review the Sjel update"
            alert.informativeText = "Sjel checks the commit again before building."
            let scroll = NSTextView.scrollableTextView()
            scroll.frame.size = NSSize(width: 440, height: 240)
            if let text = scroll.documentView as? NSTextView {
                text.isEditable = false
                text.font = .preferredFont(forTextStyle: .body)
                text.string = details
            }
            alert.accessoryView = scroll
            alert.addButton(withTitle: relaunch ? "Update & Relaunch" : "Deploy")
            alert.addButton(withTitle: "Cancel")
            return alert
        }
    }

    /// Preview only on demand. Polling for changes must not hash the checkout or start Xcode tools.
    private func requestRelease(_ target: Target) {
        guard !isUpdating, !isDeployingIOS else { return }
        isUpdating = true
        lastError = nil
        updatePhase = "Checking the release plan…"
        Task {
            if target == .mac, let ready = await refreshUpdateState(force: true) {
                installMac(ready: ready, plan: nil)
                return
            }
            let plan = await confirmRelease(target)
            isUpdating = false
            updatePhase = nil
            guard let plan else {
                if target == .phone, let error = lastError {
                    iosDeployStatus = error
                    lastError = nil
                }
                return
            }
            if target != .mac {
                _ = await runDeploy(plan: plan)
            }
            if target != .phone {
                isUpdating = true
                updatePhase = "Checking the Mac build…"
                let ready = await refreshUpdateState(force: true)
                installMac(ready: ready?.commit == plan.commit ? ready : nil, plan: plan)
            }
        }
    }

    private func confirmRelease(_ target: Target) async -> ReleasePlan? {
        let arguments = ["--plan-json"] + target.arguments
        do {
            let result = try await Task.detached(priority: .utility) {
                try Subprocess.run(SjelPaths.releaseTool.path, arguments: arguments, in: SjelPaths.repoRoot)
            }.value
            guard result.exitCode == 0 else {
                let reason = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                lastError = reason.isEmpty ? "Couldn’t preview the release." : reason
                return nil
            }
            let plan = try JSONDecoder().decode(ReleasePlan.self, from: result.stdout)
            let alert = plan.alert(relaunch: target != .phone)
            let response: NSApplication.ModalResponse
            if let window = NSApp.mainWindow, window.isVisible, window.attachedSheet == nil {
                response = await alert.beginSheetModal(for: window)
            } else {
                response = alert.runModal()
            }
            return response == .alertFirstButtonReturn ? plan : nil
        } catch {
            lastError = "Couldn’t preview the release: \(error.localizedDescription)"
            return nil
        }
    }

    /// A Watch retry uses the last phone build and needs no release.
    private func runDeploy(plan: ReleasePlan?) async -> Bool {
        let watchOnly = plan == nil
        let phone = mobileDevices?.phone
        let watch = mobileDevices?.watch
        isDeployingIOS = true
        iosDeployStatus = watchOnly ? "Installing on Apple Watch…"
            : watch == nil ? "Building & deploying to iPhone…" : "Building & deploying to iPhone + Watch…"
        let directory = watchOnly ? SjelPaths.releaseMobileProject : SjelPaths.repoRoot
        let (tool, arguments) = if let plan {
            (SjelPaths.releaseTool.path, plan.arguments(for: "--phone"))
        } else {
            ("/bin/bash", ["deploy.sh", "--watch-only"])
        }
        var environment = ProcessInfo.processInfo.environment
        if let phone { environment["IOS_UDID"] = phone.udid }
        if let watch { environment["WATCH_UDID"] = watch.udid }
        let deployEnvironment = environment
        let outcome = await Task.detached { () -> (Bool, String) in
            do {
                let result = try Subprocess.run(tool, arguments: arguments, in: directory,
                                                environment: deployEnvironment, capture: .combined)
                return result.exitCode == 0
                    ? (true, Self.deploySuccess(result.stdoutText))
                    : (false, Self.deployFailure(result.stdoutText))
            } catch {
                return (false, error.localizedDescription)
            }
        }.value
        isDeployingIOS = false
        iosDeployStatus = outcome.1
        return outcome.0
    }

    private func installMac(ready selected: MacBuildArtifact?, plan: ReleasePlan?) {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            isUpdating = false
            lastError = "Couldn’t identify the installed app."
            return
        }
        isUpdating = true
        let macDir = SjelPaths.releaseMacProject
        let pid = ProcessInfo.processInfo.processIdentifier

        Task {
            updatePhase = selected == nil ? "Checking & building the release…" : "Installing & relaunching…"
            let failure = await Task.detached(priority: .utility) { () -> String? in
                func run(_ tool: String, _ arguments: [String], in directory: URL, failure: String) throws -> String? {
                    let result = try Subprocess.run(tool, arguments: arguments, in: directory, capture: .combined)
                    guard result.exitCode != 0 else { return nil }
                    let combined = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !combined.isEmpty {
                        let logURL = URL.homeDirectory.appending(path: "Library/Logs/sjel-update.log")
                        try? combined.write(to: logURL, atomically: true, encoding: .utf8)
                    }
                    let lines = combined.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                    // The last error line is the release tool's own summary.
                    let cause = lines.last { $0.localizedCaseInsensitiveContains("error:") }
                        ?? lines.last { !$0.isEmpty }
                    return cause ?? "\(failure) (exit \(result.exitCode))"
                }

                do {
                    let artifact: MacBuildArtifact
                    if let selected {
                        artifact = selected
                    } else {
                        guard let plan else { return "Missing release plan." }
                        if let message = try run(SjelPaths.releaseTool.path, plan.arguments(for: "--build"), in: SjelPaths.repoRoot,
                                                 failure: "Release failed") { return message }
                        guard let built = MacBuildArtifact.read(in: macDir, bundleID: bundleID), built.commit == plan.commit else {
                            return "The release finished without a ready Sjel app."
                        }
                        artifact = built
                    }
                    await MainActor.run { self.updatePhase = "Installing & relaunching…" }
                    if let message = try run("/bin/bash", artifact.relaunchArguments(after: pid), in: macDir, failure: "Couldn’t schedule the update") {
                        return message
                    }
                    await MainActor.run { self.willRelaunch(artifact.id) }
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let failure {
                isUpdating = false
                updatePhase = nil
                checkForUpdates()
                lastError = failure
            } else {
                NSApp.terminate(nil)
            }
        }
    }

    /// The line to show for a failed deploy. xcodebuild prints the device list after its error,
    /// so the last line names a device, not the cause. The full output goes to a log file.
    /// The last "Installed …" line of `deploy.sh` says whether the Watch was included.
    nonisolated static func deploySuccess(_ output: String) -> String {
        output.components(separatedBy: .newlines)
            .last { $0.hasPrefix("Installed on") } ?? "Installed"
    }

    nonisolated static func deployFailure(_ output: String) -> String {
        let logPath = "Library/Logs/sjel-deploy.log"
        let log = URL.homeDirectory.appending(path: logPath)
        try? output.write(to: log, atomically: true, encoding: .utf8)
        let lines = output.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let cause = lines.last { $0.hasPrefix("error: Apple Watch is locked") }
            ?? lines.last { $0.hasPrefix("error: iPhone installed,") }
            ?? lines.first { $0.localizedCaseInsensitiveContains("error:") }
            ?? lines.last { !$0.isEmpty }
            ?? "Deploy failed"
        return cause + " (log: ~/\(logPath))"
    }
}
