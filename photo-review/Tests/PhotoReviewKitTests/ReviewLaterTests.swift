import Foundation
@testable import PhotoReviewKit
import XCTest

final class ReviewLaterTests: XCTestCase {
    private func fixture(_ id: String) -> Shot {
        Shot(id: id, date: .distantPast, kind: .screenshot, favorite: false, burst: nil,
             width: 100, height: 100, preview: nil)
    }

    private func tempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    @MainActor func testTemporaryKeepSurvivesRestartAndBatchReplacement() throws {
        let dir = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sessionURL = dir.appending(path: "session.json")
        let queueURL = dir.appending(path: "review-later.json")
        let review = ReviewProgress(sessionURL: sessionURL)
        review.restore()
        let first = ReviewPage(ids: ["reference", "uncertain"], next: nil)
        review.start(first, focus: "reference", undoManager: nil)
        review.setMark(.hold, id: "uncertain", focus: "reference", undoManager: nil)
        let savedMarks = try Data(contentsOf: sessionURL)

        let queue = ReviewLaterQueue(url: queueURL)
        queue.reload()
        XCTAssertTrue(queue.enqueue(fixture("reference")))
        XCTAssertFalse(queue.enqueue(fixture("reference")))
        XCTAssertFalse(queue.contains("uncertain"))
        XCTAssertEqual(try Data(contentsOf: sessionURL), savedMarks)
        let date = ReviewDay(.now)
        queue.schedule(date, id: "reference")
        let savedQueue = try Data(contentsOf: queueURL)

        let following = ReviewPage(ids: ["older"], next: nil)
        review.start(following, focus: "older", undoManager: nil)
        XCTAssertEqual(try Data(contentsOf: queueURL), savedQueue)

        let reopened = ReviewLaterQueue(url: queueURL)
        reopened.reload()
        XCTAssertTrue(reopened.enqueue(fixture("undated")))
        XCTAssertEqual(reopened.dueCount(on: date), 1)
        XCTAssertEqual(reopened.orderedItems(for: .due, today: date).map(\.id), ["reference"])
        XCTAssertEqual(reopened.orderedItems(for: .unscheduled, today: date).map(\.id), ["undated"])
        XCTAssertEqual(reopened.items["reference"]?.kind, "Screenshot")
        XCTAssertEqual(try ReviewStore(url: sessionURL).load()?.page, following)
    }

    @MainActor func testRemovingOrChangingDateIsUndoableAndNeverTouchesPhotos() throws {
        let dir = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "review-later.json")
        let queue = ReviewLaterQueue(url: url)
        queue.reload()
        queue.undo.groupsByEvent = false
        func change(_ action: () -> Void) {
            queue.undo.beginUndoGrouping()
            action()
            queue.undo.endUndoGrouping()
        }
        change { XCTAssertTrue(queue.enqueue(fixture("clip"))) }
        let date = ReviewDay(.now)
        change { queue.schedule(date, id: "clip") }
        XCTAssertEqual(try ReviewLaterStore(url: url).load()["clip"]?.reviewOn, date)
        change { queue.schedule(nil, id: "clip") }
        XCTAssertNil(try ReviewLaterStore(url: url).load()["clip"]?.reviewOn)
        queue.undo.undo()
        change { queue.remove("clip") }
        XCTAssertFalse(queue.contains("clip"))
        queue.undo.undo()
        XCTAssertEqual(try ReviewLaterStore(url: url).load()["clip"]?.reviewOn, date)
    }

    @MainActor func testDamagedOrStaleQueueFailsClosedWithoutOverwriting() throws {
        let dir = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "review-later.json")
        let queue = ReviewLaterQueue(url: url)
        let bad = Data(#"{"version":2,"items":[]}"#.utf8)
        try bad.write(to: url)
        queue.reload()
        XCTAssertFalse(queue.isReady)
        XCTAssertFalse(queue.enqueue(fixture("photo")))
        XCTAssertEqual(try Data(contentsOf: url), bad)

        try FileManager.default.removeItem(at: url)
        queue.reload()
        XCTAssertTrue(queue.enqueue(fixture("photo")))
        let other = ReviewLaterQueue(url: url)
        other.reload()
        let now = ReviewDay(.now)
        other.schedule(now, id: "photo")
        queue.remove("photo")
        XCTAssertFalse(queue.isReady)
        XCTAssertEqual(try ReviewLaterStore(url: url).load()["photo"]?.reviewOn, now)
        queue.reload()
        XCTAssertTrue(queue.isReady)
        XCTAssertEqual(queue.items["photo"]?.reviewOn, now)
    }

    func testQueuedAssetsCannotAppearInAnyAlbumProposal() {
        let shots = [fixture("keep"), fixture("hold"), fixture("discard"), fixture("ordinary")]
        let marks: [String: ReviewMark] = ["keep": .keep, "hold": .hold, "discard": .discard, "ordinary": .keep]
        let selection = PhotoReviewSelection.forBatch(shots, marks: marks, focused: shots[2], excluding: ["keep", "hold", "discard"])
        XCTAssertEqual(selection.keep.map(\.id), ["ordinary"])
        XCTAssertTrue(selection.hold.isEmpty)
        XCTAssertTrue(selection.discard.isEmpty)
        XCTAssertNil(selection.focused)
    }

    func testReviewDateFollowsCalendarDayNotAnInstant() throws {
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-29T00:15:00Z"))
        let berlin = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let losAngeles = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let reviewDate = ReviewDay(instant, timeZone: berlin)
        let earlierLocalDate = ReviewDay(instant, timeZone: losAngeles)
        let travelPicker = try XCTUnwrap(reviewDate.date(in: losAngeles))
        XCTAssertEqual(ReviewDay(travelPicker, timeZone: losAngeles), reviewDate)
        var item = ReviewLaterItem(id: "clip", kind: "Video", capturedAt: nil, addedAt: instant)
        XCTAssertEqual(item.timing(on: earlierLocalDate), .unscheduled)
        item.reviewOn = reviewDate
        XCTAssertEqual(item.timing(on: earlierLocalDate), .scheduled)
        XCTAssertEqual(item.timing(on: reviewDate), .due)
    }
}
