import Foundation
import Observation

@MainActor @Observable
final class VanMoofBike {
    struct Settings {
        let firmware: String
        let shifter: String?
        var battery: UInt8?
        var shiftMode: VanMoofShiftMode?
        var assist: VanMoofAssistReading?
        let supportsAssistWrites: Bool
        var bell: VanMoofBell?
        let supportsUpload: Bool
    }

    let link: any VanMoofTransport
    private let loadOwnerKey: () throws -> VanMoofOwnerKey?
    private(set) var settings: Settings?
    private(set) var busy = false
    private(set) var progress: Double?
    private(set) var message: String?
    @ObservationIgnored private var key: VanMoofOwnerKey?
    @ObservationIgnored private var lastShiftWrite: ContinuousClock.Instant?

    init(link: any VanMoofTransport, loadOwnerKey: @escaping () throws -> VanMoofOwnerKey?) {
        self.link = link
        self.loadOwnerKey = loadOwnerKey
    }

    convenience init() {
        self.init(link: VanMoofLink(), loadOwnerKey: VanMoofKeychain.load)
    }

    func scan() {
        message = nil
        link.scan()
    }

    func connect(to id: UUID) async {
        await perform {
            do {
                guard let key = try loadOwnerKey() else { throw VanMoofError.invalidKey }
                try await link.connect(to: id)
                self.key = key
                let auth = try await key.authenticate(nonce: link.read(.challenge))
                try await link.write(auth, to: .keyIndex)
                try await loadSettings()
            } catch {
                close()
                throw error
            }
        }
    }

    func close() {
        if progress != nil { message = "Bell upload interrupted. Reconnect and select a built-in bell or retry." }
        key = nil
        settings = nil
        link.close(nil)
    }

    func refresh() async {
        await perform { try await loadSettings() }
    }

    func changeShiftMode(to mode: VanMoofShiftMode) async {
        await perform {
            guard settings?.shiftMode != nil else { throw VanMoofError.unavailable }
            let current = try await read(.shiftMode).first.flatMap(VanMoofShiftMode.init(rawValue:))
            guard let current else { throw VanMoofError.invalidResponse }
            if current != mode {
                // These settings persist to flash. Don't keep rewriting them on rapid taps.
                if let lastShiftWrite { try await Task.sleep(until: lastShiftWrite.advanced(by: .seconds(3)), clock: .continuous) }
                let points = try await read(.shiftPoints)
                guard points.count >= 6, points.prefix(6).allSatisfy({ $0 <= 60 }) else { throw VanMoofError.invalidResponse }
                try await requireParked()
                settings?.shiftMode = nil
                lastShiftWrite = .now
                try await writeAndVerify(Data([mode.rawValue]), to: .shiftMode)
            }
            settings?.shiftMode = mode
        }
    }

    func changeAssistProfile(to profile: VanMoofAssistProfile) async {
        await perform {
            guard settings?.supportsAssistWrites == true else { throw VanMoofError.unavailable }
            let current = VanMoofAssistReading(try await read(.profile))
            settings?.assist = current
            guard let current else { throw VanMoofError.invalidResponse }
            guard !current.locked else { throw VanMoofError.profileLocked }
            if current.active != profile {
                try await requireParked()
                settings?.assist = nil
                let reply = try await writeAndVerify(profile.payload, to: .profile)
                guard let verified = VanMoofAssistReading(reply) else { throw VanMoofError.invalidResponse }
                settings?.assist = verified
            }
        }
    }

    func changeBell(to bell: VanMoofBell) async {
        await perform {
            try await requireParked()
            try await selectBell(bell)
        }
    }

    func upload(_ clip: VanMoofBellClip) async {
        await perform {
            guard settings?.supportsUpload == true else { throw VanMoofError.unavailable }
            let charge = try await read(.battery).first
            guard let charge, (20...100).contains(charge) else { throw VanMoofError.lowBattery }
            let chunk = min(240, link.maxWrite)
            guard chunk >= 20 else { throw VanMoofError.unavailable }
            try await requireParked()
            try await link.observeTransferStatus()

            progress = 0
            var transferFailed = false
            defer {
                progress = nil
                link.onTransferStatus = nil
            }
            link.onTransferStatus = { [weak self] value in
                let code = value.count == 1 ? value.first : (try? self?.key?.open(value))?.first
                if [0x16, 0x17, 0xf8, 0xff].contains(code ?? 0) { transferFailed = true }
            }
            do {
                try await write(clip.metadata, to: .bellMetadata)
                for start in stride(from: 0, to: clip.container.count, by: chunk) {
                    guard !transferFailed else { throw VanMoofError.bellTransfer }
                    let end = min(start + chunk, clip.container.count)
                    try await link.write(clip.container.subdata(in: start..<end), to: .bellBlock)
                    progress = Double(end) / Double(clip.container.count)
                }
                try await Task.sleep(for: .milliseconds(400))
                guard !transferFailed else { throw VanMoofError.bellTransfer }
                try await requireParked()
                try await selectBell(.custom)
                message = "Custom slot selected. Press the bike’s bell to check the sound."
            } catch {
                // The custom slot can be partly overwritten, but built-in Bell/Sonar/Party are untouched.
                message = "Bell upload was not confirmed. Reconnect and select a built-in bell or retry."
                throw error
            }
        }
    }

    private func perform(_ operation: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        message = nil
        defer {
            if !link.connected {
                key = nil
                settings = nil
            }
            busy = false
        }
        do { try await operation() }
        catch { if message == nil { message = error.localizedDescription } }
    }

    private func loadSettings() async throws {
        let version = Self.version(try await read(.firmware))
        guard let version, version.count >= 3, version[0] == 1 else { throw VanMoofError.invalidResponse }
        let shifter = Self.version(try? await read(.shifterFirmware))
        let hardwarePresent = shifter?.contains(where: { $0 != 0 }) == true
        let offersManualShift = !version.prefix(3).lexicographicallyPrecedes([1, 7, 1])
        let mode: VanMoofShiftMode? = if offersManualShift, hardwarePresent, link.supports(.shiftMode, .write), link.supports(.shiftPoints, .read) {
            (try? await read(.shiftMode))?.first.flatMap(VanMoofShiftMode.init(rawValue:))
        } else { nil }
        let assist = (try? await read(.profile)).flatMap(VanMoofAssistReading.init)
        let battery = (try? await read(.battery))?.first.flatMap { $0 <= 100 ? $0 : nil }
        let bell = (try? await read(.bell))?.first.flatMap(VanMoofBell.init(rawValue:))
        guard link.connected else { throw VanMoofError.disconnected }
        settings = Settings(firmware: version.map(String.init).joined(separator: "."),
                            shifter: hardwarePresent ? shifter?.map(String.init).joined(separator: ".") : nil,
                            battery: battery, shiftMode: mode,
                            assist: assist, supportsAssistWrites: link.supports(.profile, .write),
                            bell: link.supports(.bell, .write) ? bell : nil,
                            supportsUpload: bell != nil && link.supports(.bell, .write) && link.supports(.bellMetadata, .write) && link.supports(.bellBlock, .write))
    }

    private static func version(_ bytes: Data?) -> [Int]? {
        guard let bytes, let text = String(bytes: bytes.prefix { $0 != 0 }, encoding: .ascii) else { return nil }
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        let parsed = parts.compactMap { Int($0) }
        guard parts.count == parsed.count, (2...4).contains(parsed.count), parsed.allSatisfy({ (0...999).contains($0) }) else { return nil }
        return parsed
    }

    private func read(_ field: VanMoofField) async throws -> Data {
        guard let key else { throw VanMoofError.disconnected }
        return try await key.open(link.read(field))
    }

    private func write(_ payload: Data, to field: VanMoofField) async throws {
        guard let key else { throw VanMoofError.disconnected }
        let packet = try await key.seal(payload, nonce: link.read(.challenge))
        try await link.write(packet, to: field)
    }

    private func requireParked() async throws {
        let speed = try await read(.speed)
        guard speed.count >= 4 else { throw VanMoofError.invalidResponse }
        guard speed.prefix(4).allSatisfy({ $0 == 0 }) else { throw VanMoofError.notParked }
    }

    @discardableResult
    private func writeAndVerify(_ payload: Data, to field: VanMoofField) async throws -> Data {
        try await write(payload, to: field)
        // The electronics can initially return the old value while persisting settings.
        for _ in 0..<7 {
            try await Task.sleep(for: .milliseconds(400))
            let observed = try await read(field)
            if observed.first == payload.first { return observed }
        }
        throw VanMoofError.rejected
    }

    private func selectBell(_ bell: VanMoofBell) async throws {
        let current = try await read(.bell).first
        if current != bell.rawValue {
            settings?.bell = nil
            try await writeAndVerify(bell.payload, to: .bell)
        }
        settings?.bell = bell
    }
}
