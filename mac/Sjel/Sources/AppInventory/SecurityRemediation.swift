import Foundation
import SwiftUI
import SjelKit

/// Typed, allowlisted remediation action previewed and applied natively through Sjel.
enum SecurityRemediationAction: Identifiable, Sendable {
    case filePerms(path: String)
    case pkgConfig(target: String, label: String)
    case autoHarden
    case launchAgentBootout(path: String, label: String)
    case trashLaunchAgent(path: String, label: String)
    case trashApp(name: String, path: String)
    case brewUpgrade(packages: [String], impactNotes: [String] = [])
    case brewUninstall(packages: [String], isCask: Bool, impactNotes: [String] = [])
    case brewAutoremove
    case brewInstall(package: String, isCask: Bool)
    case uvToolUpgrade(tool: String?) // nil = --all
    case uvToolUninstall(tool: String)
    case uvPythonUninstall(key: String)
    case npmGlobalAction(package: String, uninstall: Bool)
    case bunGlobalAction(package: String, uninstall: Bool)
    case projectUpdate(projectPath: String, projectName: String, packages: [String], impactNotes: [String] = [])
    case cleanProjectCaches(projectPath: String, projectName: String)
    /// Every pending project update up to `maxRisk`, planned and applied by `remediate.py update-all`.
    /// `project` limits it to one overview project; `projectPaths` scopes the follow-up scan.
    case updateAll(maxRisk: String, securityOnly: Bool, project: String? = nil, brewPackages: [String] = [], projectPaths: [String])
    case driftSchedule(enable: Bool)

    var id: String {
        switch self {
        case .filePerms(let path): "file-perms:\(path)"
        case .pkgConfig(let target, _): "pkg-config:\(target)"
        case .autoHarden: "auto-harden"
        case .launchAgentBootout(let path, _): "launchagent:\(path)"
        case .trashLaunchAgent(let path, _): "launchagent-trash:\(path)"
        case .trashApp(_, let path): "trash-app:\(path)"
        case .brewUpgrade(let pkgs, _): "brew:\(pkgs.joined(separator: ","))"
        case .brewUninstall(let pkgs, let cask, _): "brew-uninstall:\(cask):\(pkgs.joined(separator: ","))"
        case .brewAutoremove: "brew-autoremove"
        case .brewInstall(let pkg, let cask): "brew-install:\(cask):\(pkg)"
        case .uvToolUpgrade(let tool): "uv-tool-upgrade:\(tool ?? "all")"
        case .uvToolUninstall(let tool): "uv-tool-uninstall:\(tool)"
        case .uvPythonUninstall(let key): "uv-python-uninstall:\(key)"
        case .npmGlobalAction(let pkg, let u): "npm-global:\(u):\(pkg)"
        case .bunGlobalAction(let pkg, let u): "bun-global:\(u):\(pkg)"
        case .projectUpdate(let path, _, let pkgs, _): "project:\(path):\(pkgs.joined(separator: ","))"
        case .cleanProjectCaches(let path, _): "clean-caches:\(path)"
        case .updateAll(let risk, let secOnly, let project, let brew, _): "update-all:\(risk):\(secOnly):\(project ?? "*"):\(brew.count)"
        case .driftSchedule(let enable): "drift-schedule:\(enable)"
        }
    }

    var title: String {
        switch self {
        case .filePerms(let path): "Restrict permissions: \(path)"
        case .pkgConfig(_, let label): "Apply guardrails: \(label)"
        case .autoHarden: "Auto-Harden Safe Mac Settings"
        case .launchAgentBootout(_, let label): "Unload LaunchAgent: \(label)"
        case .trashLaunchAgent(_, let label): "Unload & Trash LaunchAgent: \(label)"
        case .trashApp(let name, _): "Move App to Trash: \(name)"
        case .brewUpgrade(let pkgs, _): "Upgrade Homebrew (\(pkgs.count))"
        case .brewUninstall(let pkgs, let cask, _): "Uninstall \(cask ? "Cask" : "Formula"): \(pkgs.joined(separator: ", "))"
        case .brewAutoremove: "Remove Orphan Homebrew Dependencies"
        case .brewInstall(let pkg, let cask): "Install \(cask ? "Cask" : "Formula"): \(pkg)"
        case .uvToolUpgrade(let tool): tool.map { "Upgrade uv tool: \($0)" } ?? "Upgrade All uv Tools"
        case .uvToolUninstall(let tool): "Uninstall uv tool: \(tool)"
        case .uvPythonUninstall(let key): "Uninstall uv Python: \(key)"
        case .npmGlobalAction(let pkg, let u): u ? "Uninstall global npm: \(pkg)" : "Upgrade global npm: \(pkg)"
        case .bunGlobalAction(let pkg, let u): u ? "Uninstall global Bun: \(pkg)" : "Upgrade global Bun: \(pkg)"
        case .projectUpdate(_, let name, let pkgs, _):
            pkgs.isEmpty ? "Update \(name)" : "Update \(name) (\(pkgs.count) pkg)"
        case .cleanProjectCaches(_, let name): "Reclaim Build Caches: \(name)"
        case .updateAll(let risk, _, let project, let brew, _):
            if let project {
                "Update \(project)\(risk == "safe" ? " (safe only)" : "")"
            } else if risk == "safe" {
                "Update All Safe\(brew.isEmpty ? "" : " (+\(brew.count) Brew)")"
            } else {
                "Update All Projects (security fixes and minor updates)"
            }
        case .driftSchedule(let enable): enable ? "Enable Daily Autopilot" : "Disable Daily Autopilot"
        }
    }

    var followUpScanScope: SecurityScanScope {
        switch self {
        case .filePerms, .pkgConfig, .autoHarden, .launchAgentBootout, .trashLaunchAgent, .driftSchedule: .posture
        case .trashApp: .apps
        case .brewUpgrade, .brewUninstall, .brewAutoremove, .brewInstall, .uvToolUpgrade, .uvToolUninstall, .uvPythonUninstall, .npmGlobalAction, .bunGlobalAction: .installed
        case .projectUpdate, .cleanProjectCaches: .repos
        case .updateAll(_, _, _, let brew, _): brew.isEmpty ? .repos : .full
        }
    }

    /// Paths for `scan.py --only repos --target`, so a follow-up scan skips unchanged repositories.
    var followUpScanTargets: [String] {
        switch self {
        case .projectUpdate(let path, _, _, _), .cleanProjectCaches(let path, _): [path]
        case .updateAll(_, _, _, let brew, let paths): brew.isEmpty ? paths : []
        default: []
        }
    }

    /// True for updates that `remediate.py` can gate on the project's own test or build script.
    var supportsSmokeTest: Bool {
        switch self {
        case .projectUpdate, .updateAll: true
        default: false
        }
    }
}

struct RemediationPreviewResult: Sendable {
    let summary: String
    let detailText: String
    let changed: Bool
    let reversibleNote: String
    var warnings: [String] = []
}

struct RemediationHistoryEntry: Identifiable, Decodable, Sendable {
    let id: String
    let action: String
    let summary: String
    let timestamp: String?
    let reversible: Bool?
    let path: String?
}

enum SecurityRemediationRunner {
    private struct RemediateJSON: Decodable {
        let id: String?
        let summary: String?
        let diff: String?
        let command: String?
        let changed: Bool?
        let applied: Bool?
        let before_mode: String?
        let after_mode: String?
        let backup_path: String?
        let installed: Bool?
        let warnings: [String]?
        let stderr: String?
        let error: String?
    }

    static func driftScheduleInstalled() async -> Bool {
        guard let data = try? await runRemediate(["schedule", "--action", "status"]),
              let parsed = try? JSONDecoder().decode(RemediateJSON.self, from: data)
        else { return false }
        return parsed.installed ?? false
    }

    private static func runRemediate(_ subArgs: [String]) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            guard let uv = AppInventoryScanner.findExecutable("uv") else {
                throw RemediationError("uv is not installed (brew install uv).")
            }
            let args = ["run", "--directory", AppInventoryScanner.securityScript.path, "remediate.py"] + subArgs
            let res = AppInventoryScanner.runProcess(uv, arguments: args)
            guard res.exitCode == 0 else {
                if let err = try? JSONDecoder().decode(RemediateJSON.self, from: res.stderr), let msg = err.error {
                    throw RemediationError(msg)
                }
                let text = res.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                throw RemediationError(text.isEmpty ? "remediate.py exited with \(res.exitCode)" : text)
            }
            return res.stdout
        }.value
    }

    private static func remediate(_ subArgs: [String]) async throws -> RemediateJSON {
        try JSONDecoder().decode(RemediateJSON.self, from: await runRemediate(subArgs))
    }

    /// Runs a package manager off the main actor. Throws its error text, or `failure` with the exit code.
    private static func runTool(_ name: String, _ arguments: [String], failure: String) async throws {
        try await Task.detached(priority: .userInitiated) {
            guard let tool = AppInventoryScanner.findExecutable(name) else {
                throw RemediationError(name == "brew" ? "Homebrew (brew) is not installed." : "\(name) is not installed.")
            }
            let res = AppInventoryScanner.runProcess(tool, arguments: arguments)
            guard res.exitCode == 0 else {
                let message = res.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                throw RemediationError(message.isEmpty ? "\(failure) (\(res.exitCode))." : message)
            }
        }.value
    }

    static func preview(_ action: SecurityRemediationAction) async throws -> RemediationPreviewResult {
        switch action {
        case .filePerms(let path):
            let parsed = try await remediate(["file-perms", "--path", path])
            let detail = "File: \(path)\nMode: \(parsed.before_mode ?? "?") → \(parsed.after_mode ?? "0o600")"
            return RemediationPreviewResult(
                summary: parsed.summary ?? action.title,
                detailText: detail,
                changed: parsed.changed ?? true,
                reversibleNote: "Previous mode is recorded in the remediation log for 1-click rollback."
            )

        case .pkgConfig(let target, _):
            let parsed = try await remediate(["pkg-config", "--target", target])
            let diff = (parsed.diff ?? "").isEmpty ? "(No changes needed — guardrails already present.)" : (parsed.diff ?? "")
            return RemediationPreviewResult(
                summary: parsed.summary ?? action.title,
                detailText: diff,
                changed: parsed.changed ?? false,
                reversibleNote: "A timestamped .bak copy is saved before modifying; revertible from History."
            )

        case .autoHarden:
            let parsed = try await remediate(["auto"])
            let diff = (parsed.diff ?? "").isEmpty ? "(All safe Tier-1 posture settings are already hardened.)" : (parsed.diff ?? "")
            return RemediationPreviewResult(
                summary: parsed.summary ?? action.title,
                detailText: diff,
                changed: parsed.changed ?? false,
                reversibleNote: "Applies only strictly allowlisted permissions and package-manager guardrails. Every file change is backed up (.bak) and individually revertible from History."
            )

        case .launchAgentBootout(let path, _):
            let parsed = try await remediate(["launchagent-bootout", "--path", path])
            return RemediationPreviewResult(
                summary: parsed.summary ?? action.title,
                detailText: "Command:\n\(parsed.command ?? "")\n\nThe plist file stays on disk and can be reloaded later with `launchctl bootstrap`.",
                changed: true,
                reversibleNote: "Non-destructive unload only; does not delete the plist."
            )

        case .trashLaunchAgent(let path, _):
            let parsed = try await remediate(["launchagent-trash", "--path", path])
            return RemediationPreviewResult(
                summary: parsed.summary ?? action.title,
                detailText: "Command:\n\(parsed.command ?? "")",
                changed: true,
                reversibleNote: "Moves the plist to ~/.Trash and logs a 1-click Rollback entry in History."
            )

        case .trashApp(let name, let path):
            let exists = FileManager.default.fileExists(atPath: path)
            return RemediationPreviewResult(
                summary: "Move \(name) to Trash",
                detailText: "Path:\n\(path)\n\nMoves the .app bundle to the macOS Trash. App preferences/caches in ~/Library are left untouched.",
                changed: exists,
                reversibleNote: "Reversible anytime via Finder's Trash (Put Back)."
            )

        case .brewUninstall(let packages, let isCask, let impactNotes):
            let clean = packages.filter { !$0.isEmpty && !$0.hasPrefix("-") }
            guard !clean.isEmpty else { throw RemediationError("No packages specified.") }
            let cmd = isCask ? "brew uninstall --cask \(clean.joined(separator: " "))" : "brew uninstall \(clean.joined(separator: " "))"
            return RemediationPreviewResult(
                summary: cmd,
                detailText: "Will run:\n\(cmd)\n\nReinstall anytime with `brew install \(isCask ? "--cask " : "")\(clean.joined(separator: " "))`.",
                changed: true,
                reversibleNote: "Non-destructive Homebrew uninstall (does not wipe user config files).",
                warnings: impactNotes
            )

        case .brewAutoremove:
            return try await Task.detached(priority: .userInitiated) {
                guard let brew = AppInventoryScanner.findExecutable("brew") else {
                    throw RemediationError("Homebrew (brew) is not installed.")
                }
                let res = AppInventoryScanner.runProcess(brew, arguments: ["autoremove", "--dry-run"])
                let output = (res.stdoutText + "\n" + res.stderrText).trimmingCharacters(in: .whitespacesAndNewlines)
                guard res.exitCode == 0 else {
                    throw RemediationError(output.isEmpty ? "brew autoremove --dry-run failed." : output)
                }
                return RemediationPreviewResult(
                    summary: "brew autoremove",
                    detailText: output.isEmpty ? "No orphan dependencies to remove." : output,
                    changed: !output.isEmpty,
                    reversibleNote: "Removes only formulae that were installed as dependencies and are no longer needed by anything."
                )
            }.value

        case .brewInstall(let package, let isCask):
            let clean = package.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, !clean.hasPrefix("-") else { throw RemediationError("Invalid Homebrew package name.") }
            let cmd = isCask ? "brew install --cask \(clean)" : "brew install \(clean)"
            return RemediationPreviewResult(
                summary: cmd,
                detailText: "Will run:\n\(cmd)\n\nTip: Run 'Audit with' an agent first if you haven't vetted this tool yet.",
                changed: true,
                reversibleNote: "Can be uninstalled cleanly anytime via Homebrew."
            )

        case .uvToolUpgrade(let tool):
            let cmd = tool.map { "uv tool upgrade \($0)" } ?? "uv tool upgrade --all"
            return RemediationPreviewResult(
                summary: cmd,
                detailText: "Will run:\n\(cmd)\n\nUpgrades isolated Python CLI tool environments managed by uv.",
                changed: true,
                reversibleNote: "Each uv tool runs in its own isolated virtualenv."
            )

        case .uvToolUninstall(let tool):
            let clean = tool.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, !clean.hasPrefix("-") else { throw RemediationError("Invalid uv tool name.") }
            return RemediationPreviewResult(
                summary: "uv tool uninstall \(clean)",
                detailText: "Will run:\nuv tool uninstall \(clean)",
                changed: true,
                reversibleNote: "Reinstall anytime with `uv tool install \(clean)`."
            )

        case .uvPythonUninstall(let key):
            guard !key.isEmpty, !key.hasPrefix("-") else { throw RemediationError("Invalid uv Python key.") }
            return RemediationPreviewResult(
                summary: "uv python uninstall \(key)",
                detailText: "Will run:\nuv python uninstall \(key)\n\nA project or tool that needs this version downloads it again on its next run; a uv tool or virtualenv built on it stops working until you reinstall or recreate it.",
                changed: true,
                reversibleNote: "Reinstall anytime with `uv python install \(key)`."
            )

        case .npmGlobalAction(let package, let uninstall):
            let clean = package.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, !clean.hasPrefix("-") else { throw RemediationError("Invalid npm package name.") }
            let cmd = uninstall ? "npm uninstall -g \(clean)" : "npm install -g \(clean)@latest"
            return RemediationPreviewResult(
                summary: cmd,
                detailText: "Will run:\n\(cmd)",
                changed: true,
                reversibleNote: uninstall ? "Reinstall anytime with `npm install -g \(clean)`." : "Updates the global npm package to latest."
            )

        case .bunGlobalAction(let package, let uninstall):
            let clean = package.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, !clean.hasPrefix("-") else { throw RemediationError("Invalid Bun package name.") }
            let cmd = uninstall ? "bun remove -g \(clean)" : "bun add -g \(clean)@latest"
            return RemediationPreviewResult(
                summary: cmd,
                detailText: "Will run:\n\(cmd)",
                changed: true,
                reversibleNote: uninstall ? "Reinstall anytime with `bun add -g \(clean)`." : "Updates the global Bun package to latest."
            )

        case .cleanProjectCaches(let projectPath, _):
            let parsed = try await remediate(["clean-caches", "--path", projectPath])
            return RemediationPreviewResult(
                summary: parsed.summary ?? action.title,
                detailText: parsed.diff ?? "",
                changed: parsed.changed ?? false,
                reversibleNote: "Removes only regeneratable cache directories (node_modules, .venv, .build, target). Git history and source files are untouched."
            )

        case .brewUpgrade(let packages, let impactNotes):
            let clean = packages.filter { !$0.isEmpty && !$0.hasPrefix("-") }
            guard !clean.isEmpty else { throw RemediationError("No Homebrew packages selected.") }
            return try await Task.detached(priority: .userInitiated) {
                guard let brew = AppInventoryScanner.findExecutable("brew") else {
                    throw RemediationError("Homebrew (brew) is not installed.")
                }
                let res = AppInventoryScanner.runProcess(brew, arguments: ["upgrade", "--dry-run"] + clean)
                let output = (res.stdoutText + "\n" + res.stderrText).trimmingCharacters(in: .whitespacesAndNewlines)
                guard res.exitCode == 0 else {
                    throw RemediationError(output.isEmpty ? "brew upgrade --dry-run failed." : output)
                }
                return RemediationPreviewResult(
                    summary: "brew upgrade \(clean.joined(separator: " "))",
                    detailText: output.isEmpty ? "Packages are already up to date." : output,
                    changed: !output.isEmpty,
                    reversibleNote: "Runs Homebrew upgrade, then refreshes Homebrew & installed security findings.",
                    warnings: impactNotes
                )
            }.value

        case .projectUpdate(let projectPath, _, let packages, let impactNotes):
            let parsed = try await remediate(projectUpdateArgs(path: projectPath, packages: packages))
            let rawWarnings = impactNotes + (parsed.warnings ?? [])
            var seenW: Set<String> = []
            let combinedWarnings = rawWarnings.filter { seenW.insert($0).inserted }
            return RemediationPreviewResult(
                summary: parsed.summary ?? action.title,
                detailText: parsed.diff ?? (parsed.command ?? ""),
                changed: parsed.changed ?? true,
                reversibleNote: "Pre-update lockfiles are backed up automatically — 1-click Rollback is available in History.",
                warnings: combinedWarnings
            )

        case .updateAll(let maxRisk, let securityOnly, let project, let brewPackages, _):
            let parsed = try await remediate(updateAllArgs(maxRisk: maxRisk, securityOnly: securityOnly, project: project))
            var detail = parsed.diff ?? ""
            if !brewPackages.isEmpty {
                detail = "Homebrew (safe, not running):\n  brew upgrade \(brewPackages.joined(separator: " "))\n\n" + detail
            }
            return RemediationPreviewResult(
                summary: brewPackages.isEmpty
                    ? (parsed.summary ?? action.title)
                    : "\(parsed.summary ?? "") · \(sjelCount(brewPackages.count, "Brew upgrade"))",
                detailText: detail,
                changed: (parsed.changed ?? false) || !brewPackages.isEmpty,
                reversibleNote: "Manifests and lockfiles are backed up first. A failed update or a new test failure restores them; every applied update has a Rollback in History."
            )

        case .driftSchedule(let enable):
            let sub = enable ? "enable" : "disable"
            let parsed = try await remediate(["schedule", "--action", sub])
            let detail: String
            if enable {
                detail = (parsed.diff ?? "").isEmpty ? "(The daily autopilot LaunchAgent is already configured.)" : (parsed.diff ?? "")
            } else {
                detail = "Command:\n\(parsed.command ?? "")"
            }
            return RemediationPreviewResult(
                summary: parsed.summary ?? action.title,
                detailText: detail,
                changed: parsed.changed ?? true,
                reversibleNote: enable
                    ? "Checks hourly and runs once a day after 09:00, on AC power or above 50 % battery: full security scan, then autopilot.py updates your own projects (clean lockfiles, tests pass, local commit, no push), forces security fixes the version ranges block, holds back Cargo/Go releases younger than one day, upgrades safe global tools, and notifies about client, fork, and toolchain changes. Can be disabled anytime."
                    : "Unloads and removes only Sjel's autopilot LaunchAgent plist."
            )
        }
    }

    /// `progressFile` receives `remediate.py update-all --progress-file` snapshots (see `UpdateProgress`).
    static func apply(_ action: SecurityRemediationAction, runTests: Bool = false, progressFile: URL? = nil) async throws -> String {
        switch action {
        case .filePerms(let path):
            let parsed = try await remediate(["file-perms", "--path", path, "--apply"])
            return parsed.summary ?? "Updated permissions."

        case .pkgConfig(let target, _):
            let parsed = try await remediate(["pkg-config", "--target", target, "--apply"])
            return parsed.summary ?? "Applied guardrails."

        case .autoHarden:
            let parsed = try await remediate(["auto", "--apply"])
            return parsed.summary ?? "Applied safe Tier-1 posture hardening."

        case .launchAgentBootout(let path, _):
            let parsed = try await remediate(["launchagent-bootout", "--path", path, "--apply"])
            if parsed.applied != true, let err = parsed.stderr, !err.isEmpty {
                throw RemediationError(err)
            }
            return parsed.summary ?? "Unloaded LaunchAgent."

        case .trashLaunchAgent(let path, _):
            let parsed = try await remediate(["launchagent-trash", "--path", path, "--apply"])
            return parsed.summary ?? "Moved LaunchAgent plist to Trash."

        case .trashApp(let name, let path):
            let url = URL(fileURLWithPath: path)
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return "Moved \(name) to Trash."

        case .brewUninstall(let packages, let isCask, _):
            let clean = packages.filter { !$0.isEmpty && !$0.hasPrefix("-") }
            guard !clean.isEmpty else { throw RemediationError("No packages specified.") }
            let args = (isCask ? ["uninstall", "--cask"] : ["uninstall"]) + clean
            try await runTool("brew", args, failure: "brew uninstall failed")
            return "Uninstalled \(clean.joined(separator: ", "))."

        case .brewAutoremove:
            try await runTool("brew", ["autoremove"], failure: "brew autoremove failed")
            return "Removed orphan Homebrew dependencies."

        case .brewInstall(let package, let isCask):
            let clean = package.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, !clean.hasPrefix("-") else { throw RemediationError("Invalid package name.") }
            let args = (isCask ? ["install", "--cask", clean] : ["install", clean])
            try await runTool("brew", args, failure: "brew install failed")
            return "Installed \(clean)."

        case .uvToolUpgrade(let tool):
            let args = tool.map { ["tool", "upgrade", $0] } ?? ["tool", "upgrade", "--all"]
            try await runTool("uv", args, failure: "uv tool upgrade failed")
            return tool.map { "Upgraded uv tool \($0)." } ?? "Upgraded all uv tools."

        case .uvToolUninstall(let tool):
            try await runTool("uv", ["tool", "uninstall", tool], failure: "uv tool uninstall failed")
            return "Uninstalled uv tool \(tool)."

        case .uvPythonUninstall(let key):
            try await runTool("uv", ["python", "uninstall", key], failure: "uv python uninstall failed")
            return "Uninstalled uv Python \(key)."

        case .npmGlobalAction(let package, let uninstall):
            let args = uninstall ? ["uninstall", "-g", package] : ["install", "-g", "\(package)@latest"]
            try await runTool("npm", args, failure: "npm global command failed")
            return uninstall ? "Uninstalled global npm package \(package)." : "Upgraded global npm package \(package)."

        case .bunGlobalAction(let package, let uninstall):
            let args = uninstall ? ["remove", "-g", package] : ["add", "-g", "\(package)@latest"]
            try await runTool("bun", args, failure: "bun global command failed")
            return uninstall ? "Uninstalled global Bun package \(package)." : "Upgraded global Bun package \(package)."

        case .cleanProjectCaches(let projectPath, let projectName):
            let parsed = try await remediate(["clean-caches", "--path", projectPath, "--apply"])
            return parsed.summary ?? "Cleaned build caches in \(projectName)."

        case .brewUpgrade(let packages, _):
            let clean = packages.filter { !$0.isEmpty && !$0.hasPrefix("-") }
            guard !clean.isEmpty else { throw RemediationError("No Homebrew packages selected.") }
            return try await Task.detached(priority: .userInitiated) {
                guard let brew = AppInventoryScanner.findExecutable("brew") else {
                    throw RemediationError("Homebrew (brew) is not installed.")
                }
                let outdated = Set(AppInventoryScanner.runProcess(brew, arguments: ["outdated", "--quiet"] + clean)
                    .stdoutText.split(whereSeparator: \.isNewline).map { String($0.split(separator: "/").last ?? $0) })
                let res = AppInventoryScanner.runProcess(brew, arguments: ["upgrade"] + clean)
                guard res.exitCode == 0 else {
                    let msg = res.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                    throw RemediationError(msg.isEmpty ? "brew upgrade failed (\(res.exitCode))." : msg)
                }
                let upgraded = clean.filter { outdated.contains($0) }
                let current = clean.filter { !outdated.contains($0) }
                var parts: [String] = []
                if !upgraded.isEmpty { parts.append("Upgraded \(upgraded.joined(separator: ", ")).") }
                if !current.isEmpty {
                    parts.append("\(current.joined(separator: ", ")) already at the newest Homebrew version. Remaining findings need an upstream release or a verdict.")
                }
                return parts.joined(separator: " ")
            }.value

        case .projectUpdate(let projectPath, let projectName, let packages, _):
            var args = try projectUpdateArgs(path: projectPath, packages: packages) + ["--apply"]
            if runTests {
                args.append("--run-tests")
            }
            let parsed = try await remediate(args)
            return parsed.summary ?? "Updated \(projectName)."

        case .updateAll(let maxRisk, let securityOnly, let project, let brewPackages, _):
            var completed: [String] = []
            if !brewPackages.isEmpty {
                if let progressFile {
                    let now = Date().timeIntervalSince1970
                    let brewLabel = "Homebrew (\(brewPackages.joined(separator: ", ")))"
                    let payload: [String: Any] = [
                        "started": now,
                        "jobs": [[
                            "name": brewLabel,
                            "path": "brew",
                            "status": "running",
                            "step": "upgrading",
                            "summary": "",
                            "job_started": now,
                        ]],
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: payload) {
                        try? data.write(to: progressFile, options: .atomic)
                    }
                }
                completed.append(try await apply(.brewUpgrade(packages: brewPackages)))
            }
            var args = updateAllArgs(maxRisk: maxRisk, securityOnly: securityOnly, project: project) + ["--apply"]
            if !runTests {
                args.append("--no-tests")
            }
            if let progressFile {
                args += ["--progress-file", progressFile.path]
            }
            let parsed = try await remediate(args)
            completed.append(parsed.summary ?? "Updated projects.")
            completed += parsed.warnings ?? []
            return completed.joined(separator: " · ")

        case .driftSchedule(let enable):
            let sub = enable ? "enable" : "disable"
            let parsed = try await remediate(["schedule", "--action", sub, "--apply"])
            return parsed.summary ?? (enable ? "Enabled the daily autopilot." : "Disabled the daily autopilot.")
        }
    }

    /// `remediate.py project-update` reads an empty package list as "all", so an empty selection is an error here.
    static func projectUpdateArgs(path: String, packages: [String]) throws -> [String] {
        let named = packages.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !named.isEmpty else { throw RemediationError("No packages selected.") }
        return ["project-update", "--path", path, "--packages", named.joined(separator: ",")]
    }

    private static func updateAllArgs(maxRisk: String, securityOnly: Bool, project: String?) -> [String] {
        ["update-all", "--max-risk", maxRisk]
            + (securityOnly ? ["--security-only"] : [])
            + (project.map { ["--project", $0] } ?? [])
    }

    static func snoozeUpdate(scope: String, target: String = "", package: String, version: String, reason: String = "Snoozed from Sjel") async throws -> String {
        var args = [
            "update-pin",
            "--action", "add",
            "--scope", scope,
            "--package", package,
            "--version", version,
            "--reason", reason,
            "--apply",
        ]
        if !target.isEmpty {
            args += ["--target", target]
        }
        let parsed = try await remediate(args)
        return parsed.summary ?? "Snoozed \(package) \(version)."
    }

    static func unsnoozeUpdate(id: String) async throws -> String {
        let parsed = try await remediate(["update-pin", "--action", "remove", "--id", id, "--apply"])
        return parsed.summary ?? "Unsnoozed update."
    }

    static func keepItem(scope: String, name: String, keep: Bool) async throws -> String {
        let action = keep ? "add" : "remove"
        let parsed = try await remediate(["keep-item", "--action", action, "--scope", scope, "--name", name, "--apply"])
        return parsed.summary ?? (keep ? "Marked \(name) as Keep." : "Removed Keep mark for \(name).")
    }

    static func upsertRadarItem(
        tool: String,
        category: String,
        status: String,
        replaces: String,
        brew: String,
        url: String,
        notes: String
    ) async throws -> String {
        let args = [
            "radar",
            "--radar-md", AppInventoryScanner.radarMarkdownURL.path,
            "--tool", tool,
            "--category", category,
            "--status", status,
            "--replaces", replaces,
            "--brew", brew,
            "--url", url,
            "--notes", notes,
            "--apply",
        ]
        let parsed = try await remediate(args)
        return parsed.summary ?? "Saved \(tool) to Tooling-Radar.md."
    }

    static func decideFeedItem(id: String, keep: Bool) async throws {
        try await Task.detached(priority: .userInitiated) {
            let script = SjelPaths.repoRoot.appending(path: "feed-triage/feed-triage")
            guard FileManager.default.isExecutableFile(atPath: script.path) else {
                throw RemediationError("feed-triage CLI not found.")
            }
            let flag = keep ? "--keep" : "--dismiss"
            let res = AppInventoryScanner.runProcess(script.path, arguments: ["decide", flag, id])
            guard res.exitCode == 0 else {
                throw RemediationError(res.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }.value
    }

    /// Returns the message for the banner.
    static func saveVerdict(target: String, verdict: String, notes: String, revisit: String, version: String) async throws -> String {
        var args = [
            "verdict",
            "--security-md", AppInventoryScanner.securityDashboard.path,
            "--target", target,
            "--verdict", verdict,
            "--notes", notes,
            "--apply"
        ]
        if !revisit.isEmpty {
            args += ["--revisit", revisit]
        }
        if !version.isEmpty {
            args += ["--version", version]
        }
        _ = try await runRemediate(args)
        // The digest owns "needs action". It stays as it is when the scan files are incomplete.
        do {
            _ = try await runRemediate(digestArgs(folder: AppInventoryScanner.securityFolder, renewed: target))
            return "Updated verdict for \(target) in Security.md"
        } catch {
            return "Verdict saved. The list updates after the next scan."
        }
    }

    /// Applies an answer that the item offers. Returns the message for the banner.
    static func answer(_ answer: SecurityDigestItem.Answer, to item: SecurityDigestItem) async throws -> String {
        struct Outcome: Decodable { let outcome: String; let summary, problem: String? }
        guard let id = item.id, let evidence = item.evidence else { throw RemediationError("Run a scan first.") }
        let data = try await runRemediate([
            "answer", "--security-dir", AppInventoryScanner.securityFolder.path, "--id", id, "--evidence", evidence, "--answer", answer.id, "--apply",
        ])
        let result = try JSONDecoder().decode(Outcome.self, from: data)
        guard result.outcome == "applied" else { throw RemediationError(result.problem ?? "This changed in the meantime, so nothing was done.") }
        return result.problem ?? result.summary ?? "Done"
    }

    static func digestArgs(folder: URL, renewed target: String) -> [String] {
        ["digest", "--security-dir", folder.path, "--write", "--renewed", target]
    }

    /// Facts for the Verdict sheet from `remediate.py verdict-draft`. It writes nothing.
    static func verdictDraft(target: String) async throws -> VerdictDraft {
        let data = try await runRemediate([
            "verdict-draft", "--security-dir", AppInventoryScanner.securityFolder.path, "--target", target,
        ])
        return try JSONDecoder().decode(VerdictDraft.self, from: data)
    }

    static func loadHistory() async throws -> [RemediationHistoryEntry] {
        let data = try await runRemediate(["history", "--limit", "40"])
        return try JSONDecoder().decode([RemediationHistoryEntry].self, from: data)
    }

    static func rollback(id: String) async throws -> String {
        let parsed = try await remediate(["rollback", "--id", id])
        return parsed.summary ?? "Rolled back \(id)."
    }
}

struct RemediationError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
