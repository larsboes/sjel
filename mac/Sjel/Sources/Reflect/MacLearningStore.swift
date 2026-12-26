import Foundation
import LearningKit
import Observation

@MainActor
@Observable
final class MacLearningStore {
    private(set) var cards: [LearningCard] = LearningDefaults.starterCards
    var currentIndex: Int = 0
    private(set) var favoriteIDs: Set<String> = []
    private(set) var masteredIDs: Set<String> = []
    private(set) var cardReviews: [String: CardReviewState] = [:]
    var lastError: String?

    private let sharedStore: MacLearningSharedStore
    private var vaultRoot: URL = SjelPaths.vault
    private var syncTask: Task<Void, Never>?
    /// The last exchange with the vault after a change. Tests wait for it.
    @ObservationIgnored private(set) var progressTask: Task<Void, Never>?

    init(sharedStore: MacLearningSharedStore = MacLearningSharedStore()) {
        self.sharedStore = sharedStore
        let snap = sharedStore.load()
        self.cards = snap.cards
        self.currentIndex = snap.currentIndexClamped
        self.favoriteIDs = snap.favoriteIDs
        self.masteredIDs = snap.masteredIDs
        self.cardReviews = snap.cardReviews
    }

    var currentCard: LearningCard {
        let list = cards.isEmpty ? LearningDefaults.starterCards : cards
        let idx = ((currentIndex % list.count) + list.count) % list.count
        return list[idx]
    }

    func sync(vaultRoot: URL = SjelPaths.vault) {
        self.vaultRoot = vaultRoot
        let store = sharedStore
        syncTask?.cancel()
        syncTask = Task.detached(priority: .utility) { [weak self] in
            let snap = store.load()
            let scanned = VaultLearningParser.loadAll(root: vaultRoot)
            guard !Task.isCancelled else { return }

            var combined = scanned
            if !scanned.contains(where: { $0.kind == .vocab }) {
                combined += LearningDefaults.starterVocab
            }
            if !scanned.contains(where: { $0.kind == .affirmation || $0.kind == .quote }) {
                combined += LearningDefaults.starterAffirmations
            }
            if combined.isEmpty {
                combined = LearningDefaults.starterCards
            }

            let pinned = ((snap.pinnedIndex % combined.count) + combined.count) % combined.count
            var syncError: String?
            do {
                try store.update {
                    $0.cards = combined
                    $0.pinnedIndex = pinned
                }
                try LearningProgressSync.run(at: vaultRoot, load: store.load, update: store.update)
            } catch { syncError = error.localizedDescription }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.cards = combined
                self.currentIndex = pinned
                self.showProgress(store.load())
                if let syncError { self.lastError = syncError }
            }
        }
    }

    func selectCard(_ card: LearningCard) {
        guard let idx = cards.firstIndex(where: { $0.id == card.id }) else { return }
        currentIndex = idx
        updateCache { $0.pinnedIndex = self.currentIndex }
    }

    func toggleFavorite(_ card: LearningCard) {
        updateCache(sync: true) { $0.record(.favorite(card.id, !self.favoriteIDs.contains(card.id))) }
    }

    func toggleMastered(_ card: LearningCard) {
        updateCache(sync: true) { $0.record(.mastery(card.id, !self.masteredIDs.contains(card.id))) }
    }

    func reviewCard(_ card: LearningCard, rating: ReviewCardRating, now: Date = Date()) {
        updateCache(sync: true) {
            $0.record(.rate(card.id, from: $0.cardReviews[card.id], rating: rating, at: now))
        }
    }

    func addCard(
        kind: LearningCard.Kind,
        title: String,
        snippet: String,
        example: String = "",
        tag: String = "",
        vaultRoot: URL = SjelPaths.vault
    ) {
        self.vaultRoot = vaultRoot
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
            let quotesOneLiners = vaultRoot.appendingPathComponent("Resources/Quotes and one-liners.md")
            relPath = FileManager.default.fileExists(atPath: quotesOneLiners.path)
                ? "Resources/Quotes and one-liners.md"
                : "Resources/Quotes.md"
        default:
            relPath = "Resources/Affirmations.md"
        }

        let entryBlock = VaultLearningParser.formatEntryBlock(
            kind: kind,
            title: cleanTitle,
            snippet: cleanSnippet,
            example: cleanExample,
            tag: cleanTag
        )

        do {
            let url = vaultRoot.appendingPathComponent(relPath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: url.path) {
                let existing = try String(contentsOf: url, encoding: .utf8)
                let separator = existing.hasSuffix("\n") ? "\n" : "\n\n"
                let updated = existing + separator + entryBlock + "\n"
                try updated.write(to: url, atomically: true, encoding: .utf8)
            } else {
                let content = VaultLearningParser.formatNewNote(kind: kind, entryBlock: entryBlock)
                try content.write(to: url, atomically: true, encoding: .utf8)
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }

        let cardTitle: String = switch kind {
        case .vocab: cleanTitle.isEmpty ? "Vocabulary" : cleanTitle
        case .quote: cleanTitle.isEmpty ? "Saved Quote" : cleanTitle
        case .affirmation: cleanTitle.isEmpty ? "Personal Affirmation" : cleanTitle
        default: cleanTitle.isEmpty ? kind.rawValue : cleanTitle
        }

        let newCard = LearningCard(
            id: "\(relPath)#local-\(UUID().uuidString)",
            title: cardTitle,
            kind: kind,
            snippet: cleanSnippet,
            example: cleanExample.isEmpty ? nil : cleanExample,
            tag: cleanTag.isEmpty ? nil : cleanTag,
            sourcePath: relPath,
            maturity: nil
        )
        cards.insert(newCard, at: 0)
        currentIndex = 0
        updateCache {
            $0.cards = self.cards
            $0.pinnedIndex = 0
        }
    }

    private func updateCache(sync: Bool = false, _ edit: (inout MacLearningSnapshot) -> Void) {
        do {
            showProgress(try sharedStore.update(edit))
        } catch {
            lastError = error.localizedDescription
            return
        }
        guard sync else { return }
        let store = sharedStore, root = vaultRoot
        progressTask = Task.detached(priority: .utility) { [weak self] in
            let result = Result { try LearningProgressSync.run(at: root, load: store.load, update: store.update) }
            await MainActor.run {
                switch result {
                // Not the result itself: a change can be newer.
                case .success: self?.showProgress(store.load())
                case let .failure(error): self?.lastError = error.localizedDescription
                }
            }
        }
    }

    private func showProgress(_ snap: MacLearningSnapshot) {
        favoriteIDs = snap.favoriteIDs
        masteredIDs = snap.masteredIDs
        cardReviews = snap.cardReviews
    }
}
