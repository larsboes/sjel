import CoreBluetooth
import XCTest
@testable import Sjel

@MainActor
final class VanMoofSessionTests: XCTestCase {
    func testConnectionAuthenticatesBeforeReadingAndRejectsWrongKeyID() async throws {
        let link = try TestBikeLink()
        let wrongID = try VanMoofOwnerKey(hex: TestBikeLink.testKey, id: "8")
        let rejected = VanMoofBike(link: link, loadOwnerKey: { wrongID })
        await rejected.connect(to: link.id)

        XCTAssertEqual(link.events, [.connect, .read(.challenge), .close])
        XCTAssertFalse(link.connected)
        XCTAssertNil(rejected.settings)
        XCTAssertNotNil(rejected.message)

        link.events.removeAll()
        let bike = await connect(link)
        XCTAssertEqual(Array(link.events.prefix(4)).map(\.field), [nil, .challenge, .keyIndex, .firmware])
        XCTAssertEqual(bike.settings?.firmware, "1.9.3")
        XCTAssertEqual(bike.settings?.battery, 80)
        XCTAssertTrue(link.settingWrites.isEmpty)
    }

    func testManualShiftWritesOnceAndReadsBackAfterReconnect() async throws {
        let link = try TestBikeLink()
        let bike = await connect(link)
        XCTAssertEqual(bike.settings?.shiftMode, .automatic)
        await bike.changeShiftMode(to: .automatic)
        XCTAssertTrue(link.settingWrites.isEmpty)

        await bike.changeShiftMode(to: .manual)
        XCTAssertEqual(link.settingWrites, [.write(.shiftMode, Data([1]))])
        XCTAssertEqual(bike.settings?.shiftMode, .manual)
        XCTAssertNil(bike.message)

        bike.close()
        XCTAssertNil(bike.settings)
        await bike.connect(to: link.id)
        XCTAssertEqual(bike.settings?.shiftMode, .manual)
        XCTAssertEqual(link.settingWrites, [.write(.shiftMode, Data([1]))])
    }

    func testMissingShifterAndOlderFirmwareDoNotEnableShiftWrites() async throws {
        let link = try TestBikeLink()
        link.values[.shifterFirmware] = Data("0.0".utf8)
        let bike = await connect(link)
        XCTAssertNil(bike.settings?.shiftMode)
        await bike.changeShiftMode(to: .manual)
        XCTAssertEqual(bike.message, VanMoofError.unavailable.localizedDescription)
        XCTAssertTrue(link.settingWrites.isEmpty)

        link.values[.firmware] = Data("1.06.13".utf8)
        link.values[.shifterFirmware] = Data("0.237".utf8)
        await bike.refresh()
        XCTAssertNil(bike.settings?.shiftMode)
        await bike.changeShiftMode(to: .manual)
        XCTAssertTrue(link.settingWrites.isEmpty)
    }

    func test32ProfileWaitsForReadbackAndCanReturnTo25() async throws {
        let link = try TestBikeLink()
        link.values[.profile] = Data([3, 0]) // Existing legacy setting, not a write option.
        let bike = await connect(link)
        XCTAssertNil(bike.settings?.assist?.active)
        link.profileReadbackDelay = 2

        await bike.changeAssistProfile(to: .unitedStates)
        XCTAssertNil(bike.message)
        XCTAssertEqual(bike.settings?.assist?.active, .unitedStates)
        XCTAssertEqual(link.settingWrites, [.write(.profile, Data([1, 1]))])
        let write = try XCTUnwrap(link.events.firstIndex(of: .write(.profile, Data([1, 1]))))
        XCTAssertEqual(link.events.suffix(from: write + 1).filter { $0 == .read(.profile) }.count, 3)

        link.profileReadbackDelay = 0
        await bike.changeAssistProfile(to: .europe)
        XCTAssertEqual(bike.settings?.assist?.active, .europe)
        XCTAssertEqual(link.settingWrites.last, .write(.profile, Data([0, 1])))
    }

    func testChangingAssistRechecksFirmwareLockAndCannotWriteWhileMoving() async throws {
        let link = try TestBikeLink()
        let bike = await connect(link)
        XCTAssertEqual(bike.settings?.assist?.locked, false)

        link.values[.profile] = Data([0, 2])
        await bike.changeAssistProfile(to: .unitedStates)
        XCTAssertEqual(bike.settings?.assist?.locked, true)
        XCTAssertEqual(bike.message, VanMoofError.profileLocked.localizedDescription)
        XCTAssertTrue(link.settingWrites.isEmpty)

        link.values[.profile] = Data([0, 0])
        link.values[.speed] = Data([1, 0, 0, 0])
        await bike.changeAssistProfile(to: .unitedStates)
        XCTAssertEqual(bike.message, VanMoofError.notParked.localizedDescription)
        XCTAssertEqual(bike.settings?.assist?.active, .europe)
        await bike.changeShiftMode(to: .manual)
        XCTAssertEqual(bike.message, VanMoofError.notParked.localizedDescription)
        XCTAssertEqual(bike.settings?.shiftMode, .automatic)
        XCTAssertTrue(link.settingWrites.isEmpty)
    }

    func testUnconfirmedWriteIsNotShownAsActiveAndIsNotResent() async throws {
        let link = try TestBikeLink()
        let bike = await connect(link)
        link.ignoreProfileWrites = true
        await bike.changeAssistProfile(to: .unitedStates)

        XCTAssertNil(bike.settings?.assist)
        XCTAssertEqual(bike.message, VanMoofError.rejected.localizedDescription)
        XCTAssertEqual(link.settingWrites, [.write(.profile, Data([1, 1]))])
        await bike.refresh()
        XCTAssertEqual(bike.settings?.assist?.active, .europe)
    }

    func testBellUploadUsesOrderedBoundedChunksThenSelectsAndRestoresBell() async throws {
        let link = try TestBikeLink()
        let bike = await connect(link)
        let clip = try makeClip()

        await bike.upload(clip)

        let stream = link.settingWrites
        XCTAssertEqual(stream.first, .write(.bellMetadata, clip.metadata))
        XCTAssertEqual(stream.last, .write(.bell, Data([0x18, 1])))
        let chunks = stream.dropFirst().dropLast().compactMap { event -> Data? in
            if case let .write(.bellBlock, bytes) = event { return bytes }
            return nil
        }
        XCTAssertEqual(chunks.count, stream.count - 2)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { !$0.isEmpty && $0.count <= link.maxWrite })
        XCTAssertEqual(Data(chunks.joined()), clip.container)
        XCTAssertEqual(bike.settings?.bell, .custom)
        XCTAssertNil(bike.progress)
        XCTAssertNil(link.onTransferStatus)

        await bike.changeBell(to: .factoryDefault)
        XCTAssertEqual(bike.settings?.bell, .factoryDefault)
        XCTAssertEqual(link.settingWrites.last, .write(.bell, Data([0x16, 1])))
    }

    func testMovingOrLowBatteryPreventsStartingBellTransfer() async throws {
        let link = try TestBikeLink()
        let bike = await connect(link)
        let clip = try makeClip()
        link.values[.battery] = Data([19])
        await bike.upload(clip)
        XCTAssertEqual(bike.message, VanMoofError.lowBattery.localizedDescription)
        link.values[.battery] = Data([20])
        link.values[.speed] = Data([2, 0, 0, 0])
        await bike.upload(clip)
        XCTAssertEqual(bike.message, VanMoofError.notParked.localizedDescription)
        XCTAssertFalse(link.events.contains(.subscribe))
        XCTAssertTrue(link.settingWrites.isEmpty)
    }

    func testBellTransferErrorOrDisconnectNeverSelectsCustomSlot() async throws {
        let link = try TestBikeLink()
        let bike = await connect(link)
        let clip = try makeClip()
        link.rejectBellMetadata = true
        await bike.upload(clip)
        XCTAssertEqual(link.settingWrites, [.write(.bellMetadata, clip.metadata)])
        XCTAssertEqual(bike.settings?.bell, .factoryDefault)
        XCTAssertNil(bike.progress)
        XCTAssertNotNil(bike.message)

        link.events.removeAll()
        link.rejectBellMetadata = false
        link.disconnectOnBellBlock = true
        await bike.upload(clip)
        XCTAssertEqual(link.settingWrites.map(\.field), [.bellMetadata, .bellBlock])
        XCTAssertFalse(link.connected)
        XCTAssertNil(bike.settings)
        XCTAssertNil(bike.progress)
        XCTAssertNil(link.onTransferStatus)
        XCTAssertFalse(bike.busy)
        XCTAssertNotNil(bike.message)

        await bike.connect(to: link.id)
        XCTAssertEqual(bike.settings?.bell, .factoryDefault)
    }

    private func connect(_ link: TestBikeLink) async -> VanMoofBike {
        let bike = VanMoofBike(link: link, loadOwnerKey: { link.key })
        await bike.connect(to: link.id)
        XCTAssertNotNil(bike.settings, bike.message ?? "No bike settings")
        return bike
    }

    private func makeClip() throws -> VanMoofBellClip {
        try VanMoofBellClip(pcm: Data(repeating: 0x01, count: 256))
    }
}

@MainActor
private final class TestBikeLink: VanMoofTransport {
    enum Event: Equatable {
        case connect, close, subscribe, read(VanMoofField), write(VanMoofField, Data)

        var field: VanMoofField? {
            switch self {
            case .read(let field), .write(let field, _): field
            default: nil
            }
        }
    }

    // Public AES test vector. Not credentials for any bike.
    static let testKey = "000102030405060708090a0b0c0d0e0f"
    let key: VanMoofOwnerKey
    let id = UUID()
    let maxWrite = 38 // Shorter than the application's 240-byte ceiling.
    let nearby: [NearbyVanMoof] = []
    let scanning = false
    var notice: String?
    private(set) var connected = false
    var onTransferStatus: ((Data) -> Void)?

    var values: [VanMoofField: Data] = [
        .firmware: Data("1.09.03".utf8), .shifterFirmware: Data("0.237".utf8),
        .battery: Data([80]), .speed: Data(count: 4), .shiftPoints: Data([10, 17, 21, 8, 15, 19]),
        .shiftMode: Data([0]), .profile: Data([0, 0]), .bell: Data([0x16])
    ]
    var events: [Event] = []
    var profileReadbackDelay = 0
    var ignoreProfileWrites = false
    var rejectBellMetadata = false
    var disconnectOnBellBlock = false
    private var pendingProfile: (value: Data, reads: Int)?
    private var authenticated = false
    private var nonceCounter: UInt8 = 0
    private var nonce: Data?

    var settingWrites: [Event] {
        events.filter { if case .write(let field, _) = $0 { field != .keyIndex } else { false } }
    }

    init() throws { key = try VanMoofOwnerKey(hex: Self.testKey, id: "7") }

    func scan() {}

    func connect(to id: UUID) async throws {
        guard id == self.id, !connected else { throw VanMoofError.disconnected }
        events.append(.connect)
        connected = true
        authenticated = false
        notice = nil
    }

    func close(_ reason: (any Error)?) {
        events.append(.close)
        connected = false
        authenticated = false
        nonce = nil
        onTransferStatus = nil
        notice = reason?.localizedDescription
    }

    func supports(_ field: VanMoofField, _ operation: CBCharacteristicProperties) -> Bool {
        if operation == .read { return values[field] != nil }
        return operation == .write && [.profile, .shiftMode, .bell, .bellMetadata, .bellBlock].contains(field)
    }

    func observeTransferStatus() async throws {
        guard connected, authenticated else { throw VanMoofError.disconnected }
        events.append(.subscribe)
    }

    func read(_ field: VanMoofField) async throws -> Data {
        guard connected else { throw VanMoofError.disconnected }
        events.append(.read(field))
        if field == .challenge {
            nonceCounter &+= 1
            let challenge = Data([nonceCounter, 0xa1, 0xa2, 0xa3])
            nonce = challenge
            return challenge
        }
        guard authenticated else { throw VanMoofError.invalidKey }
        if field == .profile, let pendingProfile {
            if pendingProfile.reads == 0 {
                values[.profile] = pendingProfile.value
                self.pendingProfile = nil
            } else {
                self.pendingProfile?.reads -= 1
            }
        }
        guard let bytes = values[field] else { throw VanMoofError.unavailable }
        return try encryptedReply(bytes)
    }

    func write(_ data: Data, to field: VanMoofField) async throws {
        guard connected, data.count <= maxWrite else { throw VanMoofError.disconnected }
        if field == .bellBlock {
            guard authenticated else { throw VanMoofError.invalidKey }
            events.append(.write(field, data))
            if disconnectOnBellBlock {
                close(VanMoofError.disconnected)
                throw VanMoofError.disconnected
            }
            return
        }
        guard let nonce else { throw VanMoofError.invalidResponse }
        self.nonce = nil // Each protected write must fetch a fresh challenge.
        if field == .keyIndex {
            guard data == (try key.authenticate(nonce: nonce)) else { throw VanMoofError.invalidKey }
            events.append(.write(field, data))
            authenticated = true
            return
        }
        guard authenticated else { throw VanMoofError.invalidKey }
        let length: Int
        switch field {
        case .bellMetadata: length = 9
        case .shiftMode: length = 1
        case .profile, .bell: length = 2
        default: throw VanMoofError.unavailable
        }
        let plain = try key.open(data)
        let payload = Data(plain.dropFirst(nonce.count).prefix(length))
        guard payload.count == length, plain.starts(with: nonce),
              plain.dropFirst(nonce.count + length).allSatisfy({ $0 == 0 }) else { throw VanMoofError.invalidResponse }
        events.append(.write(field, payload))
        switch field {
        case .bellMetadata:
            if rejectBellMetadata { onTransferStatus?(try encryptedReply(Data([0x16]))) }
        case .profile:
            guard !ignoreProfileWrites else { return }
            pendingProfile = (Data([payload[0], 0]), profileReadbackDelay)
        default:
            values[field] = payload
        }
    }

    private func encryptedReply(_ bytes: Data) throws -> Data {
        Data(try key.authenticate(nonce: bytes).prefix(16)) // AES payload without the authentication trailer.
    }
}
