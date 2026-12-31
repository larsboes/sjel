import RoomsKit
import RoomsUI
import SjelKit
import UIKit
import XCTest
@testable import Sjel

/// The capture tray from the photo to the vault and the web app, with invented results and temporary folders.
@MainActor
final class CaptureTrayTests: XCTestCase {
    private var root: URL!
    private var vaultRoot: URL { root.appending(path: "Vault", directoryHint: .isDirectory) }
    private var draftRoot: URL { root.appending(path: "Drafts", directoryHint: .isDirectory) }
    private var defaults: UserDefaults!
    private var server: SampleRecordServer!
    private var gear: GearModel!
    private let suite = "CaptureTrayTests"

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "CaptureTrayTests-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: vaultRoot.appending(path: "Atlas/Items"), withIntermediateDirectories: true)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        server = SampleRecordServer()
        gear = GearModel(server.store(), read: Vault.gearReader(vaultRoot))
    }

    override func tearDown() async throws { try FileManager.default.removeItem(at: root) }

    /// Knows a photo by its width.
    private struct Recognizer: PhotoRecognizing {
        var results: [Int: PhotoEvidence] = [:]
        func evidence(in photo: UIImage) async -> PhotoEvidence { results[Int(photo.size.width * photo.scale)] ?? PhotoEvidence() }
        func suggestion(for evidence: PhotoEvidence, fallback: GearItemAnalyzer.Suggestion) async -> GearItemAnalyzer.Suggestion { fallback }
        /// Smaller than the photo, so a test can tell them apart.
        static let cutoutWidth = 40
        func cutout(of photo: UIImage) async -> UIImage? {
            photo.cgImage?.cropping(to: CGRect(x: 0, y: 0, width: Self.cutoutWidth, height: Self.cutoutWidth)).map { UIImage(cgImage: $0) }
        }
    }

    private static let one = [CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)]
    private static let shelfBoxes = [CGRect(x: 0.6, y: 0.1, width: 0.3, height: 0.2), CGRect(x: 0.1, y: 0.12, width: 0.3, height: 0.2), CGRect(x: 0.2, y: 0.6, width: 0.3, height: 0.3)]
    private static func label(_ name: String, precise: Bool = true) -> PhotoEvidence {
        PhotoEvidence(labels: [.init(name: name, isPrecise: precise)], objects: one)
    }
    private let recognizer = Recognizer(results: [
        101: label("lamp"), 102: label("jacket"), 103: label("mug", precise: false), 104: PhotoEvidence(barcodes: ["42"]),
        105: PhotoEvidence(text: ["Sample Warranty", "a", "b", "c", "d"], pageArea: 0.6), 106: PhotoEvidence(objects: shelfBoxes),
    ])

    private func photo(_ width: Int) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: width, height: 200), format: format).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: 200))
        }.jpegData(compressionQuality: 0.9))
    }

    private func newTray() -> CaptureTray { CaptureTray(store: CaptureDraftStore(root: draftRoot), recognizer: recognizer, defaults: defaults) }

    private func tray(_ widths: Int...) async throws -> CaptureTray {
        let tray = newTray()
        await tray.open(gear)
        for width in widths { await tray.add(try photo(width)) }
        await tray.settle()
        return tray
    }

    private func reopened() async -> CaptureTray {
        let tray = newTray()
        await tray.open(gear)
        await tray.settle()
        return tray
    }

    private func item(_ name: String) { server.set { $0.records.append(SharedRecord(id: name, name: name, revision: "1")) } }
    private func record(_ name: String) throws -> SharedRecord { try XCTUnwrap(server.state.withLock { $0.records.first { $0.name == name } }) }
    private func names() -> [String] { server.state.withLock { $0.records.map(\.name).sorted() } }
    private func storedPhotos() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: draftRoot.appending(path: "Photos").path)) ?? []).sorted()
    }

    // MARK: Recognition

    func testEachPhotoGetsItsKindAndOnlyStrongEvidenceIsReady() async throws {
        let tray = try await tray(101, 103, 104, 105, 106, 999)
        XCTAssertEqual(tray.drafts.map(\.kind), [.item, .item, .code, .document, .shelf, .item])
        XCTAssertEqual(tray.drafts.map(\.name), ["Lamp", "Mug", "", "Sample Warranty", "", ""])
        XCTAssertEqual(tray.drafts.map(tray.isReady), [true, false, false, true, false, false])
        XCTAssertEqual(tray.drafts.map(\.nothingRecognized), [false, false, false, false, false, true])
        XCTAssertEqual(CapturePlan.groups(tray.drafts).map(\.title), ["Not Recognized", "Items", "Shelves", "Documents", "Codes"])
        XCTAssertTrue(tray.drafts[5].shownName.hasPrefix("Item 20"), tray.drafts[5].shownName)
        XCTAssertEqual(tray.drafts[2].barcode, "42")
    }

    func testAGuessFromTheLanguageModelIsNotReady() {
        let evidence = PhotoEvidence(labels: [.init(name: "lamp", isPrecise: true)], objects: Self.one)
        XCTAssertTrue(PhotoClassifier.decide(evidence, suggestion: .init(name: "Lamp", category: "household")).isSure)
        XCTAssertFalse(PhotoClassifier.decide(evidence, suggestion: .init(name: "Acme Lamp 3000", category: "household")).isSure)
        XCTAssertFalse(PhotoClassifier.decide(evidence, suggestion: .init(name: "Lamp", category: "other")).isSure)
        var two = evidence
        two.objects = [CGRect(x: 0, y: 0, width: 0.3, height: 0.3), CGRect(x: 0.6, y: 0.6, width: 0.3, height: 0.3)]
        XCTAssertFalse(PhotoClassifier.decide(two, suggestion: .init(name: "Lamp", category: "household")).isSure)
    }

    func testACodeOnAKnownThingStaysAnItem() {
        var evidence = Self.label("camera")
        evidence.barcodes = ["42"]
        let found = PhotoClassifier.decide(evidence, suggestion: .init(name: "Camera", category: "tech"))
        XCTAssertEqual(found.kind, .item)
        XCTAssertEqual(found.barcode, "42")
    }

    func testALateResultKeepsTheOwnersValues() {
        var draft = CaptureDraft(files: ["a"])
        draft.edit(.name, "My Jacket")
        draft.edit(.size, "M")
        draft.edit(.size, "")
        draft.edit(.category, "other")
        draft.choose(.shelf)
        draft.finish(PhotoRecognition(kind: .item), suggestion: .init(name: "Shoe", category: "footwear", brand: "Acme", size: "43", color: "Red", summary: "A shoe."))
        XCTAssertEqual([draft.name, draft.category, draft.brand, draft.size, draft.color], ["My Jacket", "footwear", "Acme", "", "Red"])
        XCTAssertEqual(draft.kind, .shelf)
        XCTAssertEqual(draft.newItem().summary, "", "the suggested sentence names another thing")
    }

    // MARK: Duplicates

    func testALikelyDuplicateAsksAndNeverJoinsByItself() async throws {
        item("Lamp")
        let tray = try await tray(101, 101)
        let first = tray.drafts[0], second = tray.drafts[1]
        XCTAssertEqual(tray.question(for: first), .item("Lamp", .sameName))
        XCTAssertEqual(tray.question(for: second), .row(first.id, name: "Lamp"))
        XCTAssertTrue(tray.readyIDs.isEmpty)

        // Without an answer, a save makes new items.
        await tray.save(tray.savableIDs, to: vaultRoot, gear: gear, day: "2026-01-02")
        XCTAssertEqual(names(), ["Lamp", "Lamp 2", "Lamp 3"])
        XCTAssertEqual(try record("Lamp").revision, "1")
    }

    func testAnAnswerSendsThePhotoIntoTheExistingItem() async throws {
        item("Lamp")
        let tray = try await tray(101)
        tray.update(tray.drafts[0].id) { $0.answer = .existing("Lamp"); $0.isChecked = true }
        XCTAssertEqual(tray.readyIDs.count, 1)
        await tray.save(tray.readyIDs, to: vaultRoot, gear: gear, day: "2026-01-02")
        XCTAssertEqual(tray.notice, .init(text: "Saved: 1 existing item updated.", isProblem: false))
        XCTAssertTrue(try record("Lamp").text.contains("![[Atlas/Items/Assets/Lamp/Lamp 2026-01-02.jpg]]"))
    }

    func testMergingAnItemWithItsCodeAndReceiptKeepsEveryPhoto() async throws {
        let tray = try await tray(104, 105, 101)
        let files = Set(tray.drafts.flatMap(\.photos).map(\.file))
        tray.merge(Set(tray.drafts.map(\.id)))
        let merged = try XCTUnwrap(tray.drafts.first)
        XCTAssertEqual(tray.drafts.count, 1)
        XCTAssertEqual(Set(merged.photos.map(\.file)), files)
        XCTAssertEqual([merged.name, merged.barcode, merged.kind.rawValue], ["Lamp", "42", "item"])
        await tray.save([merged.id], to: vaultRoot, gear: gear, day: "2026-01-02")
        let text = try record("Lamp").text
        XCTAssertEqual(try record("Lamp").fields["barcode"]?.text, "42")
        XCTAssertTrue(text.contains("Lamp 2026-01-02 2.jpg]]") && text.contains("Lamp 2026-01-02 doc.pdf]]"), text)
    }

    // MARK: Shelves and places

    func testShelfBoxesDropTheShelfAndDoublesAndFollowTheBoards() {
        let whole = CGRect(x: 0, y: 0, width: 0.85, height: 0.86), speck = CGRect(x: 0.5, y: 0.5, width: 0.05, height: 0.05)
        let double = CGRect(x: 0.61, y: 0.11, width: 0.28, height: 0.18)
        let found = ShelfSplit.items(in: [whole, speck, double] + Self.shelfBoxes)
        XCTAssertEqual(found.map { ($0.minX * 100).rounded() }, [10, 60, 20])
    }

    func testASplitShelfKeepsItsPhotoAndItsItemsNameIt() async throws {
        let tray = try await tray(106)
        let shelf = tray.drafts[0]
        await tray.split(shelf.id, into: try XCTUnwrap(shelf.recognition).parts)
        await tray.settle()
        XCTAssertEqual(tray.drafts.count, 4)
        XCTAssertEqual(tray.drafts[0].photos, shelf.photos)
        XCTAssertEqual(tray.drafts.dropFirst().map(\.shelfDraft), [shelf.id, shelf.id, shelf.id])
        let crop = try XCTUnwrap(PhotoFile.image(at: tray.store.url(tray.drafts[1].photos[0].file), maxPixels: 1000))
        XCTAssertEqual(crop.size.height, 0.26 * 200, accuracy: 2)

        // The name of the shelf can still change, and saving one item saves its shelf first.
        tray.update(shelf.id) { $0.edit(.name, "Hall Shelf") }
        XCTAssertEqual(tray.placeTitle(of: tray.drafts[1]), "Hall Shelf")
        tray.update(tray.drafts[1].id) { $0.edit(.name, "Box") }
        await tray.save([tray.drafts[1].id], to: vaultRoot, gear: gear, day: "2026-01-02")
        XCTAssertEqual(names(), ["Box", "Hall Shelf"])
        XCTAssertEqual(try record("Box").fields["container"]?.text, "Hall Shelf")
        XCTAssertEqual(tray.drafts.map(\.place.shelf), ["Hall Shelf", "Hall Shelf"])
    }

    func testAnUnsavedShelfKeepsItsItems() async throws {
        let tray = try await tray(106)
        await tray.split(tray.drafts[0].id, into: Self.shelfBoxes)
        await tray.settle()
        let shelf = tray.drafts[0]
        try Data("no image".utf8).write(to: tray.store.url(shelf.photos[0].file))
        await tray.save(tray.savableIDs, to: vaultRoot, gear: gear, day: "2026-01-02")
        XCTAssertEqual(tray.drafts.count, 4)
        XCTAssertTrue(tray.drafts.allSatisfy { $0.problem != nil })
        XCTAssertEqual(names(), [])
        tray.delete([shelf.id])
        XCTAssertEqual(tray.drafts.compactMap(\.shelfDraft), [])
        await tray.settle()
    }

    func testOnePlaceGoesOnSeveralRowsAndIsOfferedNextTime() async throws {
        let tray = try await tray(101, 102, 103)
        let place = CapturePlace(room: "Kitchen", shelf: "Hall Shelf")
        tray.setPlace(place, on: Set(tray.drafts.prefix(2).map(\.id)))
        XCTAssertEqual(tray.drafts.map(\.place), [place, place, CapturePlace()])
        await tray.writeNow()
        let next = await reopened()
        XCTAssertEqual(next.lastPlace, place)
        await next.add(try photo(101))
        await next.settle()
        XCTAssertEqual(next.drafts.last?.place, CapturePlace(), "a suggestion is not applied by itself")
        XCTAssertEqual(next.rooms.first, "Kitchen")
        XCTAssertEqual(next.shelves, ["Hall Shelf"])
    }

    // MARK: Keeping and saving

    func testACutoutIsSavedBesideItsPhoto() async throws {
        let tray = try await tray(101)
        XCTAssertTrue(tray.drafts[0].usesCutout)
        await tray.save(tray.savableIDs, to: vaultRoot, gear: gear, day: "2026-01-02")
        let assets = vaultRoot.appending(path: "Atlas/Items/Assets/Lamp").path
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: assets).sorted(), ["Lamp 2026-01-02 2.jpg", "Lamp 2026-01-02.jpg"])
        let shown = try XCTUnwrap(gear.item(named: "Lamp")?.photoURL)
        XCTAssertEqual(UIImage(contentsOfFile: shown.path)?.cgImage?.width, Recognizer.cutoutWidth, "the gallery shows the piece without its background")
    }

    // MARK: Photos of clothes

    func testARunGoesFromPieceToPieceAndSavesTheCutout() async throws {
        await gear.load()
        for name in ["Coat", "Boots", "Scarf"] { try await gear.add(NewItem(name: name, status: "owned", category: "clothing"), day: "2026-01-02") }
        let run = ClothesPhotos(gear.items.sorted { $0.name < $1.name }, cutOut: { [recognizer] in await recognizer.cutout(of: $0) }) { [vaultRoot, gear] piece, photo in
            if piece.name == "Coat" { throw ScanError("Invented problem.") }
            let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).jpg")
            try photo.write(to: file)
            _ = try await VaultFiles(root: vaultRoot).addPhoto(file, to: piece, gear: gear!)
        }
        XCTAssertEqual(run.piece?.name, "Boots")
        await run.look(at: try photo(101))
        run.retake()
        await run.look(at: try photo(102))
        run.keep()
        XCTAssertEqual(run.piece?.name, "Coat", "the next piece does not wait for the save")
        await run.look(at: try photo(101))
        run.keep()
        run.skip()
        await run.settle()
        XCTAssertEqual(run.queue.map(\.name), ["Coat"], "a piece that was not saved comes again")
        XCTAssertTrue(run.problem?.contains("Coat was not saved") == true)
        XCTAssertEqual(run.saved, 1)
        let shown = try XCTUnwrap(gear.item(named: "Boots")?.photoURL)
        XCTAssertEqual(UIImage(contentsOfFile: shown.path)?.cgImage?.width, Recognizer.cutoutWidth)
        XCTAssertNil(gear.item(named: "Scarf")?.photoURL)
        await run.look(at: Data("x".utf8))
        XCTAssertNil(run.shot)
    }

    func testAPieceStandsOnTheBackdropWithAMargin() throws {
        let piece = CIImage(color: .red).cropped(to: CGRect(x: 40, y: 10, width: 100, height: 200))
        let image = try XCTUnwrap(GearItemAnalyzer.onBackdrop(piece))
        XCTAssertEqual(image.size, CGSize(width: 132, height: 232))
    }

    func testUnreadableRowsAreNotReplacedAndANewPhotoWaits() async throws {
        let old = try await tray(101)
        let index = draftRoot.appending(path: "drafts.json")
        // A folder in the place of the file cannot be read, like a file of a locked iPhone.
        let moved = root.appending(path: "moved.json")
        try FileManager.default.moveItem(at: index, to: moved)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: true)
        let locked = await reopened()
        XCTAssertEqual(locked.notice?.isProblem, true)
        await locked.add(try photo(102))
        await locked.writeNow()

        try FileManager.default.removeItem(at: index)
        try FileManager.default.moveItem(at: moved, to: index)
        let next = await reopened()
        XCTAssertEqual(next.drafts.first, old.drafts.first)
        XCTAssertEqual(next.drafts.map(\.name), ["Lamp", "Jacket"])
    }

    func testAnUnreadablePhotoFolderKeepsTheRows() async throws {
        let old = try await tray(101)
        let photos = draftRoot.appending(path: "Photos"), moved = root.appending(path: "moved")
        try FileManager.default.moveItem(at: photos, to: moved)
        // A file in the place of the folder cannot be listed.
        try Data().write(to: photos)
        let locked = await reopened()
        XCTAssertEqual(locked.notice?.isProblem, true)
        await locked.writeNow()

        try FileManager.default.removeItem(at: photos)
        try FileManager.default.moveItem(at: moved, to: photos)
        let next = await reopened()
        XCTAssertEqual(next.drafts, old.drafts)
    }

    func testTheTrayComesBackAfterARestart() async throws {
        let tray = try await tray(101, 999)
        tray.update(tray.drafts[1].id) { $0.edit(.name, "Plum") }
        await tray.writeNow()
        let next = await reopened()
        XCTAssertEqual(next.drafts, tray.drafts)
        XCTAssertTrue(next.drafts[0].usesCutout)
    }

    func testAPhotoWithoutARowComesBackAndADeletedOneDoesNot() async throws {
        let first = try await tray(101, 102)
        first.delete([first.drafts[0].id])
        await first.writeNow()
        // As if the app stopped between the photo and its row.
        _ = try await CaptureDraftStore(root: draftRoot).add(photo(103))
        let next = await reopened()
        XCTAssertEqual(next.drafts.map(\.name), ["Jacket", "Mug"])

        // Damaged rows cost the edits, never the photos.
        try Data("{".utf8).write(to: draftRoot.appending(path: "drafts.json"))
        let repaired = await reopened()
        XCTAssertEqual(Set(repaired.drafts.map(\.name)), ["Jacket", "Mug"])
    }

    func testASaveThatWasCutOffAsksForALook() async throws {
        let tray = try await tray(101)
        var draft = tray.drafts[0]
        draft.isSaving = true
        try await tray.store.save([draft], removing: [])
        let restored = await reopened()
        let next = try XCTUnwrap(restored.drafts.first)
        XCTAssertFalse(next.isSaving)
        XCTAssertNotNil(next.problem)
        XCTAssertFalse(restored.isReady(next))
    }

    func testAFailureInTheMiddleKeepsThatRowAndSavesTheOthers() async throws {
        let tray = try await tray(101, 102, 103, 105)
        let broken = tray.drafts[1]
        try Data("no image".utf8).write(to: tray.store.url(broken.photos[0].file))
        tray.update(broken.id) { $0.usesCutout = false }
        await tray.save(tray.savableIDs, to: vaultRoot, gear: gear, day: "2026-01-02")

        XCTAssertEqual(names(), ["Lamp", "Mug"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: vaultRoot.appending(path: "Resources/Inbox/Documents/Sample Warranty.pdf").path))
        XCTAssertEqual(tray.drafts.map(\.id), [broken.id])
        XCTAssertEqual(tray.drafts[0].problem, "Photo 1 could not be read.")
        XCTAssertFalse(tray.drafts[0].isSaving)
        XCTAssertNil(tray.saving)
        XCTAssertEqual(tray.notice, .init(text: "Saved: 2 new items and 1 document in the inbox. 1 not saved: Photo 1 could not be read.", isProblem: true))
        // Saved photos leave the app. The failed one stays, also after a restart.
        XCTAssertEqual(storedPhotos(), tray.drafts[0].allFiles.sorted())
        let next = await reopened()
        XCTAssertEqual(next.drafts, tray.drafts)
    }

    func testWithoutAVaultThePhotosStay() async throws {
        let tray = try await tray(101)
        await tray.save(tray.savableIDs, to: nil, gear: gear)
        XCTAssertEqual(tray.drafts.count, 1)
        XCTAssertEqual(tray.notice?.isProblem, true)
    }

    func testAPhotoTakenDuringASaveIsKept() async throws {
        let tray = try await tray(101, 102)
        let vault = vaultRoot
        let save = Task { await tray.save(tray.savableIDs, to: vault, gear: gear, day: "2026-01-02") }
        await tray.add(try photo(103))
        await save.value
        await tray.settle()
        XCTAssertEqual(tray.drafts.map(\.name), ["Mug"])
        let next = await reopened()
        XCTAssertEqual(next.drafts.map(\.name), ["Mug"])
    }
}
