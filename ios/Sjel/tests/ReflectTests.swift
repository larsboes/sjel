import LearningKit
import XCTest
@testable import Sjel

final class ReflectTests: XCTestCase {
    func testVaultLearningParserParsesVocabQuotesAffirmationsAndKnowledge() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SjelVaultTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let resources = root.appendingPathComponent("Resources", isDirectory: true)
        let knowledgeTopic = root.appendingPathComponent("Knowledge/Systems", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: knowledgeTopic, withIntermediateDirectories: true)

        try """
        ---
        type: reference
        ---
        # Vocab

        ## English
        - **Sonder** — Realizing everyone has a vivid life · *A quiet wave of sonder.*

        ## Spanish
        | Word | Meaning | Example |
        |---|---|---|
        | Madrugada | Early morning hours | *Llegamos de madrugada.* |
        """.write(to: resources.appendingPathComponent("Vocab.md"), atomically: true, encoding: .utf8)

        try """
        # Quotes
        ## Stoicism
        > Waste no more time arguing what a good man should be. Be one.
        """.write(to: resources.appendingPathComponent("Quotes and one-liners.md"), atomically: true, encoding: .utf8)

        try """
        # Affirmations
        - Notice without judging what arises today.
        """.write(to: resources.appendingPathComponent("Affirmations.md"), atomically: true, encoding: .utf8)

        try """
        ---
        type: concept
        maturity: seedling
        summary: Bounded queues propagate backpressure upstream.
        ---
        # Backpressure
        """.write(to: knowledgeTopic.appendingPathComponent("Backpressure.md"), atomically: true, encoding: .utf8)

        try """
        ---
        type: moc
        ---
        # Systems
        """.write(to: knowledgeTopic.appendingPathComponent("Systems.md"), atomically: true, encoding: .utf8)

        let cards = VaultLearningParser.loadAll(root: root)

        let vocab = cards.filter { $0.kind == .vocab }
        XCTAssertEqual(vocab.count, 2)
        XCTAssertEqual(vocab[0].title, "Sonder")
        XCTAssertEqual(vocab[0].tag, "English")
        XCTAssertEqual(vocab[0].example, "A quiet wave of sonder.")
        XCTAssertEqual(vocab[1].title, "Madrugada")
        XCTAssertEqual(vocab[1].tag, "Spanish")
        XCTAssertEqual(vocab[1].example, "Llegamos de madrugada.")

        let quotes = cards.filter { $0.kind == .quote }
        XCTAssertEqual(quotes.count, 1)
        XCTAssertEqual(quotes[0].title, "Stoicism")

        let affirmations = cards.filter { $0.kind == .affirmation }
        XCTAssertEqual(affirmations.count, 1)

        let concepts = cards.filter { $0.kind == .concept }
        XCTAssertEqual(concepts.count, 1)
        XCTAssertEqual(concepts[0].title, "Backpressure")
        XCTAssertEqual(concepts[0].tag, "Systems")
        XCTAssertEqual(concepts[0].maturity, "seedling")
    }

    func testSnapshotDecodesLegacyJSONWithoutNewFields() throws {
        let legacyJSON = """
        {
          "recentEntries": [],
          "pendingWidgetEntries": [],
          "learningCards": [
            {
              "id": "k1",
              "title": "Legacy",
              "kind": "Concept",
              "snippet": "Still decodes cleanly."
            }
          ],
          "pinnedCardIndex": 0,
          "updatedAt": "2026-11-26T12:00:00Z"
        }
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snap = try decoder.decode(ReflectSharedSnapshot.self, from: legacyJSON)

        XCTAssertEqual(snap.learningCards.count, 1)
        XCTAssertTrue(snap.favoriteCardIDs.isEmpty)
        XCTAssertTrue(snap.masteredCardIDs.isEmpty)
        XCTAssertTrue(snap.cardReviews.isEmpty)
    }

    func testSpacedRepetitionIntervalProgression() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let first = CardReviewState.updated(from: nil, rating: .good, now: now)
        XCTAssertEqual(first.box, 1)
        XCTAssertEqual(first.nextReviewAt.timeIntervalSince(now), 86_400, accuracy: 0.1)

        let second = CardReviewState.updated(from: first, rating: .good, now: now)
        XCTAssertEqual(second.box, 2)
        XCTAssertEqual(second.nextReviewAt.timeIntervalSince(now), 3 * 86_400, accuracy: 0.1)

        let reset = CardReviewState.updated(from: second, rating: .again, now: now)
        XCTAssertEqual(reset.box, 0)
        XCTAssertEqual(reset.nextReviewAt.timeIntervalSince(now), 600, accuracy: 0.1)

        let easy = CardReviewState.updated(from: nil, rating: .easy, now: now)
        XCTAssertEqual(easy.box, 2)
        XCTAssertEqual(easy.nextReviewAt.timeIntervalSince(now), 3 * 86_400, accuracy: 0.1)
    }

    func testMoodMarkdownLineParsingRoundTrip() throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        let line = "- **2026-12-11 08:45** `Good` | emotions: Calm, Focused | triggers: Sleep, Focus | note: Clear head after walk <!-- id:mood-123 -->"
        let parsed = try XCTUnwrap(ReflectStore.parseMoodLine(line, formatter: formatter))
        XCTAssertEqual(parsed.id, "mood-123")
        XCTAssertEqual(parsed.mood, .good)
        XCTAssertEqual(parsed.emotions, ["Calm", "Focused"])
        XCTAssertEqual(parsed.triggers, ["Sleep", "Focus"])
        XCTAssertEqual(parsed.note, "Clear head after walk")
        XCTAssertEqual(formatter.string(from: parsed.date), "2026-12-11 08:45")
    }

    @MainActor func testAMoodIsQueuedUntilTheVaultHasIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SjelMoodTest-\(UUID().uuidString)", isDirectory: true)
        let root = folder.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shared = ReflectSharedStore(fileURL: folder.appendingPathComponent("reflect-state.json"))
        let store = ReflectStore(sharedStore: shared)
        setenv("SJEL_VAULT", root.path, 1)
        let vault = Vault()
        unsetenv("SJEL_VAULT")

        // Not through `logMood`: it asks for Health access, and the prompt would stay open in the Simulator.
        let entry = MoodEntry(date: Date(), mood: .good, emotions: [], triggers: [], note: "queued")
        let id = entry.id
        try shared.update { $0.pendingWidgetEntries.append(entry) }
        XCTAssertThrowsError(try ReflectStore.deliver(entry, root: folder.appendingPathComponent("reflect-state.json"), store: shared))
        XCTAssertEqual(shared.load().pendingWidgetEntries.map(\.id), [id], "A failed write stays queued")
        try ReflectStore.deliver(entry, root: root, store: shared)
        try ReflectStore.deliver(entry, root: root, store: shared)
        XCTAssertTrue(shared.load().pendingWidgetEntries.isEmpty)
        let notes = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Journal/Mood"), includingPropertiesForKeys: nil)
        let text = try String(contentsOf: XCTUnwrap(notes.first), encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: "id:\(id)").count, 2, "Exactly one line")

        await store.syncAndWait(vault: vault)
        XCTAssertFalse(store.lastSyncSkippedUnchanged)
        await store.syncAndWait(vault: vault)
        XCTAssertTrue(store.lastSyncSkippedUnchanged, "An unchanged vault is not read again")
    }

    /// Holds the progress file as a slow iCloud would, while a sync has already read the moods.
    @MainActor func testWhatTheOwnerDoesDuringASlowSyncDoesNotWaitAndStays() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SjelSlowSync-\(UUID().uuidString)", isDirectory: true)
        let root = folder.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shared = ReflectSharedStore(fileURL: folder.appendingPathComponent("State/reflect-state.json"))
        let store = ReflectStore(sharedStore: shared)
        setenv("SJEL_VAULT", root.path, 1)
        let vault = Vault()
        unsetenv("SJEL_VAULT")
        let first = store.learningCards[0], second = store.learningCards[1]
        store.toggleFavorite(first)

        // `LearningStateFile` locks the folder of the file.
        let lock = open(root.path, O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(flock(lock, LOCK_EX), 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { close(lock) }
        let sync = Task { await store.syncAndWait(vault: vault) }
        try await Task.sleep(for: .milliseconds(700))

        let started = ContinuousClock.now
        store.toggleFavorite(second)
        let entry = MoodEntry(date: Date(), mood: .good, emotions: [], triggers: [], note: "during the sync")
        store.add(entry, to: vault)
        store.addLearningCard(vault: vault, kind: .vocab, title: "Saudade", snippet: "longing")
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(300))

        await sync.value
        XCTAssertTrue(store.entries.contains { $0.id == entry.id })
        XCTAssertEqual(store.learningCards.filter { $0.snippet == "longing" }.count, 1)
        XCTAssertTrue(store.favoriteCardIDs.isSuperset(of: [first.id, second.id]))
        await store.syncAndWait(vault: vault)
        XCTAssertFalse(store.lastSyncSkippedUnchanged, "The first sync did not see the new entry")
        XCTAssertTrue(store.entries.contains { $0.id == entry.id })
        let saved = try LearningStateFile.read(LearningProgressSnapshot.self, at: root.appendingPathComponent(LearningProgressSnapshot.fileName))
        XCTAssertEqual(saved?.favoriteIDs.isSuperset(of: [first.id, second.id]), true)
        XCTAssertTrue(shared.load().pendingProgress.isEmpty)
    }

    func testDailyLogWritesToMonthlyNoteNotDailyFolder() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SjelDailyLogTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 25
        components.hour = 9
        components.minute = 30
        let date = try XCTUnwrap(Calendar.current.date(from: components))

        VaultDailyLog.append(root: root, entry: "Mood: Good", date: date)

        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Daily").path))
        let monthly = root.appendingPathComponent("Journal/Monthly/2026-12.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: monthly.path))
        let text = try String(contentsOf: monthly, encoding: .utf8)
        XCTAssertTrue(text.contains("## Log"))
        XCTAssertTrue(text.contains("09:30 Mood: Good"))
    }

    @MainActor func testDeleteEntryRemovesFromMemoryAndVault() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SjelDeleteMoodTest-\(UUID().uuidString)", isDirectory: true)
        let root = folder.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let shared = ReflectSharedStore(fileURL: folder.appendingPathComponent("reflect-state.json"))
        let store = ReflectStore(sharedStore: shared)
        setenv("SJEL_VAULT", root.path, 1)
        let vault = Vault()
        unsetenv("SJEL_VAULT")

        let entry = MoodEntry(date: Date(), mood: .good, emotions: ["Calm"], triggers: ["Sleep"], note: "to delete")
        try ReflectStore.deliver(entry, root: root, store: shared)
        await store.syncAndWait(vault: vault)
        XCTAssertTrue(store.entries.contains { $0.id == entry.id })

        store.deleteEntry(entry, vault: vault)
        XCTAssertFalse(store.entries.contains { $0.id == entry.id })
        XCTAssertFalse(shared.load().recentEntries.contains { $0.id == entry.id })
        XCTAssertFalse(shared.load().pendingWidgetEntries.contains { $0.id == entry.id })

        try await Task.sleep(for: .milliseconds(300))
        let notes = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Journal/Mood"), includingPropertiesForKeys: nil)
        let text = try String(contentsOf: XCTUnwrap(notes.first), encoding: .utf8)
        XCTAssertFalse(text.contains("id:\(entry.id)"))
    }
}
