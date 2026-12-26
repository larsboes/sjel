import CoreGraphics
import Foundation
import Synchronization
import XCTest
@testable import PhotoReviewKit

@MainActor final class ReviewEngineTests: XCTestCase {
    func testWholeGroupsPageByFirstRankAndOversizeSessionsReopen() throws {
        let ids = ["solo", "anchor", "middle", "weak", "strong", "last"]
        let keys = ids.enumerated().map { ReviewAssetKey(id: $1, date: Date(timeIntervalSince1970: Double(10 - $0))) }
        let groups = [["solo"], ["anchor", "weak", "strong"], ["middle"], ["last"]]
        for order in ReviewOrder.allCases {
            let ranked = order == .newest ? keys : scoreOrderedKeys(keys, scores: [
                "solo": -1, "weak": -0.9, "middle": -0.2, "last": 0.1, "anchor": 0.5, "strong": 1
            ])
            func page(_ cursor: ReviewCursor?) -> ReviewPage {
                reviewPage(count: ranked.count, limit: 2, after: cursor, order: order, groups: groups) { ranked[$0] }
            }
            let a = page(nil)
            let b = page(try XCTUnwrap(a.next))
            let c = page(try XCTUnwrap(b.next))
            XCTAssertEqual([a.ids, b.ids, c.ids], [["solo"], ["anchor", "weak", "strong"], ["middle", "last"]])
            XCTAssertEqual(b.scopeProgress?.totalBatches, 3)
            XCTAssertEqual(c.scopeProgress?.batchNumber, 3)
            XCTAssertEqual(c.offset, 4)
            XCTAssertNil(c.next)
        }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReviewStore(url: root.appending(path: "session.json"))
        let burst = (0...ReviewBatchSize.full.rawValue).map(String.init)
        let page = reviewPage(count: burst.count, limit: 50, groups: [burst]) { .init(id: burst[$0], date: nil) }
        XCTAssertEqual(page.ids, burst)
        try store.save(ReviewSession(page: page))
        XCTAssertEqual(try store.load()?.page, page)
        try Data(#"{"page":{"ids":["old"],"next":{"time":10,"seenAtBoundary":["old"]}},"marks":{"old":"keep"}}"#.utf8)
            .write(to: store.url)
        let legacy = try XCTUnwrap(store.load())
        XCTAssertEqual(legacy.marks["old"], .keep)
        XCTAssertEqual(legacy.page.next?.seenAtBoundary, ["old"])
    }

    func testSimilarButDifferentShotsThreeSecondsApart() async throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        var items: [AnalyzedShot] = []
        for x in [90, 122] {
            context.setFillColor(red: 0.1, green: 0.35, blue: 0.7, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            context.setFillColor(red: 0.9, green: 0.6, blue: 0.3, alpha: 1)
            context.fill(CGRect(x: x, y: 10, width: 85, height: 235))
            let image = try XCTUnwrap(context.makeImage())
            let date = Date(timeIntervalSince1970: Double(300 - items.count * 3))
            let shot = Shot(id: String(x), date: date, kind: .photo, favorite: false, burst: nil,
                            width: 256, height: 256, preview: nil)
            let features = await inspectPhoto(image)
            items.append(AnalyzedShot(shot: shot, fingerprint: features.fingerprint))
        }
        let first = try XCTUnwrap(items.first?.fingerprint)
        let second = try XCTUnwrap(items.last?.fingerprint)
        XCTAssertNotEqual(first.previewHash, second.previewHash)
        XCTAssertNil(first.evidence(comparedTo: second))
        XCTAssertEqual(groupShots(items).map { $0.shots.map(\.id) }, [["90", "122"]])
    }

    private func input(_ id: Int, at seconds: Double, burst: String? = nil, score: Float? = nil) -> ReviewInput {
        let date = Date(timeIntervalSince1970: seconds)
        return ReviewInput(shot: Shot(id: String(id), date: date, kind: .photo, favorite: false, burst: burst,
                                     width: 256, height: 256, preview: nil,
                                     signal: score.map { ImageSignal(score: $0, isUtility: false) }), modified: date)
    }

    private func syntheticImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.3, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 150, height: 75))
        return try XCTUnwrap(context.makeImage())
    }

    func testNewestAnalysisBoundAndBoundaryGroup() async throws {
        let inputs = (0..<5000).map { index in
            let time = index == 50 ? -49 * 180 - 3 : -index * 180
            return input(index, at: Double(time))
        }
        let fingerprint = await inspectPhoto(try syntheticImage()).fingerprint
        let calls = Mutex(0)
        let analyze: @Sendable ([ReviewInput]) async -> [AnalyzedShot] = { batch in
            calls.withLock { $0 += batch.count }
            return batch.map { AnalyzedShot(shot: $0.shot, fingerprint: fingerprint) }
        }
        let plan = ReviewPlan(inputs: inputs, limit: 50)
        let result = await plan.load(analyze: analyze)
        let first = try XCTUnwrap(result?.page)
        let count = calls.withLock { $0 }
        print("PROOF newest: \(count) inputs analyzed of \(inputs.count) for a page of \(plan.limit)")
        XCTAssertLessThanOrEqual(count, 51)
        XCTAssertEqual(first.ids, (0..<49).map(String.init))
        XCTAssertEqual(first.scopeProgress?.estimatedBatches, true)
        let second = await ReviewPlan(inputs: inputs, limit: 50, after: first.next).load(analyze: analyze)
        XCTAssertEqual(second?.page.ids.prefix(2), ["49", "50"])
        XCTAssertEqual(second?.groups.first?.shots.map(\.id), ["49", "50"])

        var delivered = first.ids + (try XCTUnwrap(second?.page.ids))
        var cursor = second?.page.next
        while let after = cursor {
            let next = await ReviewPlan(inputs: inputs, limit: 50, after: after).load(analyze: analyze)
            let page = try XCTUnwrap(next?.page)
            XCTAssertFalse(page.ids.isEmpty)
            delivered += page.ids
            XCTAssertLessThanOrEqual(delivered.count, inputs.count)
            if delivered.count > inputs.count { break }
            cursor = page.next
        }
        XCTAssertEqual(delivered, inputs.map(\.shot.id))
    }

    func testFirstPageVisionCountForFiveThousandInputs() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = ReviewFeatureCache(directory: root)
        let image = try syntheticImage()
        let inputs = (0..<5000).map { input($0, at: -Double($0 * 121)) }
        let plan = ReviewPlan(inputs: inputs, limit: ReviewBatchSize.focused.rawValue)
        let calls = Mutex(0)
        let result = await VisionRequests.$onPerform.withValue({ calls.withLock { $0 += 1 } }) {
            await plan.load { batch in
                await analyzeReview(batch, cache: cache, preview: { _ in image }, report: { _, _ in })
            }
        }
        let count = calls.withLock { $0 }
        print("PROOF first page: \(count) Vision requests for \(plan.limit) of \(inputs.count) items")
        XCTAssertEqual(result?.page.ids.count, plan.limit)
        XCTAssertEqual(result?.groups.count, plan.limit)
        XCTAssertGreaterThan(count, 0)
        XCTAssertLessThanOrEqual(count, plan.limit * 5)

        let page = try XCTUnwrap(result?.page)
        let saved = ReviewPlan(inputs: Array(inputs.prefix(plan.limit)), limit: plan.limit, saved: page)
        calls.withLock { $0 = 0 }
        let reopened = await VisionRequests.$onPerform.withValue({ calls.withLock { $0 += 1 } }) {
            await saved.load { batch in
                await analyzeReview(batch, cache: cache, preview: { _ in image }, report: { _, _ in })
            }
        }
        XCTAssertEqual(reopened?.page, page)
        XCTAssertEqual(reopened?.groups.flatMap(\.shots).map(\.id), page.ids)
        XCTAssertEqual(calls.withLock { $0 }, 0)
    }

    func testLookaheadEndsAtAnchorNotLastMatchAndAtAlbumDay() async throws {
        let fingerprint = await inspectPhoto(try syntheticImage()).fingerprint
        let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2020, month: 5, day: 2, hour: 12)))
        let inputs = [0, 100, 200, 300, 3600, 86400].enumerated().map {
            input($0.offset, at: date.timeIntervalSince1970 - Double($0.element))
        }
        let calls = Mutex(0)
        let analyze: @Sendable ([ReviewInput]) async -> [AnalyzedShot] = { batch in
            calls.withLock { $0 += batch.count }
            return batch.map { AnalyzedShot(shot: $0.shot, fingerprint: fingerprint) }
        }
        let library = await ReviewPlan(inputs: inputs, limit: 2).load(analyze: analyze)
        XCTAssertEqual(library?.page.ids, ["0", "1"])
        XCTAssertEqual(calls.withLock { $0 }, 2)
        calls.withLock { $0 = 0 }
        let album = await ReviewPlan(inputs: inputs, limit: 2, albumIDs: ["trip"]).load(analyze: analyze)
        XCTAssertEqual(album?.page.ids, ["0", "1", "2", "3", "4"])
        XCTAssertEqual(album?.groups.first?.evidence, .sameDaySimilarity)
        XCTAssertEqual(calls.withLock { $0 }, 5)
        calls.withLock { $0 = 0 }
        let scored = await ReviewPlan(inputs: inputs, limit: 2, albumIDs: ["trip"], order: .lowestScore).load(analyze: analyze)
        XCTAssertEqual(scored?.page.ids, album?.page.ids)
        XCTAssertEqual(calls.withLock { $0 }, inputs.count)
        XCTAssertEqual(scored?.page.scopeProgress?.estimatedBatches, false)
    }

    func testPagingSurvivesDeletionsTiesAndDistantBurstMembers() async throws {
        let inputs = [
            input(0, at: 900, burst: "A", score: -1),
            input(1, at: 900, score: -1),
            input(2, at: 800, score: -0.5),
            input(3, at: 700, score: 0),
            input(4, at: 600, burst: "A", score: 0.5),
            input(5, at: 500, score: 1)
        ]
        let analyze: @Sendable ([ReviewInput]) async -> [AnalyzedShot] = { batch in
            batch.map { AnalyzedShot(shot: $0.shot, fingerprint: nil) }
        }
        for order in ReviewOrder.allCases {
            var remaining = inputs
            var delivered: [String] = []
            var cursor: ReviewCursor?
            repeat {
                let plan = ReviewPlan(inputs: remaining, limit: 2, after: cursor, albumIDs: ["album"], order: order)
                let load = await plan.load(analyze: analyze)
                let page = try XCTUnwrap(load?.page)
                XCTAssertEqual(load?.groups.flatMap(\.shots).map(\.id), page.ids)
                if cursor == nil {
                    XCTAssertEqual(page.ids, ["0", "4"])
                    XCTAssertEqual(load?.groups.first?.evidence, .burst)
                }
                delivered += page.ids
                if delivered.count > inputs.count { break }
                let deleted = try XCTUnwrap(page.ids.first)
                remaining.removeAll { $0.shot.id == deleted }
                cursor = page.next
            } while cursor != nil
            XCTAssertEqual(delivered, ["0", "4", "1", "2", "3", "5"])
        }
    }

    func testReopeningBatchSkipsVisionAndOnlyEditsInvalidate() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = try syntheticImage()
        let date = Date(timeIntervalSinceReferenceDate: 123.125)
        func load(edit: Bool = false, version: Int = ReviewFeatureCache.version) async -> ([AnalyzedShot], Int) {
            let inputs = ["a", "b"].map { id in
                ReviewInput(shot: Shot(id: id, date: date, kind: .photo, favorite: false, burst: nil,
                                       width: 256, height: 256, preview: nil),
                            modified: edit && id == "b" ? date.addingTimeInterval(0.01) : date)
            }
            let calls = Mutex(0)
            let result = await VisionRequests.$onPerform.withValue({ calls.withLock { $0 += 1 } }) {
                await analyzeReview(inputs, cache: ReviewFeatureCache(directory: root, version: version),
                                    preview: { _ in image }, report: { _, _ in })
            }
            return (result, calls.withLock { $0 })
        }
        let (cold, initial) = await load()
        let (warm, reopened) = await load()
        let (_, edited) = await load(edit: true)
        let (_, upgraded) = await load(edit: true, version: ReviewFeatureCache.version + 1)
        print("PROOF Vision requests: cold \(initial), reopened \(reopened), edited \(edited), upgraded \(upgraded)")
        XCTAssertEqual([initial, reopened, edited, upgraded], [10, 0, 5, 10])
        XCTAssertEqual(warm.count, 2)
        for (original, restored) in zip(cold, warm) {
            XCTAssertNotNil(restored.shot.signal)
            XCTAssertEqual(original.shot.signal?.score, restored.shot.signal?.score)
            XCTAssertEqual(original.shot.signal?.hasText, restored.shot.signal?.hasText)
            XCTAssertEqual(original.shot.signal?.expressionFaceCount, restored.shot.signal?.expressionFaceCount)
            XCTAssertEqual(original.shot.lensSmudgeScore, restored.shot.lensSmudgeScore)
            XCTAssertLessThan(try XCTUnwrap(featureDistance(original.print, restored.print)), 0.01)
        }
    }
}
