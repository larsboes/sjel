import XCTest
@testable import LearningKit

final class LearningKitTests: XCTestCase {
    struct Device: LearningProgressCache {
        var progress = LearningProgressSnapshot()
        var pendingProgress: [LearningProgressChange] = []
        var index = 0

        mutating func synchronizeProgress(at root: URL) throws {
            let before = self
            self = try LearningProgressSync.run(at: root, load: { before }) { edit in
                var cache = before
                try edit(&cache)
                return cache
            }
        }
    }

    func vault() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testStaleDeviceCanBrowseAndRefreshWithoutChangingVault() throws {
        let root = try vault()
        var phone = Device()
        var mac = Device()
        mac.record(.favorite("A", true))
        try mac.synchronizeProgress(at: root)
        let file = root.appendingPathComponent(LearningProgressSnapshot.fileName)
        let bytes = try Data(contentsOf: file)
        phone.index += 1
        phone.progress.updatedAt = .distantFuture
        try phone.synchronizeProgress(at: root)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(phone.progress.favoriteIDs, ["A"])
    }

    func testStaleEditsPreserveOtherCardsAndReplaySafely() throws {
        let root = try vault()
        var phone = Device()
        var mac = Device()
        phone.record(.favorite("B", true))
        mac.record(.favorite("A", true))
        try mac.synchronizeProgress(at: root)
        try phone.synchronizeProgress(at: root)
        XCTAssertEqual(phone.progress.favoriteIDs, ["A", "B"])
        phone.record(.favorite("A", false))
        phone.record(.rate("B", from: nil, rating: .easy, at: Date(timeIntervalSince1970: 100)))
        var retry = phone
        try phone.synchronizeProgress(at: root)
        try retry.synchronizeProgress(at: root)
        XCTAssertEqual(retry.progress.favoriteIDs, ["B"])
        XCTAssertEqual(retry.progress.cardReviews["B"]?.box, 2)
        XCTAssertTrue(retry.pendingProgress.isEmpty)
    }

    func testConcurrentDevicesKeepDistinctChanges() async throws {
        let root = try vault()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<8 {
                group.addTask {
                    var device = Device()
                    device.record(.favorite(String(index), true))
                    try device.synchronizeProgress(at: root)
                }
            }
            try await group.waitForAll()
        }
        var reader = Device()
        try reader.synchronizeProgress(at: root)
        XCTAssertEqual(reader.progress.favoriteIDs, Set((0..<8).map(String.init)))
    }

    func testAChangeDuringTheExchangeIsKeptAndSentNext() throws {
        let root = try vault()
        var phone = Device()
        phone.record(.favorite("A", true))
        let before = phone
        phone = try LearningProgressSync.run(at: root, load: { before }) { edit in
            // The vault already has the first change, and the owner makes two more.
            var cache = before
            cache.record(.favorite("A", false))
            cache.record(.favorite("B", true))
            try edit(&cache)
            return cache
        }
        XCTAssertEqual(phone.pendingProgress, [.favorite("A", false), .favorite("B", true)])
        XCTAssertEqual(phone.progress.favoriteIDs, ["B"])
        try phone.synchronizeProgress(at: root)
        var reader = Device()
        try reader.synchronizeProgress(at: root)
        XCTAssertEqual(reader.progress.favoriteIDs, ["B"])
    }

    func testDamagedVaultPreservesPendingChangesAndOriginalBytes() throws {
        let root = try vault()
        let file = root.appendingPathComponent(LearningProgressSnapshot.fileName)
        try Data("damaged".utf8).write(to: file)
        var phone = Device()
        phone.record(.mastery("A", true))
        XCTAssertThrowsError(try phone.synchronizeProgress(at: root))
        XCTAssertEqual(phone.pendingProgress.count, 1)
        XCTAssertEqual(try Data(contentsOf: file), Data("damaged".utf8))
    }

    func testLearningCardFilterCategoriesAndFavorites() {
        let cards = [
            LearningCard(id: "v", title: "Word", kind: .vocab, snippet: "Def"),
            LearningCard(id: "a", title: "Calm", kind: .affirmation, snippet: "Breathe"),
            LearningCard(id: "q", title: "Quote", kind: .quote, snippet: "Text"),
            LearningCard(id: "c", title: "Concept", kind: .concept, snippet: "Idea"),
            LearningCard(id: "l", title: "Learn", kind: .learning, snippet: "Note")
        ]
        XCTAssertEqual(LearningCardFilter.all.filter(cards).count, 5)
        XCTAssertEqual(LearningCardFilter.vocab.filter(cards).map(\.id), ["v"])
        XCTAssertEqual(LearningCardFilter.affirmations.filter(cards).map(\.id), ["a"])
        XCTAssertEqual(LearningCardFilter.quotes.filter(cards).map(\.id), ["q"])
        XCTAssertEqual(LearningCardFilter.knowledge.filter(cards).map(\.id), ["c", "l"])
        XCTAssertEqual(LearningCardFilter.saved.filter(cards, favorites: ["a", "l"]).map(\.id), ["a", "l"])
    }

    func testStableIDsSurviveLineInsertionsAndQuoteAttributionRoundTrips() throws {
        let root = try vault()
        let resources = root.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)

        let vocabURL = resources.appendingPathComponent("Vocab.md")
        try """
        # Vocab
        - **Sonder** — Everyone has a vivid inner life
        """.write(to: vocabURL, atomically: true, encoding: .utf8)

        let initialID = try XCTUnwrap(VaultLearningParser.loadAll(root: root).first(where: { $0.title == "Sonder" })?.id)

        try """
        # Vocab
        - **Equanimity** — Calmness under pressure
        - **Sonder** — Everyone has a vivid inner life
        """.write(to: vocabURL, atomically: true, encoding: .utf8)

        let shiftedID = try XCTUnwrap(VaultLearningParser.loadAll(root: root).first(where: { $0.title == "Sonder" })?.id)
        XCTAssertEqual(initialID, shiftedID)

        let quoteBlock = VaultLearningParser.formatEntryBlock(
            kind: .quote,
            title: "Marcus Aurelius",
            snippet: "You have power over your mind, not outside events.",
            example: "",
            tag: ""
        )
        try "# Quotes\n\n\(quoteBlock)\n".write(
            to: resources.appendingPathComponent("Quotes.md"),
            atomically: true,
            encoding: .utf8
        )
        let quote = try XCTUnwrap(VaultLearningParser.loadAll(root: root).first(where: { $0.kind == .quote }))
        XCTAssertEqual(quote.title, "Marcus Aurelius")
        XCTAssertEqual(quote.snippet, "You have power over your mind, not outside events.")
    }

    func testLanguageDetectionMatchesWholeTokens() {
        XCTAssertEqual(LearningSpeech.languageCode(for: "Italian"), "it-IT")
        XCTAssertEqual(LearningSpeech.languageCode(for: "Spanish / Travel"), "es-ES")
        XCTAssertEqual(LearningSpeech.languageCode(for: "Deutsch"), "de-DE")
        XCTAssertEqual(LearningSpeech.languageCode(for: "vital"), "en-US")
        XCTAssertEqual(LearningSpeech.languageCode(for: "digital hospital"), "en-US")
        XCTAssertEqual(LearningSpeech.languageCode(for: "spanner"), "en-US")
    }

    func testLearningStateFileCreatesMissingParentDirectory() throws {
        let root = try vault()
        let nested = root.appendingPathComponent("sub/dir/state.json")
        let updated = try LearningStateFile.update(at: nested, initial: LearningProgressSnapshot()) { snap in
            snap.favoriteIDs.insert("card-1")
        }
        XCTAssertEqual(updated.favoriteIDs, ["card-1"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: nested.path))
    }

    func testLearningCardFilterWidgetDeckFiltersAndFallsBack() {
        let cards = [
            LearningCard(id: "v1", title: "Sonder", kind: .vocab, snippet: "Vivid life"),
            LearningCard(id: "q1", title: "Seneca", kind: .quote, snippet: "Begin at once to live."),
            LearningCard(id: "c1", title: "Backpressure", kind: .concept, snippet: "Bounded queues"),
        ]
        XCTAssertEqual(
            LearningCardFilter.vocab.widgetDeck(from: cards, favorites: [], fallback: LearningDefaults.starterCards).map(\.id),
            ["v1"]
        )
        XCTAssertEqual(
            LearningCardFilter.saved.widgetDeck(from: cards, favorites: ["q1"], fallback: LearningDefaults.starterCards).map(\.id),
            ["q1"]
        )
        // Empty filtered subset falls back to the full deck rather than crashing on empty index.
        XCTAssertEqual(
            LearningCardFilter.affirmations.widgetDeck(from: cards, favorites: [], fallback: LearningDefaults.starterCards).count,
            3
        )
        // Empty source falls back to starter cards.
        XCTAssertFalse(
            LearningCardFilter.vocab.widgetDeck(from: [], favorites: [], fallback: LearningDefaults.starterCards).isEmpty
        )
    }
}
