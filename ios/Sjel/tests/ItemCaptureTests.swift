import ImageIO
import RoomsKit
import RoomsUI
import SjelKit
import UniformTypeIdentifiers
import XCTest
@testable import Sjel

/// The files and records of the item screens, against a temporary vault and a stand-in for the web app.
final class ItemCaptureTests: XCTestCase {
    private var root: URL!
    private var items: URL { root.appending(path: "Atlas/Items") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "ItemCaptureTests-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: items, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @MainActor
    private func gear(_ server: SampleRecordServer) async -> GearModel {
        let gear = GearModel(server.store(), read: Vault.gearReader(root))
        await gear.load()
        return gear
    }

    @MainActor
    func testTheItemsComeFromTheWebAppAndTheirPhotosFromTheVault() async throws {
        let folder = items.appending(path: "Assets/Lamp")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["Lamp 2026-01-01.jpg", "Lamp 2026-01-02.jpg"] { try Data("x".utf8).write(to: folder.appending(path: name)) }
        let gear = await gear(SampleRecordServer(SharedRecord(id: "a", name: "Lamp", revision: "1", fields: ["category": "Tech", "width_cm": 24, "depth_cm": 30])))
        XCTAssertEqual(gear.items.map(\.name), ["Lamp"])
        XCTAssertEqual(gear.items.first?.category, "tech")
        XCTAssertEqual(gear.items.first?.dimensionsLabel, "24×30 cm")
        XCTAssertEqual(gear.items.first?.photoURL?.lastPathComponent, "Lamp 2026-01-02.jpg")
        XCTAssertEqual(Vault.gearReader(nil)(gear.items.map(\.record)).map(\.photoURL), [nil], "without the vault the item stays, without its photo")
    }

    @MainActor
    func testArchivingKeepsAnArchivedNoteWithTheSameName() throws {
        let archive = root.appending(path: "Resources/Archive"), inbox = root.appending(path: "Inbox")
        for folder in [archive, inbox] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try "old".write(to: archive.appending(path: "Idea.md"), atomically: true, encoding: .utf8)
        try "new".write(to: inbox.appending(path: "Idea.md"), atomically: true, encoding: .utf8)
        try vault().moveInboxItem("Inbox/Idea.md", .archive)
        XCTAssertEqual(try String(contentsOf: archive.appending(path: "Idea.md"), encoding: .utf8), "old")
        XCTAssertEqual(try String(contentsOf: archive.appending(path: "Idea 2.md"), encoding: .utf8), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appending(path: "Idea.md").path))
    }

    /// Inbox notes with invented text in the temporary vault.
    private func writeInbox(_ notes: [String: String]) throws -> URL {
        let inbox = root.appending(path: "Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        for (name, text) in notes { try text.write(to: inbox.appending(path: name), atomically: true, encoding: .utf8) }
        return inbox
    }

    @MainActor
    func testTheNoteThatCollectsQuickCapturesStaysInTheInbox() throws {
        let inbox = try writeInbox(["Inbox.md": "# Inbox\n\n## Quick capture\n- An invented capture\n", "Idea.md": "idea"])
        let note = inbox.appending(path: "Inbox.md"), before = try Data(contentsOf: note)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "Link"), withDestinationURL: inbox)
        let vault = vault()
        for path in [VaultCapture.inboxNote, "Inbox/./Inbox.md", "Inbox/Reels/../Inbox.md", "//Inbox//Inbox.md", "inbox/INBOX.md", "Link/Inbox.md"] {
            let calls: [(String, () throws -> Void)] = [
                ("archive", { try vault.moveInboxItem(path, .archive) }),
                ("file", { try vault.moveInboxItem(path, .file(folder: "Atlas/Notes", title: "Moved", tags: ["x"])) }),
                ("delete", { try vault.moveInboxItem(path, .delete) }),
            ]
            for (name, call) in calls {
                XCTAssertThrowsError(try call(), "\(name) \(path)") { error in
                    XCTAssertTrue(error is ScanError && error.localizedDescription.contains("stays in the inbox"), "\(name) \(path): \(error)")
                }
                XCTAssertEqual(try Data(contentsOf: note), before, "\(name) \(path)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "Resources/Archive").path), "a refusal must come before any change")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "Atlas/Notes").path))
        XCTAssertEqual(try vault.inboxItems().filter(\.collectsCaptures).map(\.id), [VaultCapture.inboxNote], "the note stays listed")
        XCTAssertEqual(Vault.readInboxSummary(root: root), .init(count: 1, newestTitle: "Idea"))
        try FileManager.default.removeItem(at: inbox.appending(path: "Idea.md"))
        XCTAssertEqual(Vault.readInboxSummary(root: root), .init(count: 0, newestTitle: nil))
    }

    @MainActor
    func testAnOrdinaryInboxNoteStillArchivesFilesAndDeletes() throws {
        // `Inbox.md` in another folder is an ordinary note.
        let inbox = try writeInbox(["A.md": "a", "B.md": "b", "C.md": "c"])
        try FileManager.default.createDirectory(at: inbox.appending(path: "Reels"), withIntermediateDirectories: true)
        try "reel".write(to: inbox.appending(path: "Reels/Inbox.md"), atomically: true, encoding: .utf8)
        let vault = vault()
        try vault.moveInboxItem("Inbox/A.md", .archive)
        let filed = try vault.moveInboxItem("Inbox/B.md", .file(folder: "Atlas/Notes", title: "B", tags: []))
        try vault.moveInboxItem("Inbox/C.md", .delete)
        try vault.moveInboxItem("Inbox/Reels/Inbox.md", .archive)
        XCTAssertEqual(try String(contentsOf: root.appending(path: "Resources/Archive/A.md"), encoding: .utf8), "a")
        XCTAssertEqual(try String(contentsOf: root.appending(path: "Resources/Archive/Inbox.md"), encoding: .utf8), "reel")
        XCTAssertTrue(try String(contentsOf: root.appending(path: filed.to), encoding: .utf8).contains("b"), filed.to)
        XCTAssertEqual(try vault.inboxItems(), [])
    }

    @MainActor
    func testEveryInboxMoveCanBeTakenBack() throws {
        let inbox = try writeInbox(["A.md": "---\ntype: note\n---\ntext\n"]), path = "Inbox/A.md"
        let note = inbox.appending(path: "A.md"), before = try Data(contentsOf: note), vault = vault()
        for action in [Vault.InboxAction.archive, .delete, .file(folder: "Atlas/Notes", title: "Better name", tags: ["herbs"])] {
            let change = try vault.moveInboxItem(path, action)
            XCTAssertFalse(FileManager.default.fileExists(atPath: note.path), change.to)
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appending(path: change.to).path), change.to)
            try Vault.undoInboxMove(change, root: root)
            XCTAssertEqual(try Data(contentsOf: note), before, change.to)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: change.to).path), change.to)
        }
        // A second deleted note with the same name does not replace the first one.
        XCTAssertEqual(try vault.moveInboxItem(path, .delete).to, ".trash/Inbox/A.md")
        try Data("new".utf8).write(to: note)
        let second = try vault.moveInboxItem(path, .delete)
        XCTAssertEqual(second.to, ".trash/Inbox/A 2.md")
        // Neither does Undo replace a new note, and an edit after the move stays.
        try Data("newest".utf8).write(to: note)
        XCTAssertThrowsError(try Vault.undoInboxMove(second, root: root))
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "newest")
        XCTAssertEqual(try String(contentsOf: root.appending(path: second.to), encoding: .utf8), "new")
        let filed = try vault.moveInboxItem(path, .file(folder: "Atlas/Notes", title: "A", tags: ["herbs"]))
        try Data("edited".utf8).write(to: root.appending(path: filed.to))
        try Vault.undoInboxMove(filed, root: root)
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "edited")
    }

    @MainActor
    func testAnInboxThatCannotBeReadIsNotEmpty() throws {
        XCTAssertEqual(try vault().inboxItems(), [], "a vault without an inbox folder has no notes")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("a file, not a folder".utf8).write(to: root.appending(path: "Inbox"))
        XCTAssertThrowsError(try vault().inboxItems())
    }

    @MainActor
    func testTodayUndoesOnlyItsOwnTickAfterSync() async throws {
        let name = "ticks-\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let id = UUID().uuidString.lowercased()
        let task = TodayFeed.Task(title: "Seed tray", project: "Garden", url: URL(string: "https://sjel.example/tasks/\(id)"))
        for offline in [true, false] {
            let server = SampleRecordServer(SharedRecord(id: id, name: task.title, revision: "1", fields: ["status": "doing"]))
            let book = RecordBook(.tasks, store: server.store())
            let ticks = TaskTicks(defaults: defaults, book: book)
            await book.open()
            if offline { server.set { $0.line = .down } }
            await ticks.finish(task, in: vault())
            XCTAssertEqual(book.waiting, offline ? 1 : 0)
            server.set { $0.line = .up }
            await book.refresh()
            XCTAssertEqual(server.record(id)?.fields["status"], "done")
            // Scheduling a task also leaves an Undo button on the same book.
            book.report("Calendar event added") { XCTFail("The calendar entry must stay") }
            let later = book.last
            await ticks.undo(in: vault())
            XCTAssertNil(ticks.problem)
            XCTAssertEqual(server.record(id)?.fields["status"], "doing")
            XCTAssertEqual(book.last, later)
        }
    }

    @MainActor
    func testAFinishedTaskIsWrittenHiddenAndTakenBack() async throws {
        let path = "Projects/Garden/Tasks/Seeds.md", note = root.appending(path: path), text = "---\ntype: task\nstatus: doing\n---\nbody\n"
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: note)
        let name = "ticks-\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let task = TodayFeed.Task(title: "Seeds", project: "Garden", url: URL(string: "obsidian://open?vault=Sample&file=Projects%2FGarden%2FTasks%2FSeeds.md"), doing: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func feed(_ at: Date) -> TodayFeed { TodayFeed(savedAt: at, tasks: .init(at: at, items: [task], count: 9)) }
        let vault = vault(), ticks = TaskTicks(defaults: defaults)
        await ticks.finish(task, in: vault, now: now)
        XCTAssertNil(ticks.problem)
        XCTAssertTrue(try String(contentsOf: note, encoding: .utf8).contains("status: done"))
        // A new start still hides it, until the homelab measured the list after the change arrived.
        let restarted = TaskTicks(defaults: defaults)
        XCTAssertEqual(restarted.applied(to: feed(now + 60))?.tasks.items, [])
        XCTAssertEqual(restarted.applied(to: feed(now + 60))?.tasks.count, 8)
        XCTAssertEqual(restarted.applied(to: feed(now + TaskTicks.travelTime))?.tasks.items, [task])
        await ticks.undo(in: vault)
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), text)
        XCTAssertEqual(ticks.applied(to: feed(now + 60))?.tasks.items, [task])
        // Changed elsewhere: nothing is written, and the task stays.
        try Data(text.replacingOccurrences(of: "doing", with: "cancelled").utf8).write(to: note)
        await ticks.finish(task, in: vault, now: now)
        XCTAssertNotNil(ticks.problem)
        XCTAssertNil(ticks.last)
        XCTAssertEqual(ticks.applied(to: feed(now + 60))?.tasks.items, [task])
    }

    @MainActor
    func testAnAnsweredDecisionIsHiddenUntilALaterListAndTakenBack() async throws {
        let confirm = TodayFeed.Answer(id: "confirm", label: "Confirm")
        let decision = TodayFeed.Decision(id: "a", title: "New", answers: [confirm], evidence: "e")
        func feed(_ at: Date) -> TodayFeed { TodayFeed(savedAt: at, decisions: .init(at: at, items: [decision], count: 1)) }
        func answers(isDown: Bool = false) -> DecisionAnswers {
            DecisionAnswers(DecisionControl(server: SampleHomelabServer.address, send: SampleHomelabServer(isDown: isDown).send))
        }
        let given = answers(), before = Date.now - 60
        await given.give(confirm, to: decision)
        XCTAssertEqual(given.last?.answer, confirm)
        XCTAssertEqual(given.applied(to: feed(before))?.decisions.items, [])
        // The Mac refused it, so a later list of the homelab has it again.
        XCTAssertEqual(given.applied(to: feed(.now + 60))?.decisions.items, [decision])
        await given.undo()
        XCTAssertNil(given.last)
        XCTAssertEqual(given.applied(to: feed(before))?.decisions.items, [decision])

        let offline = answers(isDown: true)
        await offline.give(confirm, to: decision)
        XCTAssertNotNil(offline.problem)
        XCTAssertNil(offline.last)
        XCTAssertEqual(offline.applied(to: feed(before))?.decisions.items, [decision], "Nothing is hidden that was not sent")
        XCTAssertFalse(DecisionAnswers(nil).canAnswer(decision))
    }

    // MARK: Writer

    @MainActor
    private func vault() -> Vault {
        setenv("SJEL_VAULT", root.path, 1)
        defer { unsetenv("SJEL_VAULT") }
        return Vault()
    }

    @MainActor
    private func photo() throws -> URL {
        let url = root.appending(path: "photo-\(UUID())")
        try XCTUnwrap(image().jpegData(compressionQuality: 0.9)).write(to: url)
        return url
    }

    @MainActor
    private func image() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    private func assets(_ name: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: items.appending(path: "Assets/\(name)").path).sorted()
    }

    private func temporaryFile(_ text: String) throws -> URL {
        let url = root.appending(path: "source-\(UUID())")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @MainActor
    func testANewFileNeverReplacesAnother() throws {
        let vault = vault()
        let folder = items.appending(path: "Assets/Lamp")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A dangling link looks free to an existence check, like a file that another writer adds right after it.
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "Lamp 2.jpg"), withDestinationURL: root.appending(path: "gone"))
        var names: [String] = []
        for text in ["a", "b", "c"] {
            names.append(try vault.files.storeNew(temporaryFile(text), named: "Lamp.jpg", in: "Atlas/Items/Assets/Lamp"))
        }
        XCTAssertEqual(names, ["Lamp.jpg", "Lamp 3.jpg", "Lamp 4.jpg"])
        XCTAssertEqual(try names.map { try String(contentsOf: folder.appending(path: $0), encoding: .utf8) }, ["a", "b", "c"])

        let link = items.appending(path: "Taken.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "gone"))
        XCTAssertThrowsError(try vault.createNote("Atlas/Items/Taken.md", text: "new")) {
            XCTAssertEqual($0.localizedDescription, "Atlas/Items/Taken.md already exists.")
        }
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
    }

    @MainActor
    func testAFailedReplacementKeepsTheOldFile() throws {
        let vault = vault()
        let folder = "Atlas/Items/Assets/Lamp"
        try vault.files.store([("Lamp.usdz", temporaryFile("old"))], in: folder)
        XCTAssertThrowsError(try vault.files.store([("Lamp.usdz", root.appending(path: "missing"))], in: folder))
        let stored = items.appending(path: "Assets/Lamp/Lamp.usdz")
        XCTAssertEqual(try String(contentsOf: stored, encoding: .utf8), "old")
        try vault.files.store([("Lamp.usdz", temporaryFile("new"))], in: folder)
        XCTAssertEqual(try String(contentsOf: stored, encoding: .utf8), "new")
        XCTAssertEqual(try assets("Lamp"), ["Lamp.usdz"])
    }

    private let lamp = NewItem(name: "Lamp", status: "owned", category: "household")

    @MainActor
    private func fails(_ save: () async throws -> SavedCapture, line: UInt = #line) async {
        do { _ = try await save(); XCTFail("the save must fail", line: line) } catch {}
    }

    @MainActor
    func testItemPhotoKeepsOrientationButNotLocation() async throws {
        func properties(_ url: URL) throws -> [CFString: Any] {
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        }

        let photo = root.appending(path: "portrait.jpg")
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(photo as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let gps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 34.5, kCGImagePropertyGPSLongitudeRef: "E",
        ]
        let metadata: [CFString: Any] = [kCGImagePropertyGPSDictionary: gps, kCGImagePropertyOrientation: 6]
        let pixels = try XCTUnwrap(image().cgImage?.cropping(to: CGRect(x: 0, y: 0, width: 8, height: 5)))
        CGImageDestinationAddImage(writer, pixels, metadata as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let original = try properties(photo)
        XCTAssertNotNil(original[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(original[kCGImagePropertyOrientation] as? Int, 6)

        let files = try vault().files, gear = await gear(SampleRecordServer())
        let saved = try await files.saveItem(lamp, photos: [photo], gear: gear)
        let copy = try properties(root.appending(path: XCTUnwrap(saved.files.first)))
        XCTAssertNil(copy[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(copy[kCGImagePropertyOrientation] as? Int, 6)
        XCTAssertEqual(copy[kCGImagePropertyPixelWidth] as? Int, pixels.width)
        XCTAssertEqual(copy[kCGImagePropertyPixelHeight] as? Int, pixels.height)
    }

    @MainActor
    func testAnUnreadablePhotoOrPageStopsTheSave() async throws {
        let files = try vault().files, server = SampleRecordServer(), gear = await gear(server)
        let broken = try temporaryFile("no image"), good = try photo()
        await fails { try await files.saveItem(self.lamp, photos: [good, broken], gear: gear) }
        await fails { try await files.saveItem(self.lamp, photos: [good], pages: [good, broken], gear: gear) }
        await fails { try await files.saveItem(self.lamp, photos: [], gear: gear) }
        XCTAssertThrowsError(try files.saveDocument("Letter", pages: [broken]))
        XCTAssertEqual(server.state.withLock { $0.records }, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: items.appending(path: "Assets/Lamp").path))
    }

    @MainActor
    func testAFailedSaveRemovesOnlyItsOwnFiles() async throws {
        let files = try vault().files, server = SampleRecordServer(), gear = await gear(server), photo = try photo()
        let first = try await files.saveItem(lamp, photos: [photo], day: "2026-01-02", gear: gear)
        XCTAssertTrue(first.isNew)
        // Another device changes the text at the same time, so the web app refuses the change.
        server.set { state in
            let old = state.records[0]
            state.records[0] = SharedRecord(id: old.id, name: old.name, revision: "9", fields: old.fields, text: "Other\n")
        }
        await fails { try await files.saveItem(self.lamp, photos: [photo], pages: [photo], existing: "Lamp", day: "2026-01-02", gear: gear) }
        XCTAssertEqual(try assets("Lamp"), ["Lamp 2026-01-02.jpg"])
        // The refusal loaded the newest text, so the next try works.
        let second = try await files.saveItem(lamp, photos: [photo], existing: "Lamp", day: "2026-01-02", gear: gear)
        XCTAssertFalse(second.isNew)
        XCTAssertEqual(try assets("Lamp"), ["Lamp 2026-01-02 2.jpg", "Lamp 2026-01-02.jpg"])
        XCTAssertEqual(server.state.withLock { $0.records[0].text }, "Other\n\n## Photos\n\n![[Atlas/Items/Assets/Lamp/Lamp 2026-01-02 2.jpg]]\n")
    }

    @MainActor
    func testSavingAddsTheItemWithItsPhotosAndDocument() async throws {
        let files = try vault().files, server = SampleRecordServer(), gear = await gear(server), photo = try photo(), id = UUID()
        let saved = try await files.saveItem(lamp, photos: [photo, photo], pages: [photo, photo], id: id, day: "2026-01-02", gear: gear)
        XCTAssertEqual(saved.item, "Lamp")
        XCTAssertEqual(try assets("Lamp"), ["Lamp 2026-01-02 2.jpg", "Lamp 2026-01-02 doc.pdf", "Lamp 2026-01-02.jpg"])
        let record = try XCTUnwrap(server.record(id.uuidString.lowercased()))
        XCTAssertEqual(record.fields, ["status": "owned", "category": "household", "added": "2026-01-02"])
        XCTAssertEqual(record.text, NewItem.text(
            photos: ["![[Atlas/Items/Assets/Lamp/Lamp 2026-01-02.jpg]]", "![[Atlas/Items/Assets/Lamp/Lamp 2026-01-02 2.jpg]]"],
            documents: ["![[Atlas/Items/Assets/Lamp/Lamp 2026-01-02 doc.pdf]]"]
        ))
        XCTAssertNoThrow(try files.verify(saved))
        // A second try of the same row, as after a crash, makes no second item.
        let again = try await files.saveItem(lamp, photos: [photo], id: id, day: "2026-01-02", gear: gear)
        XCTAssertFalse(again.isNew)
        XCTAssertEqual(server.state.withLock { $0.records.count }, 1)
        try FileManager.default.removeItem(at: root.appending(path: saved.files[1]))
        XCTAssertThrowsError(try files.verify(saved), "a missing photo is not a verified save")
    }

    /// A new item never goes into an item that has the same name by chance.
    @MainActor
    func testANewItemWithAKnownNameGetsANumber() async throws {
        let files = try vault().files, server = SampleRecordServer(), gear = await gear(server), photo = try photo()
        for name in ["Lamp", "Lamp 2", "Lamp 3"] {
            let saved = try await files.saveItem(lamp, photos: [photo], day: "2026-01-02", gear: gear)
            XCTAssertEqual(saved.item, name)
        }
        XCTAssertEqual(server.state.withLock { $0.records.map(\.name) }, ["Lamp", "Lamp 2", "Lamp 3"])
    }

    @MainActor
    func testAnExistingItemKeepsItsValuesAndGetsOnlyAMissingPlace() async throws {
        let server = SampleRecordServer(SharedRecord(id: "a", name: "Lamp", revision: "1", fields: ["status": "owned", "container": "[[Box]]"], text: "Mine\n"))
        let files = try vault().files, gear = await gear(server), photo = try photo()
        let other = NewItem(name: "Other", status: "wishlist", category: "tools", location: "Kitchen", container: "Hall Shelf")
        let saved = try await files.saveItem(other, photos: [photo], pages: [photo], existing: "Lamp", day: "2026-01-02", gear: gear)
        XCTAssertEqual(saved.item, "Lamp")
        let record = try XCTUnwrap(server.record("a"))
        XCTAssertEqual(record.fields, ["status": "owned", "location": "Kitchen", "container": "[[Box]]"])
        XCTAssertEqual(record.text, """
        Mine

        ## Photos

        ![[Atlas/Items/Assets/Lamp/Lamp 2026-01-02.jpg]]

        ## Documents

        ![[Atlas/Items/Assets/Lamp/Lamp 2026-01-02 doc.pdf]]

        """)
        await fails { try await files.saveItem(other, photos: [photo], existing: "Gone", gear: gear) }
    }

    @MainActor
    func testWithoutAConnectionThePhotoIsStoredAndTheItemWaits() async throws {
        let server = SampleRecordServer(), files = try vault().files, gear = await gear(server), photo = try photo()
        server.set { $0.line = .down }
        _ = try await files.saveItem(lamp, photos: [photo], day: "2026-01-02", gear: gear)
        XCTAssertEqual(gear.items.map(\.name), ["Lamp"])
        XCTAssertNotNil(gear.items.first?.photoURL)
        XCTAssertNotNil(gear.state)
        server.set { $0.line = .up }
        await gear.load()
        XCTAssertNil(gear.state)
        XCTAssertEqual(server.state.withLock { $0.records.map(\.name) }, ["Lamp"])
    }

    // MARK: Analyzer

    /// Vision must get the picture that UIKit shows, for all eight orientations. Its labels do not work in the simulator.
    @MainActor
    func testVisionGetsEveryPhotoUpright() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let colors: [UIColor] = [.red, .green, .blue, .black, .white, .yellow]
        let stored = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 20), format: format).image { context in
            for (index, color) in colors.enumerated() {
                color.setFill()
                context.fill(CGRect(x: index % 3 * 10, y: index / 3 * 10, width: 10, height: 10))
            }
        }
        let cgImage = try XCTUnwrap(stored.cgImage)
        /// The middle of each 10-pixel tile, as coarse RGB, so colour conversion noise does not count.
        func tiles(_ image: UIImage) throws -> [[Bool]] {
            let size = image.size
            var pixels = [UInt8](repeating: 0, count: Int(size.width * size.height) * 4)
            let context = try XCTUnwrap(CGContext(
                data: &pixels, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: Int(size.width) * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            image.draw(at: .zero)
            UIGraphicsPopContext()
            return stride(from: 5, to: Int(size.height), by: 10).flatMap { y in
                stride(from: 5, to: Int(size.width), by: 10).map { x in
                    let start = (y * Int(size.width) + x) * 4
                    return pixels[start..<start + 3].map { $0 > 127 }
                }
            }
        }
        var seen = Set<[[Bool]]>()
        for raw in 0..<8 {
            let orientation = try XCTUnwrap(UIImage.Orientation(rawValue: raw))
            let expected = UIImage(cgImage: cgImage, scale: 1, orientation: orientation)
            let oriented = try XCTUnwrap(GearItemAnalyzer.uprightInput(expected))
            let actual = UIImage(cgImage: try XCTUnwrap(CIContext().createCGImage(oriented, from: oriented.extent)))
            XCTAssertEqual(actual.size, expected.size, "orientation \(raw)")
            let picture = try tiles(actual)
            XCTAssertEqual(picture, try tiles(expected), "orientation \(raw)")
            seen.insert(picture + [[actual.size.width > actual.size.height]])
        }
        XCTAssertEqual(seen.count, 8, "the picture must tell all orientations apart")
    }
}
