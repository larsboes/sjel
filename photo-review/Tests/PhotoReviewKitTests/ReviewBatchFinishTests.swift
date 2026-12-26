import Foundation
@testable import PhotoReviewKit
import XCTest

final class ReviewBatchFinishTests: XCTestCase {
    @MainActor func testFinishCountsLocalMarksSeparatelyFromQueueAndAlbumCandidates() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sessionURL = folder.appending(path: "session.json")
        let queueURL = folder.appending(path: "review-later.json")
        let progress = ReviewProgress(sessionURL: sessionURL)
        let queue = ReviewLaterQueue(url: queueURL)
        queue.reload()

        let assets = ["lead", "temporary", "not-loaded", "discard-candidate", "skip"]
        let page = ReviewPage(ids: assets, next: nil)
        XCTAssertTrue(progress.start(page, focus: "lead", undoManager: nil))
        let marks: [ReviewMark] = [.keep, .keep, .hold, .discard, .skip]
        for (id, mark) in zip(assets, marks) { progress.setMark(mark, id: id, focus: id, undoManager: nil) }
        let loaded = assets.filter { $0 != "not-loaded" }.map { id in
            Shot(id: id, date: nil, kind: .photo, favorite: false, burst: nil, width: 100, height: 100, preview: nil)
        }
        XCTAssertTrue(queue.enqueue(try XCTUnwrap(loaded.first { $0.id == "temporary" })))
        let marksBefore = try Data(contentsOf: sessionURL)
        let queueBefore = try Data(contentsOf: queueURL)

        let queuedIDs = Set(queue.items.keys)
        let album = PhotoReviewSelection.forBatch(loaded, marks: try XCTUnwrap(progress.session).marks, focused: nil, excluding: queuedIDs)
        let summary = ReviewBatchSummary(session: progress.session, queuedIDs: queuedIDs, albumSelection: album)
        XCTAssertEqual(summary.keepCount, 2)
        XCTAssertEqual(summary.undecidedCount, 1)
        XCTAssertTrue(summary.message.contains("1 Undecided"))
        XCTAssertEqual(ReviewMark.hold.rawValue, "hold", "Changing the displayed label must not invalidate stored sessions.")
        XCTAssertEqual(summary.discardCount, 1)
        XCTAssertEqual(summary.skipCount, 1)
        XCTAssertEqual(summary.queuedCount, 1)
        XCTAssertEqual(summary.albumCandidateCount, 2)
        XCTAssertEqual(album.keep.map(\.id), ["lead"])
        XCTAssertEqual(album.discard.map(\.id), ["discard-candidate"])
        XCTAssertEqual(try Data(contentsOf: sessionURL), marksBefore, "Opening or cancelling the summary is read-only.")
        XCTAssertEqual(try Data(contentsOf: queueURL), queueBefore)

        let next = ReviewPage(ids: ["older"], next: nil)
        XCTAssertTrue(progress.start(next, focus: "older", undoManager: nil))
        let reopened = try XCTUnwrap(try ReviewStore(url: sessionURL).load())
        XCTAssertEqual(reopened.page, next)
        XCTAssertTrue(reopened.marks.isEmpty)
        XCTAssertEqual(try Data(contentsOf: queueURL), queueBefore)
    }

    @MainActor func testFailedSaveDoesNotReplaceCurrentBatchOrClearUndo() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let directory = root.appending(path: "review")
        let sessionURL = directory.appending(path: "session.json")
        let progress = ReviewProgress(sessionURL: sessionURL)
        let undo = UndoManager()
        undo.groupsByEvent = false

        let page = ReviewPage(ids: ["current"], next: nil)
        XCTAssertTrue(progress.start(page, focus: "current", undoManager: undo))
        undo.beginUndoGrouping()
        progress.setMark(.keep, id: "current", focus: "current", undoManager: undo)
        undo.endUndoGrouping()
        XCTAssertTrue(undo.canUndo)
        let before = try Data(contentsOf: sessionURL)

        let backup = root.appending(path: "backup")
        try fm.moveItem(at: directory, to: backup)
        try Data().write(to: directory) // A regular file cannot contain the replacement session.
        XCTAssertFalse(progress.start(.init(ids: ["older"], next: nil), focus: "older", undoManager: undo))
        XCTAssertEqual(progress.session?.page, page)
        XCTAssertEqual(progress.session?.marks, ["current": .keep])
        XCTAssertNotNil(progress.storageMessage)
        XCTAssertTrue(undo.canUndo)
        XCTAssertEqual(try Data(contentsOf: backup.appending(path: "session.json")), before)
    }
}
