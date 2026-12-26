import CoreGraphics
import Foundation
@testable import PhotoReviewKit
import XCTest

final class PhotoReviewKitTests: XCTestCase {
    @MainActor func testGroupingAndVision() async throws {
        func shot(_ id: String, _ seconds: Double, _ kind: Shot.Kind = .photo, burst: String? = nil) -> Shot {
            Shot(id: id, date: Date(timeIntervalSince1970: seconds), kind: kind, favorite: false,
                 burst: burst, width: 640, height: 480, preview: nil)
        }
        let shots = [shot("a", 300), shot("b", 297), shot("screen", 296, .screenshot),
                     shot("c", 280, .live), shot("d", 250), shot("old", 100),
                     shot("v", 95, .video), shot("burst1", 90, burst: "x"), shot("burst2", 89, burst: "x")]
        let context = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.5, green: 0, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 10, y: 10, width: 80, height: 60))
        let image = context.makeImage()!
        let inspected = await inspectPhoto(image)
        let secondPrint = await inspectPhoto(image).print
        XCTAssert((featureDistance(inspected.print, secondPrint) ?? 1) < 0.01)
        XCTAssert(inspected.signal != nil)
        let items = shots.map { AnalyzedShot(shot: $0, fingerprint: inspected.fingerprint) }
        let result = groupShots(items) { i, j in
            if i == 7 || i == 8 { return nil }
            if i == 4 && j == 0 { return 0.6 } // Similar to b, not similar enough to a.
            return i == 1 ? 0.7 : 0.1
        }
        XCTAssert(result.map { $0.shots.map(\.id) } == [["a", "b", "c"], ["screen"], ["d"], ["old"], ["v"], ["burst1", "burst2"]])
        XCTAssert(groupShots([]) { _, _ in nil }.isEmpty)
        XCTAssert(groupShots([shot("a", 1), shot("b", 0)].map { AnalyzedShot(shot: $0, fingerprint: nil) }) { _, _ in nil }.count == 2)
        XCTAssert(reviewSections(result).map(\.isComparison) == [true, false, true])
        XCTAssert(reviewSections(result).flatMap(\.shots).map(\.id) == result.flatMap(\.shots).map(\.id))

        XCTAssertTrue(MediaFingerprint.acceptsDistance(0.32))
        for previous in [Float(0.321), 0.35, 0.42, 0.5, 0.7, 0.75] {
            XCTAssertFalse(MediaFingerprint.acceptsDistance(previous))
        }
    }

    func testTriage() {
        func item(_ id: String, _ score: Float? = nil, _ kind: Shot.Kind = .photo,
                  favorite: Bool = false, utility: Bool = false,
                  faceQuality: Float? = nil, hasText: Bool = false) -> Shot {
            Shot(id: id, date: nil, kind: kind, favorite: favorite, burst: nil, width: 100, height: 100,
                 preview: nil, signal: score.map {
                     ImageSignal(score: $0, isUtility: utility, faceQuality: faceQuality, hasText: hasText)
                 })
        }
        let groups = [
            ShotGroup(shots: [item("a", 0.2), item("b", 0.7)], isComparison: true),
            ShotGroup(shots: [item("tie1", 0.5), item("tie2", 0.45)], isComparison: true),
            ShotGroup(shots: [item("unscored1"), item("scored", 0.9)], isComparison: true),
            ShotGroup(shots: [item("good", 0.9), item("fav", -0.9, favorite: true)], isComparison: true),
            ShotGroup(shots: [item("ref1", 0.9, utility: true), item("ref2", 0.3)], isComparison: true),
            ShotGroup(shots: [item("face1", 0.4, faceQuality: 0.35), item("face2", 0.4, faceQuality: 0.78)], isComparison: true)
        ] + [item("soft", -0.5), item("lower", -0.7), item("screen", -0.8, .screenshot),
             item("reference", -0.9, utility: true), item("receipt", -0.2, hasText: true),
             item("video", -0.95, .video),
             item("protected", -0.9, favorite: true), item("missing")].map {
            ShotGroup(shots: [$0], isComparison: false)
        }
        let sections = triageSections(groups)
        XCTAssert(sections[0].shots.map(\.id) == ["b", "a"] && sections[0].keeper?.reason == .appearance)
        XCTAssert(sections[1].keeper == nil && sections[2].keeper == nil && sections[4].keeper == nil)
        XCTAssert(sections[3].shots.first?.id == "fav" && sections[3].keeper?.reason == .favorite)
        XCTAssert(sections[5].shots.first?.id == "face2" && sections[5].keeper?.reason == .faceQuality)
        XCTAssert(sections.dropFirst(6).map { $0.shots.map(\.id) } ==
                     [["lower", "soft"], ["screen", "reference", "receipt"], ["video"], ["protected"], ["missing"]])
        XCTAssert(Set(sections.flatMap(\.shots).map(\.id)).count == groups.flatMap(\.shots).count)
    }

    @MainActor func testConfirmedBurstIsNotPulledIntoAnEarlierVisualGroup() async throws {
        let now = Date()
        func shot(_ id: String, seconds: TimeInterval, burst: String? = nil) -> Shot {
            .init(id: id, date: now.addingTimeInterval(seconds), kind: .photo, favorite: false,
                  burst: burst, width: 300, height: 400, preview: nil)
        }
        let shots = [shot("unrelated", seconds: 0), shot("burst-one", seconds: -1, burst: "A"),
                     shot("burst-two", seconds: -2, burst: "A"), shot("visual-neighbor", seconds: -3)]
        let fingerprint = try await fixtureFingerprint()
        let items = shots.map { AnalyzedShot(shot: $0, fingerprint: fingerprint) }
        let groups = groupShots(items) { i, j in (i == 1 || i == 3) && j == 0 ? 0.1 : nil }
        XCTAssertEqual(groups.map { $0.shots.map(\.id) }, [["unrelated", "visual-neighbor"], ["burst-one", "burst-two"]])
    }

    func testTextHeavyVisualMatchIsNotRankedAsAKeeper() {
        func shot(_ id: String, score: Float, text: Bool) -> Shot {
            .init(id: id, date: nil, kind: .photo, favorite: false, burst: nil, width: 300, height: 400, preview: nil,
                  signal: ImageSignal(score: score, isUtility: false, hasText: text))
        }
        let group = ShotGroup(shots: [shot("cover", score: 0.9, text: true), shot("wide", score: 0.3, text: false)], isComparison: true)
        let groupSections = triageSections([group])
        XCTAssertNil(groupSections.first?.keeper)
        XCTAssertEqual(groupSections.first?.shots.map(\.id), ["cover", "wide"])
        XCTAssertEqual(referenceSection([group])?.shots.map(\.id), ["cover"])
    }

    func testGuidedComparisonStartsAtSelectedGroupAndPreservesDistinctPairs() throws {
        func shot(_ id: String) -> Shot {
            .init(id: id, date: nil, kind: .photo, favorite: false, burst: nil, width: 300, height: 400, preview: nil)
        }
        let sections = [
            ReviewSection(shots: [shot("a"), shot("b")], title: "Earlier group", isComparison: true),
            ReviewSection(shots: [shot("single")], title: "Not a group"),
            ReviewSection(shots: [shot("c"), shot("d"), shot("e")], title: "Selected group", isComparison: true),
            ReviewSection(shots: [shot("f"), shot("g")], title: "Next group", isComparison: true)
        ]
        let guide = try XCTUnwrap(ReviewComparison(sections: sections, startingAt: "d"))
        XCTAssertEqual(guide.steps.count, 3)
        XCTAssertEqual(guide.initialIndex, 1)
        XCTAssertEqual(guide.steps[1].pair(preferred: guide.selectedID).left, "d")
        XCTAssertEqual(guide.steps[1].pair(preferred: guide.selectedID).right, "c")
        XCTAssertEqual(guide.steps[2].pair().left, "f")
        XCTAssertEqual(guide.steps[2].pair().right, "g")
        XCTAssertEqual(guide.steps[1].discardCandidates(keeping: "d", excluding: ["e"]), ["c"])
        XCTAssertNil(ReviewComparison(sections: sections, startingAt: "single"))
    }

    func testComparisonStepAdvancesThroughUndecidedChallengersAndWraps() throws {
        func shot(_ id: String) -> Shot {
            .init(id: id, date: nil, kind: .photo, favorite: false, burst: nil, width: 300, height: 400, preview: nil)
        }
        let keeper = KeeperHint(id: "a", reason: .favorite)
        let section = ReviewSection(
            shots: [shot("a"), shot("b"), shot("c"), shot("d")],
            title: "Compare 4 shots",
            isComparison: true,
            keeper: keeper
        )
        let guide = try XCTUnwrap(ReviewComparison(sections: [section], startingAt: "a"))
        let step = guide.steps[0]
        XCTAssertEqual(step.keeper?.id, "a")
        XCTAssertEqual(step.remainingChallengerCount(leadID: "a", marks: [:], queued: []), 3)

        // Discarding b advances to c; skipping d if queued wraps to nothing when all others are decided.
        XCTAssertEqual(step.nextChallenger(after: "b", excluding: "a", marks: ["b": .discard], queued: []), "c")
        XCTAssertEqual(step.nextChallenger(after: "c", excluding: "a", marks: ["b": .discard, "c": .discard], queued: ["d"]), nil)
        XCTAssertEqual(step.remainingChallengerCount(leadID: "a", marks: ["b": .discard, "c": .discard], queued: ["d"]), 0)

        // Wrapping around finds earlier undecided challenger.
        XCTAssertEqual(step.nextChallenger(after: "d", excluding: "c", marks: ["d": .discard], queued: []), "a")

        // Manual adjacent browsing cycles all non-lead shots regardless of marks.
        XCTAssertEqual(step.adjacentChallenger(from: "b", direction: 1, excluding: "a"), "c")
        XCTAssertEqual(step.adjacentChallenger(from: "b", direction: -1, excluding: "a"), "d")
    }

    func testPaging() {
        func asset(_ id: String, _ seconds: Double?) -> ReviewAssetKey {
            .init(id: id, date: seconds.map { Date(timeIntervalSince1970: $0) })
        }
        let firstLibrary = [asset("a", 300), asset("b", 200), asset("c", 200), asset("d", 200),
                            asset("e", 200), asset("f", 100), asset("g", nil)]
        let first = reviewPage(count: firstLibrary.count, limit: 2) { firstLibrary[$0] }
        XCTAssert(first.ids == ["a", "b"])
        // The last asset from page one is deleted and a new item is imported at the top.
        let library = [asset("new", 400)] + firstLibrary.filter { $0.id != "b" }
        let second = reviewPage(count: library.count, limit: 2, after: first.next!) { library[$0] }
        XCTAssert(second.ids == ["c", "d"])
        let third = reviewPage(count: library.count, limit: 2, after: second.next!) { library[$0] }
        XCTAssert(third.ids == ["e", "f"])
        let fourth = reviewPage(count: library.count, limit: 2, after: third.next!) { library[$0] }
        XCTAssert(fourth.ids == ["g"] && fourth.next == nil)
        XCTAssert(reviewPage(count: 0, limit: 200) { _ in preconditionFailure("Empty library") }.ids.isEmpty)
        let large = reviewPage(count: 201, limit: ReviewBatchSize.full.rawValue) { asset("\($0)", Double(201 - $0)) }
        XCTAssert(large.ids.count == 200 && large.next != nil)
    }

    func testLowestScoreOrderPagesWeakestFirstAndUnscoredLast() throws {
        let keys = ["good", "bad", "video", "middle", "worst"].map { ReviewAssetKey(id: $0, date: .now) }
        let scores: [String: Float] = ["good": 0.6, "bad": -0.4, "middle": 0.1, "worst": -0.9]
        let ordered = scoreOrderedKeys(keys, scores: scores)
        XCTAssertEqual(ordered.map(\.id), ["worst", "bad", "middle", "good", "video"])

        let first = reviewPage(count: ordered.count, limit: 2, order: .lowestScore) { ordered[$0] }
        XCTAssertEqual(first.ids, ["worst", "bad"])
        XCTAssertEqual(first.order, .lowestScore)
        // A discarded item that leaves the album doesn't shift the next batch.
        let remaining = ordered.filter { $0.id != "bad" }
        let second = reviewPage(count: remaining.count, limit: 2, after: first.next!, order: .lowestScore) { remaining[$0] }
        XCTAssertEqual(second.ids, ["middle", "good"])

        let decoded = try JSONDecoder().decode(ReviewPage.self, from: JSONEncoder().encode(second))
        XCTAssertEqual(decoded.order, .lowestScore)
        XCTAssertEqual(Float(-1).displayScore, 0)
        XCTAssertEqual(Float(-0.3).displayScore, 35)
    }

    func testMergedAlbumScopeSurvivesPagingAndResume() throws {
        let date = Date(timeIntervalSince1970: 100)
        let left = [ReviewAssetKey(id: "b", date: date), .init(id: "a", date: date)]
        let right = [ReviewAssetKey(id: "c", date: nil), .init(id: "a", date: date)]
        let merged = mergedReviewKeys(left + right)
        XCTAssertEqual(merged.map(\.id), ["a", "b", "c"])
        let ids = ["album-1", "album-2"]
        let first = reviewPage(count: merged.count, limit: 1, albumIDs: ids) { merged[$0] }
        XCTAssertEqual(first.ids, ["a"])
        let restored = try JSONDecoder().decode(ReviewPage.self, from: JSONEncoder().encode(first))
        let next = reviewPage(count: merged.count, limit: 2, after: restored.next, albumIDs: restored.albumIDs) { merged[$0] }
        XCTAssertEqual(next.ids, ["b", "c"])
        XCTAssertEqual(next.albumIDs, ids)
        let legacy = try JSONDecoder().decode(ReviewPage.self, from: Data(#"{"ids":["a"]}"#.utf8))
        XCTAssertNil(legacy.albumIDs)
    }

    @MainActor func testSession() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "session.json")
        let review = ReviewProgress(sessionURL: url)
        review.restore()
        XCTAssert(review.session == nil && review.storageMessage == nil)
        let undo = UndoManager()
        undo.groupsByEvent = false
        let page = ReviewPage(ids: ["a", "b"], next: .init(time: .distantPast, seenAtBoundary: ["a", "b"]))
        review.start(page, focus: "a", undoManager: undo)
        undo.beginUndoGrouping()
        review.setMark(.discard, id: "a", focus: "b", undoManager: undo)
        undo.endUndoGrouping()
        let restored = ReviewProgress(sessionURL: url)
        restored.restore()
        XCTAssert(restored.session == review.session && restored.session?.focus == "b")
        XCTAssert(restored.session?.marks == ["a": .discard])
        undo.undo()
        XCTAssert(review.session?.marks.isEmpty == true && review.session?.focus == "a")
        undo.redo()
        let persisted = try ReviewStore(url: url).load()
        XCTAssert(persisted?.marks == ["a": .discard] && persisted?.focus == "b")
        review.start(.init(ids: ["older"], next: nil), focus: "older", undoManager: undo)
        XCTAssert(review.session?.marks.isEmpty == true && !undo.canUndo)
        let large = ReviewPage(ids: (0..<200).map { "synthetic-\($0)" }, next: nil)
        review.start(large, focus: large.ids.last, undoManager: undo)
        let restoredLarge = try ReviewStore(url: url).load()
        XCTAssert(restoredLarge?.page == large && restoredLarge?.focus == large.ids.last)
    }

    @MainActor func testFocusPersistsAfterTheKeysRest() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "session.json")
        let review = ReviewProgress(sessionURL: url)
        let page = ReviewPage(ids: ["a", "b", "c"], next: nil)
        XCTAssertTrue(review.start(page, focus: "a", undoManager: nil))
        review.focus("b")
        review.focus("c")
        XCTAssertEqual(review.session?.focus, "c")
        try await Task.sleep(for: .milliseconds(450))
        let persisted = try ReviewStore(url: url).load()
        XCTAssertEqual(persisted?.focus, "c")
    }

    @MainActor private func fixtureFingerprint() async throws -> MediaFingerprint {
        let context = try XCTUnwrap(CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        let result = await inspectPhoto(try XCTUnwrap(context.makeImage()))
        return try XCTUnwrap(result.fingerprint)
    }

    @MainActor func testReviewWindowsAndStrictScreenshots() async throws {
        let fingerprint = try await fixtureFingerprint()
        let start = Date(timeIntervalSince1970: 12 * 3600)
        func item(_ seconds: Double, _ kind: Shot.Kind) -> AnalyzedShot {
            let shot = Shot(id: String(seconds), date: start.addingTimeInterval(seconds), kind: kind, favorite: false,
                            burst: nil, width: 128, height: 128, preview: nil)
            return AnalyzedShot(shot: shot, fingerprint: fingerprint)
        }
        let library = SimilarityScope.library
        XCTAssertEqual(library.window(from: start, to: start.addingTimeInterval(4))?.threshold, 0.75)
        XCTAssertEqual(library.window(from: start, to: start.addingTimeInterval(4.01))?.threshold, 0.5)
        XCTAssertEqual(library.window(from: start, to: start.addingTimeInterval(120))?.threshold, 0.5)
        XCTAssertNil(library.window(from: start, to: start.addingTimeInterval(120.01)))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let album = SimilarityScope.album(calendar)
        XCTAssertEqual(album.window(from: start, to: start.addingTimeInterval(121))?.threshold, 0.42)
        let items = [item(0, .screenshot), item(1, .photo), item(2, .screenshot), item(121, .screenshot)]
        let groups = groupShots(items)
        XCTAssertEqual(groups.map { $0.shots.count }, [2, 1, 1])
        XCTAssertEqual(groups[0].evidence, .screenshotSimilarity)
        XCTAssertFalse(triageSections(groups)[0].allowsQuickResolve)
    }

    func testAlbumSimilarityGroupsSameDayWithoutChaining() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        func shot(_ id: String, day: Int, hour: Int, minute: Int) -> Shot {
            let date = calendar.date(from: DateComponents(year: 2010, month: 8, day: day, hour: hour, minute: minute))!
            return Shot(id: id, date: date, kind: .photo, favorite: false, burst: nil, width: 800, height: 600, preview: nil)
        }
        let shots = [
            shot("anchor", day: 14, hour: 10, minute: 0),
            shot("sameDayMatch", day: 14, hour: 10, minute: 35),
            shot("sameDayTooFar", day: 14, hour: 11, minute: 15),
            shot("nextDay", day: 15, hour: 10, minute: 5)
        ]
        let items = shots.map { AnalyzedShot(shot: $0, fingerprint: nil) }
        let distances: (Int, Int) -> Float? = { i, j in
            if i == 1 && j == 0 { return 0.35 } // Within tighter same-day threshold (0.42)
            if i == 2 && j == 0 { return 0.48 } // Above 0.42 same-day threshold (even if close to i == 1)
            if i == 2 && j == 1 { return 0.10 } // Would chain if not anchored to first shot
            if i == 3 && j == 0 { return 0.10 } // Different calendar day
            return nil
        }

        let albumGroups = groupShots(items, scope: .album(calendar), distance: distances)
        XCTAssertEqual(albumGroups.map { $0.shots.map(\.id) }, [["anchor", "sameDayMatch"], ["sameDayTooFar"], ["nextDay"]])
        XCTAssertEqual(albumGroups[0].evidence, .sameDaySimilarity)

        XCTAssertFalse(triageSections(albumGroups)[0].allowsQuickResolve)
        let libraryGroups = groupShots(items, scope: .library, distance: distances)
        XCTAssertEqual(libraryGroups.map { $0.shots.map(\.id) }, [["anchor"], ["sameDayMatch"], ["sameDayTooFar"], ["nextDay"]])
    }

    func testScopeProgressTracksFullAlbumAndDecodesLegacyPage() throws {
        let keys = (0..<125).map { ReviewAssetKey(id: "p\($0)", date: Date(timeIntervalSince1970: Double(1000 - $0))) }
        let first = reviewPage(count: keys.count, limit: 50, albumIDs: ["album-1"]) { keys[$0] }
        let p1 = try XCTUnwrap(first.scopeProgress)
        XCTAssertEqual(p1.batchNumber, 1)
        XCTAssertEqual(p1.totalBatches, 3)
        XCTAssertEqual(p1.completedBeforeBatch, 0)
        XCTAssertEqual(p1.totalCount, 125)
        XCTAssertEqual(p1.reviewed(inBatch: 12), 12)

        let second = reviewPage(count: keys.count, limit: 50, after: first.next, albumIDs: ["album-1"]) { keys[$0] }
        let p2 = try XCTUnwrap(second.scopeProgress)
        XCTAssertEqual(p2.batchNumber, 2)
        XCTAssertEqual(p2.totalBatches, 3)
        XCTAssertEqual(p2.completedBeforeBatch, 50)
        XCTAssertEqual(p2.reviewed(inBatch: 17), 67)

        let third = reviewPage(count: keys.count, limit: 50, after: second.next, albumIDs: ["album-1"]) { keys[$0] }
        let p3 = try XCTUnwrap(third.scopeProgress)
        XCTAssertEqual(p3.batchNumber, 3)
        XCTAssertEqual(p3.totalBatches, 3)
        XCTAssertEqual(p3.completedBeforeBatch, 100)
        XCTAssertEqual(p3.reviewed(inBatch: 25), 125)

        let legacy = try JSONDecoder().decode(ReviewPage.self, from: Data(#"{"ids":["a","b"]}"#.utf8))
        XCTAssertNil(legacy.scopeProgress)
    }

    func testLegacyPhotoReviewStorageMigrationPreservesFilesAndAvoidsOverwrite() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }

        let legacy = root.appending(path: "Smiverk/PhotoReview", directoryHint: .isDirectory)
        let destination = root.appending(path: "Sjel/PhotoReview", directoryHint: .isDirectory)

        // Fresh install: nothing to migrate.
        XCTAssertFalse(PhotoReviewStorage.migrateLegacyStateIfNeeded(from: legacy, to: destination))

        // Populate legacy state with session.json and review-later.json.
        try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("legacy-session".utf8).write(to: legacy.appending(path: "session.json"))
        try Data("legacy-queue".utf8).write(to: legacy.appending(path: "review-later.json"))

        let resolved = PhotoReviewStorage.stateDirectory(applicationSupport: root)
        XCTAssertEqual(resolved, destination)
        XCTAssertFalse(fm.fileExists(atPath: legacy.path))
        XCTAssertEqual(try String(contentsOf: destination.appending(path: "session.json"), encoding: .utf8), "legacy-session")
        XCTAssertEqual(try String(contentsOf: destination.appending(path: "review-later.json"), encoding: .utf8), "legacy-queue")

        // If legacy reappears while destination already has files, do not overwrite destination.
        try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("newer-legacy".utf8).write(to: legacy.appending(path: "session.json"))
        XCTAssertFalse(PhotoReviewStorage.migrateLegacyStateIfNeeded(from: legacy, to: destination))
        XCTAssertEqual(try String(contentsOf: destination.appending(path: "session.json"), encoding: .utf8), "legacy-session")
    }

    func testPortraitKeeperPrefersOpenEyesAndNiceSmiles() {
        func portrait(_ id: String, quality: Float, expressionFaces: Int = 1, closedEyes: Int = 0, smiles: Int = 0) -> Shot {
            Shot(id: id, date: nil, kind: .photo, favorite: false, burst: nil, width: 1200, height: 900, preview: nil,
                 signal: ImageSignal(score: 0.5, isUtility: false, faceQuality: quality, hasText: false,
                                     expressionFaceCount: expressionFaces, closedEyesCount: closedEyes, smileCount: smiles))
        }

        // Open eyes beats blinking even when blinking shot has higher face sharpness.
        let blinkGroup = ShotGroup(shots: [
            portrait("blink", quality: 0.85, closedEyes: 1, smiles: 1),
            portrait("open", quality: 0.55, closedEyes: 0, smiles: 0)
        ], isComparison: true, evidence: .burst)
        let blinkResult = triageSections([blinkGroup])
        XCTAssertEqual(blinkResult[0].keeper?.id, "open")
        XCTAssertEqual(blinkResult[0].keeper?.reason, .openEyes)

        // Open eyes + smile beats neutral when sharpness is comparable.
        let smileGroup = ShotGroup(shots: [
            portrait("neutral", quality: 0.70, closedEyes: 0, smiles: 0),
            portrait("smiling", quality: 0.64, closedEyes: 0, smiles: 1)
        ], isComparison: true, evidence: .visualSimilarity)
        let smileResult = triageSections([smileGroup])
        XCTAssertEqual(smileResult[0].keeper?.id, "smiling")
        XCTAssertEqual(smileResult[0].keeper?.reason, .openEyesAndSmile)

        // Much blurrier smile does not beat a significantly sharper neutral portrait.
        let blurrySmileGroup = ShotGroup(shots: [
            portrait("sharpNeutral", quality: 0.80, closedEyes: 0, smiles: 0),
            portrait("blurrySmile", quality: 0.45, closedEyes: 0, smiles: 1)
        ], isComparison: true, evidence: .visualSimilarity)
        let blurryResult = triageSections([blurrySmileGroup])
        XCTAssertEqual(blurryResult[0].keeper?.id, "sharpNeutral")
        XCTAssertEqual(blurryResult[0].keeper?.reason, .faceQuality)
    }

    func testNoCIDetectorFaceIsTreatedAsUnknownNotOpenEyes() {
        let visionOnlyFace = Shot(
            id: "unknown", date: nil, kind: .photo, favorite: false, burst: nil, width: 1200, height: 900, preview: nil,
            signal: ImageSignal(score: 0.5, isUtility: false, faceQuality: 0.72, hasText: false,
                                expressionFaceCount: 0, closedEyesCount: 0, smileCount: 0)
        )
        let blinkingFace = Shot(
            id: "blink", date: nil, kind: .photo, favorite: false, burst: nil, width: 1200, height: 900, preview: nil,
            signal: ImageSignal(score: 0.5, isUtility: false, faceQuality: 0.70, hasText: false,
                                expressionFaceCount: 1, closedEyesCount: 1, smileCount: 0)
        )
        XCTAssertEqual(visionOnlyFace.signal?.hasOpenEyes, false)
        let sections = triageSections([ShotGroup(shots: [visionOnlyFace, blinkingFace], isComparison: true, evidence: .burst)])
        XCTAssertNotEqual(sections[0].keeper?.reason, .openEyes)
        XCTAssertNotEqual(sections[0].keeper?.reason, .openEyesAndSmile)
    }

    func testQuickResolveAllowedOnlyForBurstAndVisualSimilarity() {
        func shot(_ id: String, _ score: Float) -> Shot {
            Shot(id: id, date: nil, kind: .photo, favorite: false, burst: nil, width: 800, height: 600, preview: nil,
                 signal: ImageSignal(score: score, isUtility: false))
        }
        let burst = triageSections([ShotGroup(shots: [shot("a", 0.2), shot("b", 0.8)], isComparison: true, evidence: .burst)])[0]
        let visual = triageSections([ShotGroup(shots: [shot("c", 0.2), shot("d", 0.8)], isComparison: true, evidence: .visualSimilarity)])[0]
        let sameDay = triageSections([ShotGroup(shots: [shot("e", 0.2), shot("f", 0.8)], isComparison: true, evidence: .sameDaySimilarity)])[0]

        XCTAssertTrue(burst.allowsQuickResolve)
        XCTAssertTrue(visual.allowsQuickResolve)
        XCTAssertFalse(sameDay.allowsQuickResolve)

        let batch = quickResolveBatch(for: [burst, visual, sameDay], existingMarks: ["c": .keep], queued: [])
        XCTAssertEqual(batch.groupCount, 2)
        XCTAssertEqual(batch.updates["b"], .keep)
        XCTAssertEqual(batch.updates["a"], .discard)
        XCTAssertEqual(batch.updates["d"], .keep)
        // Already-kept shot "c" must not be overwritten as discard, and same-day group is skipped.
        XCTAssertNil(batch.updates["c"])
        XCTAssertNil(batch.updates["e"])
        XCTAssertNil(batch.updates["f"])
    }
}
