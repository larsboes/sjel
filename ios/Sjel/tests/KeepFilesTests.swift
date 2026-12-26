import LearningKit
import RoomsKit
import RoomsUI
import SjelKit
import XCTest
@testable import Sjel

/// A save never replaces a file or a note that it did not write, and never stops the interface.
@MainActor
final class KeepFilesTests: XCTestCase {
    private var temp: URL!
    private var root: URL { temp.appending(path: "Vault", directoryHint: .isDirectory) }

    override func setUp() async throws {
        temp = .temporaryDirectory.appending(path: "keep-files-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: temp) }

    private func vault() -> Vault {
        setenv("SJEL_VAULT", root.path, 1)
        defer { unsetenv("SJEL_VAULT") }
        return Vault()
    }

    private func write(_ data: Data, to path: String) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    private func names(_ path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.appending(path: path).path).sorted()
    }

    // MARK: Notes that cannot be read

    /// One byte that is not UTF-8 makes the whole note unreadable.
    private let unreadable = Data("# Note\n\n- an old line\n".utf8) + [0xFF]

    private func reflect() -> ReflectStore {
        ReflectStore(sharedStore: ReflectSharedStore(fileURL: temp.appending(path: "reflect-state.json")))
    }

    private func wait(_ what: String, until condition: () throws -> Bool) async throws {
        for _ in 0..<200 {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Waited too long for: \(what)")
    }

    func testACardKeepsANoteThatCannotBeRead() async throws {
        let note = try write(unreadable, to: "Resources/Vocab.md"), store = reflect(), vault = vault()
        store.addLearningCard(vault: vault, kind: .vocab, title: "Saudade", snippet: "longing")
        try await wait("the end of the save") { try store.lastError != nil || Data(contentsOf: note) != unreadable }
        XCTAssertEqual(try Data(contentsOf: note), unreadable)

        try Data("# Vocab\n".utf8).write(to: note)
        store.addLearningCard(vault: vault, kind: .vocab, title: "Saudade", snippet: "longing")
        try await wait("the card") { try String(contentsOf: note, encoding: .utf8) == "# Vocab\n\n- **Saudade** — longing\n" }
    }

    func testADigestKeepsANoteThatCannotBeRead() async throws {
        let note = try write(unreadable, to: "Journal/Reflections/Weekly Digest.md"), store = reflect(), vault = vault()
        let failed = await store.exportWeeklyDigest(vault: vault)
        XCTAssertNil(failed)
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(try Data(contentsOf: note), unreadable)

        try Data("# Weekly Digest\n".utf8).write(to: note)
        let saved = await store.exportWeeklyDigest(vault: vault)
        XCTAssertNotNil(saved)
        XCTAssertTrue(try String(contentsOf: note, encoding: .utf8).hasPrefix("# Weekly Digest\n\n## Week ending "))
    }

    // MARK: Tickets

    private func leg(_ seat: String) -> ParsedTicketLeg {
        ParsedTicketLeg(code: "ICE 100", origin: "Alpha", destination: "Beta", departsISO: "2027-01-10T09:40+01:00",
                        arrivesISO: "2027-01-10T12:10+01:00", coachSeat: seat)
    }

    private func save(_ ticket: String, seat: String, in vault: Vault) async throws -> String {
        let note = try await VaultTripStore.saveImportedLegs(vault: vault, tripTitle: "Coast", legs: [leg(seat)], pdfData: Data(ticket.utf8))
        return try String(contentsOf: root.appending(path: "\(VaultTripStore.tripsFolder)/\(note)"), encoding: .utf8)
    }

    func testTwoTicketsForOneTrainAreTwoFilesWithTwoLinks() async throws {
        let vault = vault(), folder = "\(VaultTripStore.tripsFolder)/Tickets"
        _ = try await save("first", seat: "Seat 1", in: vault)
        var note = try await save("second", seat: "Seat 2", in: vault)
        XCTAssertEqual(try names(folder), ["2027-01-10-ICE100-ticket 2.pdf", "2027-01-10-ICE100-ticket.pdf"])
        for (seat, name, text) in [("Seat 1", "2027-01-10-ICE100-ticket.pdf", "first"), ("Seat 2", "2027-01-10-ICE100-ticket 2.pdf", "second")] {
            XCTAssertTrue(note.contains("\(seat) · [[\(folder)/\(name)]]"), note)
            XCTAssertEqual(try? String(contentsOf: root.appending(path: "\(folder)/\(name)"), encoding: .utf8), text)
        }

        // The same ticket again is no new ticket.
        let before = note
        note = try await save("second", seat: "Seat 2", in: vault)
        XCTAssertEqual(note, before)
        XCTAssertEqual(try names(folder).count, 2)
    }

    /// Holds the ticket as a slow iCloud would, and counts how often the main actor gets a turn meanwhile.
    func testTheInterfaceAnswersWhileATicketIsCopied() async throws {
        let vault = vault(), folder = "\(VaultTripStore.tripsFolder)/Tickets"
        let ticket = try write(Data(), to: "\(folder)/other.pdf").deletingLastPathComponent().appending(path: "2027-01-10-ICE100-ticket.pdf")
        let held = expectation(description: "held"), released = expectation(description: "released")
        DispatchQueue.global().async {
            NSFileCoordinator().coordinate(writingItemAt: ticket, options: .forReplacing, error: nil) { _ in
                held.fulfill()
                Thread.sleep(forTimeInterval: 1)
            }
            released.fulfill()
        }
        await fulfillment(of: [held], timeout: 5)
        var turns = 0
        let counter = Task { while !Task.isCancelled { turns += 1; try? await Task.sleep(for: .milliseconds(20)) } }
        let started = ContinuousClock.now
        _ = try await save("first", seat: "Seat 1", in: vault)
        let waited = ContinuousClock.now - started
        counter.cancel()
        XCTAssertGreaterThan(waited, .milliseconds(500), "The copy must have waited for the held file")
        XCTAssertGreaterThan(turns, 10)
        await fulfillment(of: [released], timeout: 5)
    }

    // MARK: Scans

    private func scan(_ text: String, vault: Vault) throws -> ObjectScanModel {
        let model = ObjectScanModel(store: CaptureStore(root: temp.appending(path: "Captures", directoryHint: .isDirectory)))
        model.configure(item: "Desk", vault: vault)
        let file = temp.appending(path: "\(text).usdz")
        try Data(text.utf8).write(to: file)
        model.pendingModel = .init(name: "Desk 2026-01-02.usdz", url: file, day: "2026-01-02", dimensionsCM: (120, 60, 75))
        return model
    }

    func testASecondObjectScanOnOneDayKeepsTheFirst() async throws {
        let vault = vault(), server = SampleRecordServer(), folder = "Atlas/Items/Assets/Desk"
        vault.gear = GearModel(server.store(), read: Vault.gearReader(root))
        let first = try scan("first", vault: vault)
        await first.retrySave()
        XCTAssertEqual(first.phase, .done, first.status)

        // The model is stored, the web app refuses its measurements, and the owner taps Retry Save.
        server.set { $0.editable = false }
        let second = try scan("second", vault: vault)
        await second.retrySave()
        XCTAssertEqual(second.phase, .saveFailed, second.status)
        server.set { $0.editable = true }
        await second.retrySave()
        XCTAssertEqual(second.phase, .done, second.status)
        XCTAssertTrue(second.status.contains("Desk 2026-01-02 2.usdz (120 × 60 × 75 cm)"), second.status)

        XCTAssertEqual(try names(folder), ["Desk 2026-01-02 2.usdz", "Desk 2026-01-02.usdz"])
        XCTAssertEqual(try String(contentsOf: root.appending(path: "\(folder)/Desk 2026-01-02.usdz"), encoding: .utf8), "first")
        await vault.gear.load()
        XCTAssertEqual(vault.gear.item(named: "Desk")?.modelURL?.lastPathComponent, "Desk 2026-01-02 2.usdz", "The item shows the newest scan")
    }

    func testTwoRoomScansInOneMinuteHaveTwoFolders() throws {
        let files = VaultFiles(root: root), date = Date(timeIntervalSince1970: 1_800_000_000)
        let stamps = try (0..<3).map { _ in try files.makeScanFolder(in: "Areas/Housing/Flat/Scans", date: date) }
        XCTAssertEqual(stamps, [0, 60, 120].map { scanStamp(date.addingTimeInterval($0)) })
        XCTAssertEqual(try names("Areas/Housing/Flat/Scans"), stamps)
    }
}
