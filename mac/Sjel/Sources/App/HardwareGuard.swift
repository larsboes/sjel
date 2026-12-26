import Foundation
import IOKit.ps
import UserNotifications

/// Pauses guarded background work while the Mac runs hot or on battery, and resumes it after.
/// `security/hardware_guard.py` owns the rules: which processes, which thresholds, and the signals.
/// This class reports the thermal state and the power source, and tells the owner what changed.
@MainActor
final class HardwareGuard {
    static let shared = HardwareGuard()

    struct Power: Equatable {
        let onBattery: Bool
        let charge: Int
    }

    struct Report: Decodable {
        let reasons: [String]
        let paused: Int
        let newlyPaused: Int
        let resumed: Int
        let rules: [String]
    }

    private static let scriptURL = SjelPaths.repoRoot.appending(path: "security/hardware_guard.py")
    /// Catches new processes in a paused tree, and conditions that changed without a notification.
    private static let interval: TimeInterval = 60
    private static let environment: [String: String] = {
        ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": URL.homeDirectory.path]
    }()

    private var timer: Timer?
    private var powerSource: CFRunLoopSource?
    private var isChecking = false
    private var checkAgain = false
    private var hasCheckedOnce = false
    private var lastPausedCount = 0
    private var lastThermalState: ProcessInfo.ThermalState?
    private var lastPower: Power?

    /// Off during tests: a test host must not pause the owner's processes.
    private var isEnabled: Bool {
        let info = ProcessInfo.processInfo
        return info.environment["XCTestConfigurationFilePath"] == nil
            && !info.arguments.contains("--ui-testing")
    }

    func start() {
        guard isEnabled, timer == nil else { return }
        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { _ in Task { @MainActor in HardwareGuard.shared.check() } }
        if let source = IOPSNotificationCreateRunLoopSource({ _ in
            Task { @MainActor in HardwareGuard.shared.check() }
        }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSource = source
        }
        let scheduled = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { _ in
            Task { @MainActor in HardwareGuard.shared.check() }
        }
        scheduled.tolerance = 15
        timer = scheduled
        check()
    }

    /// Resumes everything the guard paused. Blocking: Sjel calls it while it quits.
    func releaseNow() {
        guard isEnabled, timer != nil else { return }
        _ = try? Subprocess.run("/usr/bin/python3", arguments: [Self.scriptURL.path, "release"],
                                in: SjelPaths.repoRoot, environment: Self.environment)
    }

    /// True when `hardware_guard.py reconcile` needs to run. Skips spawning Python when
    /// nominal on AC with nothing paused after an initial check has reconciled any prior state.
    nonisolated static func shouldReconcile(
        hasCheckedOnce: Bool,
        thermal: ProcessInfo.ThermalState,
        power: Power,
        lastPausedCount: Int,
        lastThermal: ProcessInfo.ThermalState?,
        lastPower: Power?
    ) -> Bool {
        if !hasCheckedOnce { return true }
        if lastPausedCount > 0 { return true }
        if thermal != .nominal { return true }
        if power.onBattery { return true }
        if let lastThermal, lastThermal != thermal { return true }
        if let lastPower, lastPower.onBattery != power.onBattery { return true }
        return false
    }

    func check() {
        guard !isChecking else {
            checkAgain = true
            return
        }
        let thermal = ProcessInfo.processInfo.thermalState
        let power = Self.readPower()
        guard Self.shouldReconcile(
            hasCheckedOnce: hasCheckedOnce,
            thermal: thermal,
            power: power,
            lastPausedCount: lastPausedCount,
            lastThermal: lastThermalState,
            lastPower: lastPower
        ) else {
            lastThermalState = thermal
            lastPower = power
            return
        }
        isChecking = true
        let arguments = [Self.scriptURL.path, "reconcile",
                         "--thermal", Self.name(thermal),
                         "--power", power.onBattery ? "battery" : "ac",
                         "--charge", String(power.charge)]
        Task {
            let report = await Self.run(arguments)
            isChecking = false
            if let report {
                hasCheckedOnce = true
                lastPausedCount = report.paused
                lastThermalState = thermal
                lastPower = power
                await Self.notify(report)
            }
            if checkAgain {
                checkAgain = false
                check()
            }
        }
    }

    static func name(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "serious"
        }
    }

    /// The providing power source and the internal battery's charge. A Mac without a battery reads as AC at 100%.
    static func readPower() -> Power {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return Power(onBattery: false, charge: 100)
        }
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let onBattery = providing == kIOPSBatteryPowerValue
        let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                    as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0
            else { continue }
            return Power(onBattery: onBattery, charge: current * 100 / maximum)
        }
        return Power(onBattery: onBattery, charge: 100)
    }

    private static func run(_ arguments: [String]) async -> Report? {
        let output = try? await Subprocess.python(arguments, environment: environment, priority: .utility)
        guard let output, output.exitCode == 0 else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(Report.self, from: output.stdout)
    }

    private static func notify(_ report: Report) async {
        let content = UNMutableNotificationContent()
        if report.newlyPaused > 0 {
            content.title = "Paused background work"
            content.body = "\(report.rules.joined(separator: ", ")): \(report.reasons.joined(separator: ", "))."
        } else if report.paused == 0, report.resumed > 0 {
            content.title = "Resumed background work"
            content.body = "\(report.resumed) paused processes continue."
        } else {
            return
        }
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
        try? await center.add(UNNotificationRequest(identifier: "sjel.hardware-guard", content: content, trigger: nil))
    }
}
