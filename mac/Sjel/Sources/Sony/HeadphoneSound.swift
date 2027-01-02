import AppKit
import CoreAudio
import Foundation

/// One side of an audio device. Bluetooth headphones appear twice: an output for the sound, an input for the microphone.
struct AudioDevice: Equatable, Sendable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32
    var hasInput = false
    var hasOutput = false
    var rate = 0.0
    /// True while any app uses this side.
    var isRunning = false

    var isBluetooth: Bool { transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE }
    /// The input and the output of one headset share the part before the colon.
    var headset: Substring { uid.prefix { $0 != ":" } }
}

struct AudioSnapshot: Equatable, Sendable {
    var devices: [AudioDevice] = []
    var defaultInput: AudioObjectID = 0
    var defaultOutput: AudioObjectID = 0
    /// Names of the apps that record, by input device.
    var recording: [AudioObjectID: [String]] = [:]

    var input: AudioDevice? { devices.first { $0.id == defaultInput } }
    /// The Bluetooth headphones that play the sound now.
    var headphones: AudioDevice? { devices.first { $0.id == defaultOutput && $0.isBluetooth } }
    var headphoneMicrophone: AudioDevice? {
        guard let headphones else { return nil }
        return devices.first { $0.hasInput && $0.headset == headphones.headset }
    }
    /// Classic Bluetooth has no room for a microphone beside full-quality sound, so the sound drops to speech quality.
    var isCallMode: Bool {
        guard let headphones else { return false }
        return headphoneMicrophone?.isRunning == true || (headphones.rate > 0 && headphones.rate < 32_000)
    }
    var callApps: [String] { headphoneMicrophone.flatMap { recording[$0.id] } ?? [] }
}

/// Keeps the microphone that was in use when Bluetooth headphones connect.
/// Only a new connection counts. A headset microphone that the owner chooses later stays.
struct MicGuard {
    /// macOS and audio apps choose their devices in the first seconds of a connection.
    static let settling: TimeInterval = 10
    /// After this many corrections in one connection, another app wants the headset. Stop instead of switching forever.
    /// A normal reconnect beside another audio app needs up to three.
    static let limit = 6

    private var known: Set<AudioObjectID>?
    private var previous: AudioObjectID?
    private var connected: Date?
    private var corrections = 0
    /// macOS can report one change several times. A correction counts only after another microphone was the default.
    private var tookAgain = true
    private(set) var isContested = false

    /// Returns the microphone to make the default, or nil when nothing has to change.
    mutating func update(_ now: AudioSnapshot, enabled: Bool, at date: Date = .now) -> AudioObjectID? {
        let headsets = Set(now.devices.filter { $0.hasInput && $0.isBluetooth }.map(\.id))
        // The first look is not a new connection: the owner may have chosen this microphone before Sjel started.
        if let known, !headsets.subtracting(known).isEmpty {
            connected = date
            corrections = 0
            tookAgain = true
            isContested = false
        }
        known = headsets
        guard let input = now.input else { return nil }
        guard input.isBluetooth else {
            previous = input.id
            tookAgain = true
            isContested = false
            return nil
        }
        guard enabled, let connected, date.timeIntervalSince(connected) < Self.settling,
              let other = replacement(in: now) else { return nil }
        if tookAgain {
            corrections += 1
            tookAgain = false
        }
        isContested = corrections > Self.limit
        return isContested ? nil : other.id
    }

    /// The microphone used before the headset, or the built-in one.
    func replacement(in now: AudioSnapshot) -> AudioDevice? {
        let others = now.devices.filter { $0.hasInput && !$0.isBluetooth }
        return others.first { $0.id == previous } ?? others.first { $0.transport == kAudioDeviceTransportTypeBuiltIn }
    }
}

/// What macOS logs about the Bluetooth music link. No public API has the codec or the resent packets.
/// A log line that changes its format leaves a value empty, never wrong.
struct BluetoothLink: Equatable {
    enum Quality: String { case good = "Good", losing = "Losing sound" }

    static let predicate = """
    process == "bluetoothd" AND subsystem == "com.apple.bluetooth" AND (eventMessage CONTAINS "A2DP LinkQualityReport" \
    OR eventMessage CONTAINS "AuLQ [" OR eventMessage BEGINSWITH "A2DP configured")
    """
    /// The log has one report per second while sound plays.
    private static let window = 60

    private(set) var codec: String?
    private(set) var kbps: Int?
    private(set) var signal: Int?
    private var reports: [(resent: Double, lost: Int?)] = []

    static func == (one: Self, other: Self) -> Bool {
        one.codec == other.codec && one.kbps == other.kbps && one.signal == other.signal
            && one.reports.elementsEqual(other.reports, by: ==)
    }

    /// The share of packets that the Mac sent again in the last minute. They still arrive, so this alone says nothing about the sound.
    var resent: Double? { reports.isEmpty ? nil : reports.map(\.resent).reduce(0, +) / Double(reports.count) }
    /// The packets that the Mac gave up in the last minute. Each one is missing from the sound.
    var lost: Int? {
        let known = reports.compactMap(\.lost)
        return known.isEmpty ? nil : known.reduce(0, +)
    }
    var quality: Quality? { lost.map { $0 == 0 ? .good : .losing } }

    /// Returns true for a report about the link.
    @discardableResult
    mutating func read(_ line: String, device: String) -> Bool {
        if let match = line.firstMatch(of: /A2DP LinkQualityReport:.*?ReTx =\s*([\d.]+)%.*?RSSI =\s*(-?\d+)/),
           let share = Double(match.1) {
            let gaveUp = line.firstMatch(of: /TxFlush pkts =\s*(\d+), Tx2Flush pkts =\s*(\d+)/)
            reports = (reports + [(share, gaveUp.flatMap { Int($0.1)! + Int($0.2)! })]).suffix(Self.window)
            signal = Int(match.2)
            return true
        }
        if let match = line.firstMatch(of: /A2DP configured at .*?Codec: ([^,]+),(?:.*?(\d+) kbps)?/) {
            codec = String(match.1)
            kbps = match.2.flatMap { Int($0) }
        } else if let list = line.firstRange(of: "AuLQ [") {
            // One entry per link, each with its time first. The newest one of this device counts.
            let entry = line[list.upperBound...].split(separator: "{Time: ").filter { $0.contains("DvNm '\(device)'") }
                .max { $0.prefix(23) < $1.prefix(23) }
            if let entry, let match = entry.firstMatch(of: /BtRt (\d+) Kbps, Codc ([^,]+),/) {
                codec = String(match.2)
                kbps = Int(match.1)
            }
        }
        return false
    }

    /// Without sound there are no reports, and an old one says nothing about now.
    mutating func forgetReports() {
        reports = []
        signal = nil
    }
}

@MainActor
@Observable
final class HeadphoneSound {
    private static let guardKey = "sjel.headphoneMicGuard"

    private(set) var audio = AudioSnapshot()
    private(set) var link = BluetoothLink()
    private(set) var linkUnavailable = false
    private(set) var isContested = false
    var keepsMicrophone: Bool {
        didSet {
            defaults.set(keepsMicrophone, forKey: Self.guardKey)
            if keepsMicrophone, audio.input?.isBluetooth == true { useOtherMicrophone() }
        }
    }
    /// Set while the headset microphone is the default and another one could replace it.
    var otherMicrophone: AudioDevice? { audio.input?.isBluetooth == true ? micGuard.replacement(in: audio) : nil }

    @ObservationIgnored private var micGuard = MicGuard()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let setInput: (AudioObjectID) -> Void
    @ObservationIgnored private let listeners = AudioListeners()

    /// Tests pass `watches: false` and their own snapshots, so they never change the microphone of this Mac.
    init(watches: Bool, defaults: UserDefaults = .standard, setInput: @escaping (AudioObjectID) -> Void = CoreAudioReader.setDefaultInput) {
        self.defaults = defaults
        self.setInput = setInput
        keepsMicrophone = defaults.object(forKey: Self.guardKey) as? Bool ?? true
        guard watches else { return }
        refresh()
    }

    private func refresh() {
        let now = CoreAudioReader.snapshot()
        listeners.follow(now.devices.filter(\.isBluetooth).map(\.id)) { [weak self] in self?.refresh() }
        update(now)
    }

    func update(_ now: AudioSnapshot, at date: Date = .now) {
        let change = micGuard.update(now, enabled: keepsMicrophone, at: date)
        if audio != now { audio = now }
        if isContested != micGuard.isContested { isContested = micGuard.isContested }
        if let change { setInput(change) }
    }

    func useOtherMicrophone() {
        if let otherMicrophone { setInput(otherMicrophone.id) }
    }

    func read(_ line: String, device: String) -> Bool { link.read(line, device: device) }

    /// Follows the Bluetooth log until the task is cancelled. The page runs it only while it is open.
    func followLink() async {
        link = BluetoothLink()
        linkUnavailable = false
        guard let name = audio.headphones?.name else { return }
        var silence: Task<Void, Never>?
        defer { silence?.cancel() }
        while !Task.isCancelled {
            let process = Process(), output = Pipe()
            process.executableURL = URL(filePath: "/usr/bin/log")
            // The time limit ends a reader that a crash of Sjel leaves behind.
            process.arguments = ["stream", "--style", "compact", "--timeout", "10m", "--predicate", BluetoothLink.predicate]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { break }
            let question = Task { await Self.askForCodec() }
            var lines = 0
            await withTaskCancellationHandler {
                do {
                    for try await line in output.fileHandleForReading.bytes.lines {
                        lines += 1
                        guard read(line, device: name) else { continue }
                        silence?.cancel()
                        silence = Task { [weak self] in
                            do { try await Task.sleep(for: .seconds(5)) } catch { return }
                            self?.link.forgetReports()
                        }
                    }
                } catch {}
            } onCancel: {
                process.terminate()
            }
            question.cancel()
            // The reader prints its filter first. Without that line, this account may not read the log.
            if lines == 0 { break }
            try? await Task.sleep(for: .seconds(1))
        }
        if !Task.isCancelled { linkUnavailable = true }
    }

    /// macOS logs the codec when a link starts and when something reads the Bluetooth state. The reader needs a moment to start.
    private nonisolated static func askForCodec() async {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}

/// Calls back on the main queue when the devices, the defaults, or the use of a Bluetooth device change.
private final class AudioListeners: @unchecked Sendable {
    private struct Listener {
        let object: AudioObjectID
        var address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }
    private var active: [Listener] = []

    deinit { for one in active { remove(one) } }

    @MainActor
    func follow(_ devices: [AudioObjectID], onChange: @escaping @MainActor () -> Void) {
        let system = AudioObjectID(kAudioObjectSystemObject)
        for one in active where one.object != system && !devices.contains(one.object) { remove(one) }
        active.removeAll { $0.object != system && !devices.contains($0.object) }
        let wanted = [(system, [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice])]
            + devices.map { ($0, [kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioDevicePropertyNominalSampleRate]) }
        for (object, selectors) in wanted where !active.contains(where: { $0.object == object }) {
            for selector in selectors {
                let block: AudioObjectPropertyListenerBlock = { _, _ in MainActor.assumeIsolated { onChange() } }
                var address = CoreAudioReader.address(selector)
                if AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr {
                    active.append(Listener(object: object, address: address, block: block))
                }
            }
        }
    }

    private func remove(_ one: Listener) {
        var address = one.address
        AudioObjectRemovePropertyListenerBlock(one.object, &address, .main, one.block)
    }
}

enum CoreAudioReader {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func snapshot() -> AudioSnapshot {
        let devices = list(system, kAudioHardwarePropertyDevices).map { id in
            AudioDevice(
                id: id, uid: text(id, kAudioDevicePropertyDeviceUID), name: text(id, kAudioObjectPropertyName),
                transport: value(id, kAudioDevicePropertyTransportType, UInt32(0)),
                hasInput: !list(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).isEmpty,
                hasOutput: !list(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).isEmpty,
                rate: value(id, kAudioDevicePropertyNominalSampleRate, 0.0),
                isRunning: value(id, kAudioDevicePropertyDeviceIsRunningSomewhere, UInt32(0)) != 0)
        }
        var recording: [AudioObjectID: [String]] = [:]
        for process in list(system, kAudioHardwarePropertyProcessObjectList)
        where value(process, kAudioProcessPropertyIsRunningInput, UInt32(0)) != 0 {
            let pid = value(process, kAudioProcessPropertyPID, pid_t(0))
            guard let running = NSRunningApplication(processIdentifier: pid),
                  let app = running.bundleURL.flatMap(appName) ?? running.localizedName else { continue }
            for device in list(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput) {
                recording[device, default: []].append(app)
            }
        }
        return AudioSnapshot(devices: devices, defaultInput: value(system, kAudioHardwarePropertyDefaultInputDevice, UInt32(0)),
                             defaultOutput: value(system, kAudioHardwarePropertyDefaultOutputDevice, UInt32(0)), recording: recording)
    }

    /// The app that the owner knows. Chat apps record in a helper inside their own bundle.
    static func appName(_ bundle: URL) -> String? {
        bundle.pathComponents.first { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
    }

    static func setDefaultInput(_ id: AudioObjectID) {
        var address = address(kAudioHardwarePropertyDefaultInputDevice), id = id
        AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id)
    }

    private static func value<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ fallback: T) -> T {
        var address = address(selector), result = fallback, size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr ? result : fallback
    }

    private static func text(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
        var address = address(selector), result: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr else { return "" }
        return result?.takeRetainedValue() as String? ?? ""
    }

    private static func list(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = address(selector, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var result = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr else { return [] }
        return Array(result.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
}
