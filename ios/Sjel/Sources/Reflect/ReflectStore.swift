import Foundation
import LearningKit
import Observation
import SwiftUI

@MainActor
@Observable
final class ReflectStore {
    var checkInDraft = CheckInDraft()
    private(set) var entries: [MoodEntry] = []
    private(set) var learningCards: [VaultLearningCard] = ReflectDefaults.starterCards
    var currentCardIndex: Int = 0
    private(set) var favoriteCardIDs: Set<String> = []
    private(set) var masteredCardIDs: Set<String> = []
    private(set) var cardReviews: [String: CardReviewState] = [:]
    var lastError: String?

    private let sharedStore: ReflectSharedStore
    private weak var activeVault: Vault?
    @ObservationIgnored private var lastSyncedFingerprint: String?
    @ObservationIgnored private var lastSyncedRoot: URL?
    /// Counts what the owner changed. A sync that began before a change does not count as the newest one.
    @ObservationIgnored private var vaultWrites = 0 { didSet { lastSyncedFingerprint = nil } }
    @ObservationIgnored private var lastIndexedCards: [VaultLearningCard]?
    private(set) var lastSyncSkippedUnchanged = false

    init(sharedStore: ReflectSharedStore = ReflectSharedStore()) {
        self.sharedStore = sharedStore
        let snap = sharedStore.load()
        self.entries = snap.recentEntries.sorted { $0.date > $1.date }
        self.learningCards = snap.learningCards
        self.currentCardIndex = snap.currentIndexClamped
        self.favoriteCardIDs = snap.favoriteCardIDs
        self.masteredCardIDs = snap.masteredCardIDs
        self.cardReviews = snap.cardReviews
    }

    var currentCard: VaultLearningCard {
        let cards = learningCards.isEmpty ? ReflectDefaults.starterCards : learningCards
        let idx = ((currentCardIndex % cards.count) + cards.count) % cards.count
        return cards[idx]
    }

    func selectCard(_ card: VaultLearningCard) {
        guard let idx = learningCards.firstIndex(where: { $0.id == card.id }) else { return }
        currentCardIndex = idx
        updateLearningCache { $0.pinnedCardIndex = self.currentCardIndex }
    }

    func toggleFavorite(_ card: VaultLearningCard) {
        updateLearningCache(sync: true) { $0.record(.favorite(card.id, !self.favoriteCardIDs.contains(card.id))) }
    }

    func toggleMastered(_ card: VaultLearningCard) {
        updateLearningCache(sync: true) { $0.record(.mastery(card.id, !self.masteredCardIDs.contains(card.id))) }
    }

    func reviewCard(_ card: VaultLearningCard, rating: ReviewCardRating, now: Date = Date()) {
        updateLearningCache(sync: true) {
            $0.record(.rate(card.id, from: $0.cardReviews[card.id], rating: rating, at: now))
        }
    }

    func isDue(_ card: VaultLearningCard, at now: Date = Date()) -> Bool {
        guard let review = cardReviews[card.id] else { return card.kind == .vocab }
        return review.nextReviewAt <= now
    }

    var dueVocabCount: Int {
        learningCards.filter { $0.kind == .vocab && isDue($0) }.count
    }

    private func updateLearningCache(sync: Bool = false, _ edit: (inout ReflectSharedSnapshot) -> Void) {
        do {
            showProgress(try sharedStore.update(edit))
            if sync, let vaultRoot = activeVault?.root {
                vaultWrites += 1
                let store = sharedStore
                Task.detached(priority: .utility) { [weak self] in
                    do {
                        try Vault.withAccess(root: vaultRoot) { _ = try LearningProgressSync.run(at: $0, load: store.load, update: store.update) }
                        // Not the result itself: a change can be newer.
                        await MainActor.run { self?.showProgress(store.load()) }
                    } catch {
                        await MainActor.run { self?.lastError = error.localizedDescription }
                    }
                }
            }
        } catch { lastError = error.localizedDescription }
    }

    private func showProgress(_ snap: ReflectSharedSnapshot) {
        favoriteCardIDs = snap.favoriteCardIDs
        masteredCardIDs = snap.masteredCardIDs
        cardReviews = snap.cardReviews
    }

    // MARK: - Sync with Obsidian Vault

    private var syncTask: Task<Void, Never>?

    func sync(vault: Vault) {
        self.activeVault = vault
        let task = startSyncTask(vault: vault)
        syncTask = task
    }

    /// Awaits a full sync cycle (for tests and callers that need completion).
    func syncAndWait(vault: Vault) async {
        self.activeVault = vault
        let task = startSyncTask(vault: vault)
        syncTask = task
        await task?.value
    }

    private func startSyncTask(vault: Vault) -> Task<Void, Never>? {
        let snap = sharedStore.load()

        guard let vaultRoot = vault.root else {
            self.entries = snap.recentEntries.sorted { $0.date > $1.date }
            self.learningCards = snap.learningCards
            self.currentCardIndex = snap.currentIndexClamped
            showProgress(snap)
            return nil
        }

        let pendingWidgetEntries = snap.pendingWidgetEntries
        let snapEntries = snap.recentEntries
        let snapPinned = snap.pinnedCardIndex
        let previousFingerprint = lastSyncedFingerprint
        let previousRoot = lastSyncedRoot
        let writesBefore = vaultWrites
        let shownEntries = entries, shownCards = Set(learningCards.map(\.id))
        let store = sharedStore
        syncTask?.cancel()
        return Task.detached(priority: .utility) { [weak self] in
            // 1. Flush pending widget moods to vault off @MainActor and mirror them to HealthKit.
            var delivered = Set<String>()
            var newlyDeliveredEntries: [MoodEntry] = []
            var writeError: String?
            if !pendingWidgetEntries.isEmpty {
                for pending in pendingWidgetEntries {
                    do {
                        if try Self.writeMoodToVault(pending, root: vaultRoot, pendingIn: store) {
                            newlyDeliveredEntries.append(pending)
                        }
                        delivered.insert(pending.id)
                    } catch {
                        writeError = error.localizedDescription
                    }
                }
            }
            if !delivered.isEmpty {
                do { _ = try store.update { $0.pendingWidgetEntries.removeAll { delivered.contains($0.id) } } }
                catch { writeError = error.localizedDescription }
            }
            if !newlyDeliveredEntries.isEmpty {
                for entry in newlyDeliveredEntries {
                    await StateOfMindSync.save(
                        mood: entry.mood,
                        emotions: entry.emotions,
                        triggers: entry.triggers,
                        date: entry.date
                    )
                }
            }
            guard !Task.isCancelled else { return }

            // 2. Fingerprint mood + learning source files; skip parsing, Spotlight, and widget reload when unchanged.
            let fingerprint = Self.vaultFingerprint(root: vaultRoot)
            if delivered.isEmpty,
               previousRoot == vaultRoot,
               previousFingerprint == fingerprint {
                await MainActor.run {
                    guard let self else { return }
                    if let writeError { self.lastError = writeError }
                    self.lastSyncSkippedUnchanged = true
                }
                return
            }

            let vaultEntries = Self.readMoodEntries(root: vaultRoot)
            let scannedCards = (try? Vault.withAccess(root: vaultRoot) { root in
                VaultLearningParser.loadAll(root: root)
            }) ?? []
            guard !Task.isCancelled else { return }

            var combined = scannedCards
            if !scannedCards.contains(where: { $0.kind == .vocab }) {
                combined += ReflectDefaults.starterVocab
            }
            if !scannedCards.contains(where: { $0.kind == .affirmation || $0.kind == .quote }) {
                combined += ReflectDefaults.starterAffirmations
            }
            if combined.isEmpty {
                combined = ReflectDefaults.starterCards
            }

            var incoming = vaultEntries.isEmpty ? snapEntries : vaultEntries
            let knownIDs = Set(incoming.map(\.id))
            incoming += pendingWidgetEntries.filter { !delivered.contains($0.id) && !knownIDs.contains($0.id) }
            let sortedEntries = incoming.sorted { $0.date > $1.date }
            let pinnedIndex = ((snapPinned % combined.count) + combined.count) % combined.count

            // Synchronize progress & update reflect-state.json off @MainActor.
            var progressError: String?
            do {
                try store.update { cache in
                    let merged = Self.mergeMoods(sortedEntries, since: snapEntries, current: cache.recentEntries)
                    cache.recentEntries = Array(merged.prefix(200))
                    let added = Self.added(in: cache.learningCards, since: shownCards, to: combined)
                    cache.learningCards = added + combined
                    cache.pinnedCardIndex = added.isEmpty ? pinnedIndex : 0
                }
                try Vault.withAccess(root: vaultRoot) { _ = try LearningProgressSync.run(at: $0, load: store.load, update: store.update) }
            } catch { progressError = error.localizedDescription }
            // Refresh fingerprint after the exchange may have updated `.smiverk-learning.json`.
            let finalFingerprint = Self.vaultFingerprint(root: vaultRoot)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self else { return }
                self.entries = Self.mergeMoods(sortedEntries, since: shownEntries, current: self.entries)
                let added = Self.added(in: self.learningCards, since: shownCards, to: combined)
                self.learningCards = added + combined
                self.currentCardIndex = added.isEmpty ? pinnedIndex : 0
                self.showProgress(store.load())
                if let err = writeError ?? progressError {
                    self.lastError = err
                }
                if self.lastIndexedCards != combined {
                    self.lastIndexedCards = combined
                    SjelSpotlight.indexLearningCards(combined)
                }
                self.lastSyncedRoot = vaultRoot
                self.lastSyncedFingerprint = self.vaultWrites == writesBefore ? finalFingerprint : nil
                self.lastSyncSkippedUnchanged = false
            }
        }
    }

    /// The cards of `cards` that are newer than `shown` and that the vault did not have yet when it was read.
    nonisolated private static func added(in cards: [VaultLearningCard], since shown: Set<String>, to vault: [VaultLearningCard]) -> [VaultLearningCard] {
        cards.filter { card in !shown.contains(card.id) && !vault.contains { $0.id == card.id || ($0.kind == card.kind && $0.snippet == card.snippet) } }
    }

    /// Computes a lightweight metadata fingerprint (relative path + mtime + size) over all mood and learning
    /// source files plus `.smiverk-learning.json` so unchanged foreground transitions skip full reparsing.
    nonisolated static func vaultFingerprint(root: URL) -> String {
        (try? Vault.withAccess(root: root) { accessibleRoot -> String in
            let stdRoot = accessibleRoot.standardizedFileURL
            let fm = FileManager.default
            var entries: [String] = []
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]

            func recordFile(_ url: URL, rel: String) {
                guard fm.fileExists(atPath: url.path) else { return }
                let vals = try? url.resourceValues(forKeys: keys)
                let mtime = vals?.contentModificationDate?.timeIntervalSince1970 ?? 0
                let size = vals?.fileSize ?? 0
                entries.append("\(rel)|\(Int64((mtime * 1000).rounded()))|\(size)")
            }

            func recordDirectory(_ relDir: String, recursive: Bool) {
                let dir = stdRoot.appendingPathComponent(relDir, isDirectory: true)
                guard fm.fileExists(atPath: dir.path) else { return }
                if recursive {
                    guard let enumerator = fm.enumerator(
                        at: dir,
                        includingPropertiesForKeys: Array(keys),
                        options: [.skipsHiddenFiles]
                    ) else { return }
                    for case let url as URL in enumerator where url.pathExtension == "md" {
                        let std = url.standardizedFileURL
                        let prefix = stdRoot.path.hasSuffix("/") ? stdRoot.path : stdRoot.path + "/"
                        let rel = std.path.hasPrefix(prefix) ? String(std.path.dropFirst(prefix.count)) : std.lastPathComponent
                        recordFile(std, rel: rel)
                    }
                } else {
                    guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys)) else { return }
                    for file in files where file.pathExtension == "md" {
                        recordFile(file, rel: "\(relDir)/\(file.lastPathComponent)")
                    }
                }
            }

            recordDirectory("Journal/Mood", recursive: false)
            recordFile(stdRoot.appendingPathComponent("Resources/Vocab.md"), rel: "Resources/Vocab.md")
            recordDirectory("Resources/Vocab", recursive: true)
            for rel in [
                "Resources/Affirmations.md",
                "Journal/Affirmations.md",
                "Resources/Quotes and one-liners.md",
                "Resources/Quotes.md",
                ".smiverk-learning.json"
            ] {
                recordFile(stdRoot.appendingPathComponent(rel), rel: rel)
            }
            recordDirectory("Knowledge", recursive: true)

            entries.sort()
            return entries.joined(separator: "\n")
        }) ?? ""
    }

    // MARK: - Add Vocab / Affirmation / Quote to Vault

    func addLearningCard(
        vault: Vault,
        kind: VaultLearningCard.Kind,
        title: String,
        snippet: String,
        example: String = "",
        tag: String = ""
    ) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSnippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanExample = example.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSnippet.isEmpty else { return }

        let relPath: String
        switch kind {
        case .vocab:
            relPath = "Resources/Vocab.md"
        case .affirmation:
            relPath = "Resources/Affirmations.md"
        case .quote:
            relPath = vault.root.map { VaultFiles(root: $0).noteExists("Resources/Quotes and one-liners.md") } == true
                ? "Resources/Quotes and one-liners.md"
                : "Resources/Quotes.md"
        default:
            relPath = "Resources/Affirmations.md"
        }

        if let root = vault.root {
            vaultWrites += 1
            Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    try Self.writeLearningCardToVault(
                        relPath: relPath,
                        kind: kind,
                        title: cleanTitle,
                        snippet: cleanSnippet,
                        example: cleanExample,
                        tag: cleanTag,
                        root: root
                    )
                    await MainActor.run { self?.lastError = nil }
                } catch {
                    await MainActor.run { self?.lastError = error.localizedDescription }
                }
            }
        }

        let cardTitle: String
        switch kind {
        case .vocab: cardTitle = cleanTitle.isEmpty ? "Vocabulary" : cleanTitle
        case .quote: cardTitle = cleanTitle.isEmpty ? "Saved Quote" : cleanTitle
        case .affirmation: cardTitle = cleanTitle.isEmpty ? "Personal Affirmation" : cleanTitle
        default: cardTitle = cleanTitle.isEmpty ? kind.rawValue : cleanTitle
        }

        let newCard = VaultLearningCard(
            id: "\(relPath)#local-\(UUID().uuidString)",
            title: cardTitle,
            kind: kind,
            snippet: cleanSnippet,
            example: cleanExample.isEmpty ? nil : cleanExample,
            tag: cleanTag.isEmpty ? nil : cleanTag,
            sourcePath: vault.root != nil ? relPath : nil,
            maturity: nil
        )

        learningCards.insert(newCard, at: 0)
        currentCardIndex = 0

        updateLearningCache {
            $0.learningCards = self.learningCards
            $0.pinnedCardIndex = 0
        }
    }

    nonisolated private static func writeLearningCardToVault(
        relPath: String,
        kind: VaultLearningCard.Kind,
        title: String,
        snippet: String,
        example: String,
        tag: String,
        root: URL
    ) throws {
        let entryBlock: String
        switch kind {
        case .vocab:
            var line = "- **\(title.isEmpty ? "Word" : title)** — \(snippet)"
            if !example.isEmpty { line += " · *\(example)*" }
            if !tag.isEmpty { line += " [\(tag)]" }
            entryBlock = line
        case .quote:
            var lines = ["> \(snippet)"]
            if !title.isEmpty {
                lines.append("")
                lines.append("— \(title)")
            }
            entryBlock = lines.joined(separator: "\n")
        default:
            entryBlock = "- \(snippet)"
        }

        let files = VaultFiles(root: root)
        if files.noteExists(relPath) {
            try files.appendBlock(entryBlock, toNote: relPath)
        } else {
            let (heading, summary): (String, String) = switch kind {
            case .vocab: ("Vocab", "Vocabulary words and phrases for active review.")
            case .quote: ("Quotes", "Saved quotations and one-liners.")
            default: ("Affirmations", "Personal affirmations and reminders.")
            }
            let content = """
            ---
            type: reference
            summary: "\(summary)"
            categories:
              - "[[Resources/Resources|Resources]]"
            ---

            # \(heading)

            \(entryBlock)
            """
            try files.createNote(relPath, text: content)
        }
    }

    // MARK: - Mood Logging & Queries

    /// A sync may read the vault before an edit finishes. Keep only the local changes since it started.
    nonisolated static func mergeMoods(_ incoming: [MoodEntry], since before: [MoodEntry], current: [MoodEntry]) -> [MoodEntry] {
        guard before != current else { return incoming }
        let old = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changed = current.filter { old[$0.id] != $0 }
        let deleted = Set(old.keys).subtracting(current.map(\.id))
        let local = deleted.union(changed.map(\.id))
        return (changed + incoming.filter { !local.contains($0.id) }).sorted { $0.date > $1.date }
    }

    @discardableResult
    func logMood(
        vault: Vault,
        mood: MoodLevel,
        emotions: [String],
        triggers: [String],
        note: String,
        date: Date = Date()
    ) async -> Bool {
        let entry = MoodEntry(
            date: date,
            mood: mood,
            emotions: emotions,
            triggers: triggers,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard await add(entry, to: vault) else { return false }
        Task {
            await StateOfMindSync.save(mood: mood, emotions: emotions, triggers: triggers, date: date)
        }
        return true
    }

    /// `logMood` without Health. Tests use it, because Health asks for access and the prompt stays open in the simulator.
    @discardableResult
    func add(_ entry: MoodEntry, to vault: Vault) async -> Bool {
        // Queue before closing the sheet. iOS may end the app before the vault write.
        do {
            try sharedStore.update { cache in
                cache.recentEntries = Array(([entry] + cache.recentEntries).prefix(200))
                cache.pendingWidgetEntries.append(entry)
            }
        } catch {
            lastError = error.localizedDescription
            guard let root = vault.root else { return false }
            // A damaged widget cache must not prevent a vault save or be overwritten.
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try Self.writeMoodToVault(entry, root: root)
                }.value
                vaultWrites += 1
                if vault.root == root { entries.insert(entry, at: 0) }
                return true
            } catch {
                lastError = error.localizedDescription
                return false
            }
        }
        entries.insert(entry, at: 0)
        vaultWrites += 1
        lastError = nil
        guard let root = vault.root else { return true }
        let store = sharedStore
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try Self.deliver(entry, root: root, store: store, queued: true)
                await MainActor.run { self?.lastError = nil }
            } catch {
                await MainActor.run { self?.lastError = error.localizedDescription }
            }
        }
        return true
    }

    func entries(on day: Date) -> [MoodEntry] {
        let cal = Calendar.current
        return entries
            .filter { cal.isDate($0.date, inSameDayAs: day) }
            .sorted { $0.date > $1.date }
    }

    /// Only publish a correction after the coordinated vault write succeeds.
    @discardableResult
    func updateEntry(_ original: MoodEntry, with replacement: MoodEntry?, vault: Vault) async -> Bool {
        guard replacement.map({ $0.id == original.id && $0.date == original.date }) ?? true,
              entries.contains(where: { $0.id == original.id }) else {
            lastError = "Refresh Reflect and open this check-in again."
            return false
        }

        func apply(to rows: inout [MoodEntry]) {
            if let index = rows.firstIndex(where: { $0.id == original.id }) {
                if let replacement { rows[index] = replacement }
                else { rows.remove(at: index) }
            }
        }
        guard let root = vault.root else {
            do {
                try sharedStore.update { cache in
                    guard let pending = cache.pendingWidgetEntries.first(where: { $0.id == original.id }),
                          Self.moodLine(for: pending) == Self.moodLine(for: original) else {
                        throw ScanError("Choose the vault before changing a synced check-in.")
                    }
                    apply(to: &cache.pendingWidgetEntries)
                    apply(to: &cache.recentEntries)
                }
                apply(to: &entries)
                vaultWrites += 1
                lastError = nil
                return true
            } catch {
                lastError = error.localizedDescription
                return false
            }
        }
        guard !sharedStore.load().pendingWidgetEntries.contains(where: { $0.id == original.id }) else {
            lastError = "Sync the check-in before changing it."
            return false
        }
        do {
            try await Task.detached(priority: .userInitiated) {
                try Self.changeMood(original, to: replacement, root: root)
            }.value
        } catch {
            lastError = error.localizedDescription
            return false
        }

        vaultWrites += 1
        lastError = nil
        if vault.root == root { apply(to: &entries) }
        updateLearningCache { apply(to: &$0.recentEntries) }
        return true
    }

    func deleteEntry(_ entry: MoodEntry, vault: Vault) async {
        await updateEntry(entry, with: nil, vault: vault)
    }

    func latestEntry(on day: Date = Date()) -> MoodEntry? {
        entries(on: day).first
    }

    var positiveTriggers: [(name: String, count: Int)] {
        countItems(entries.filter { $0.mood == .awesome || $0.mood == .good }.flatMap(\.triggers))
    }

    var topTriggers: [(name: String, count: Int)] {
        countItems(entries.flatMap(\.triggers))
    }

    var topEmotions: [(name: String, count: Int)] {
        countItems(entries.flatMap(\.emotions))
    }

    /// Writes a 7-day mood & learning summary into `Journal/Reflections/Weekly Digest.md` off `@MainActor`.
    func exportWeeklyDigest(vault: Vault) async -> String? {
        guard let root = vault.root else {
            lastError = "Pick the vault folder first."
            return nil
        }
        let cal = Calendar.current
        let now = Date()
        let weekAgo = cal.date(byAdding: .day, value: -7, to: now) ?? now.addingTimeInterval(-7 * 86_400)
        let recent = entries.filter { $0.date >= weekAgo }

        let avgScore: String
        if recent.isEmpty {
            avgScore = "No check-ins"
        } else {
            let avg = Double(recent.map(\.mood.score).reduce(0, +)) / Double(recent.count)
            avgScore = String(format: "%.1f / 5", avg)
        }

        let topEmo = countItems(recent.flatMap(\.emotions)).prefix(4).map { "\($0.name) (\($0.count))" }.joined(separator: ", ")
        let posTrig = countItems(recent.filter { $0.mood == .awesome || $0.mood == .good }.flatMap(\.triggers))
            .prefix(4).map { "\($0.name) (\($0.count))" }.joined(separator: ", ")
        let vocabCount = learningCards.filter { $0.kind == .vocab }.count
        let masteredVocab = learningCards.filter { $0.kind == .vocab && masteredCardIDs.contains($0.id) }.count

        let day = VaultDateFormatters.day.string(from: now)
        let block = """
        ## Week ending \(day)

        - **Check-ins:** \(recent.count) (avg mood: \(avgScore))
        - **Top emotions:** \(topEmo.isEmpty ? "—" : topEmo)
        - **Positive triggers:** \(posTrig.isEmpty ? "—" : posTrig)
        - **Vocab progress:** \(masteredVocab) / \(vocabCount) mastered
        """

        let relPath = "Journal/Reflections/Weekly Digest.md"
        do {
            try await Task.detached(priority: .userInitiated) {
                try Vault.withAccess(root: root) { accessibleRoot in
                    let dir = accessibleRoot.appendingPathComponent("Journal/Reflections", isDirectory: true)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                }
                let files = VaultFiles(root: root)
                if files.noteExists(relPath) {
                    try files.appendBlock(block, toNote: relPath)
                } else {
                    let content = """
                    ---
                    type: reflection
                    summary: "Weekly mood, triggers, and learning summaries from Sjel."
                    categories:
                      - "[[Journal]]"
                    ---

                    # Weekly Digest

                    \(block)
                    """
                    try files.createNote(relPath, text: content)
                }
            }.value
            lastError = nil
            return relPath
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    private func countItems(_ items: [String]) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for item in items where !item.isEmpty {
            counts[item, default: 0] += 1
        }
        return counts
            .map { (name: $0.key, count: $0.value) }
            .sorted { $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count }
    }

    // MARK: - Vault Markdown I/O (Mood)

    /// Writes a queued check-in and takes it off the queue. A failure leaves it there for the next sync.
    nonisolated static func deliver(_ entry: MoodEntry, root: URL, store: ReflectSharedStore, queued: Bool = false) throws {
        try writeMoodToVault(entry, root: root, pendingIn: queued ? store : nil)
        _ = try store.update { $0.pendingWidgetEntries.removeAll { $0.id == entry.id } }
    }

    nonisolated private static let moodWriteLock = NSLock()

    nonisolated private static func moodLine(for entry: MoodEntry) -> String {
        let stamp = VaultDateFormatters.dateTime.string(from: entry.date)
        var parts = ["**\(stamp)** · `\(entry.mood.title)`"]
        if !entry.emotions.isEmpty {
            parts.append("emotions: \(entry.emotions.joined(separator: ", "))")
        }
        if !entry.triggers.isEmpty {
            parts.append("triggers: \(entry.triggers.joined(separator: ", "))")
        }
        if !entry.note.isEmpty {
            let singleLineNote = entry.note.components(separatedBy: .newlines).joined(separator: " ")
            parts.append("note: \(singleLineNote)")
        }
        return "- \(parts.joined(separator: " | ")) <!-- id:\(entry.id) -->"
    }

    nonisolated private static func changeMood(_ original: MoodEntry, to replacement: MoodEntry?, root: URL) throws {
        moodWriteLock.lock()
        defer { moodWriteLock.unlock() }
        let month = VaultDateFormatters.yearMonth.string(from: original.date)
        let formatter = VaultDateFormatters.dateTime
        let expected = parseMoodLine(moodLine(for: original), formatter: formatter)
        let marker = "<!-- id:\(original.id) -->"
        try Vault.withAccess(root: root) { accessibleRoot in
            let url = accessibleRoot.appendingPathComponent("Journal/Mood/\(month).md")
            try VaultFiles.coordinatedWrite(to: url) { target in
                let existing = try String(contentsOf: target, encoding: .utf8)
                var lines = existing.components(separatedBy: "\n")
                let matches = lines.indices.filter { lines[$0].trimmingCharacters(in: .whitespaces).hasSuffix(marker) }
                guard matches.count == 1, let index = matches.first, let expected,
                      lines[index].hasPrefix("- **"),
                      parseMoodLine(lines[index], formatter: formatter, requireKnownFields: true) == expected else {
                    throw ScanError("The check-in changed or is missing. Refresh Reflect and open it again.")
                }
                if let replacement {
                    lines[index] = moodLine(for: replacement)
                } else {
                    lines.remove(at: index)
                }
                try lines.joined(separator: "\n").write(to: target, atomically: true, encoding: .utf8)
            }
        }
    }

    /// Returns false for a duplicate or a stale delivery after the queue was drained.
    @discardableResult
    nonisolated private static func writeMoodToVault(_ entry: MoodEntry, root: URL, pendingIn store: ReflectSharedStore? = nil) throws -> Bool {
        // A check-in and a sync can deliver the same entry. The second one must see the first.
        moodWriteLock.lock()
        defer { moodWriteLock.unlock() }
        let month = VaultDateFormatters.yearMonth.string(from: entry.date)
        if let store, !store.load().pendingWidgetEntries.contains(where: { $0.id == entry.id }) { return false }
        let line = moodLine(for: entry)

        let relPath = "Journal/Mood/\(month).md"
        let alreadyLogged = try Vault.withAccess(root: root) { accessibleRoot in
            let dir = accessibleRoot.appendingPathComponent("Journal/Mood", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fileURL = accessibleRoot.appendingPathComponent(relPath)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return false }
            let existing = try String(contentsOf: fileURL, encoding: .utf8)
            return existing.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces).hasSuffix("<!-- id:\(entry.id) -->") }
        }
        if alreadyLogged { return false }

        let files = VaultFiles(root: root)
        if files.noteExists(relPath) {
            try files.appendLines([(line, "Check-ins")], toNote: relPath)
        } else {
            let content = """
            ---
            type: mood-log
            month: "\(month)"
            categories:
              - "[[Journal]]"
            ---

            # Mood Log \(month)

            ## Check-ins

            \(line)
            """
            try files.createNote(relPath, text: content)
        }

        var dailyParts = ["Mood: \(entry.mood.title)"]
        if !entry.emotions.isEmpty {
            dailyParts.append("(\(entry.emotions.prefix(3).joined(separator: ", ")))")
        }
        if !entry.triggers.isEmpty {
            dailyParts.append("· \(entry.triggers.prefix(3).joined(separator: ", "))")
        }
        VaultDailyLog.append(root: root, entry: dailyParts.joined(separator: " "), date: entry.date)
        return true
    }

    nonisolated private static func readMoodEntries(root: URL) -> [MoodEntry] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return (try? Vault.withAccess(root: root) { root in
            let dir = root.appendingPathComponent("Journal/Mood", isDirectory: true)
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil
            ) else { return [] }

            var parsed: [MoodEntry] = []
            for file in files where file.pathExtension == "md" {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                for rawLine in text.split(whereSeparator: \.isNewline) {
                    let line = rawLine.trimmingCharacters(in: .whitespaces)
                    guard line.hasPrefix("- **") else { continue }
                    if let entry = parseMoodLine(line, formatter: formatter) {
                        parsed.append(entry)
                    }
                }
            }
            return parsed
        }) ?? []
    }

    nonisolated static func parseMoodLine(_ line: String, formatter: DateFormatter, requireKnownFields: Bool = false) -> MoodEntry? {
        var working = String(line.dropFirst(2))
        var id = UUID().uuidString
        if let idRange = working.range(of: "<!-- id:", options: .backwards) {
            let tail = working[idRange.upperBound...]
            if let end = tail.range(of: "-->") {
                id = String(tail[..<end.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            working = String(working[..<idRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        }

        let noteRange = working.range(of: " | note:")
        let note = noteRange.map { String(working[$0.upperBound...]).trimmingCharacters(in: .whitespaces) } ?? ""
        if let noteRange { working.removeSubrange(noteRange.lowerBound...) }
        let segments = working.components(separatedBy: " | ")
        guard let head = segments.first else { return nil }

        guard let firstStar = head.range(of: "**"),
              let secondStar = head.range(of: "**", range: firstStar.upperBound..<head.endIndex) else {
            return nil
        }
        let dateStr = String(head[firstStar.upperBound..<secondStar.lowerBound])
        guard let date = formatter.date(from: dateStr) else { return nil }

        guard let firstTick = head.range(of: "`", range: secondStar.upperBound..<head.endIndex),
              let secondTick = head.range(of: "`", range: firstTick.upperBound..<head.endIndex) else {
            return nil
        }
        if requireKnownFields, !head[secondTick.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        let moodStr = String(head[firstTick.upperBound..<secondTick.lowerBound])
        guard let mood = MoodLevel.from(label: moodStr) else { return nil }

        var emotions: [String] = []
        var triggers: [String] = []

        for rawSegment in segments.dropFirst() {
            let seg = rawSegment.trimmingCharacters(in: .whitespaces)
            if seg.hasPrefix("emotions:") {
                let raw = seg.dropFirst("emotions:".count)
                emotions = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            } else if seg.hasPrefix("triggers:") {
                let raw = seg.dropFirst("triggers:".count)
                triggers = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            } else if requireKnownFields {
                return nil
            }
        }

        return MoodEntry(id: id, date: date, mood: mood, emotions: emotions, triggers: triggers, note: note)
    }
}
