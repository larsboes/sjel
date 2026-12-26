import AppIntents
import Foundation
import LearningKit
import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

typealias MacLearningCard = LearningCard
typealias MacLearningDefaults = LearningDefaults

struct MacLearningSnapshot: LearningProgressCache, Codable, Equatable, Sendable {
    var cards: [LearningCard]
    var pinnedIndex: Int
    var favoriteIDs: Set<String>
    var masteredIDs: Set<String>
    var cardReviews: [String: CardReviewState]
    var pendingProgress: [LearningProgressChange] = []
    var progress: LearningProgressSnapshot {
        get { LearningProgressSnapshot(favoriteIDs: favoriteIDs, masteredIDs: masteredIDs, cardReviews: cardReviews, updatedAt: updatedAt) }
        set {
            favoriteIDs = newValue.favoriteIDs
            masteredIDs = newValue.masteredIDs
            cardReviews = newValue.cardReviews
            updatedAt = newValue.updatedAt
        }
    }
    var updatedAt: Date

    init(
        cards: [LearningCard] = LearningDefaults.starterCards,
        pinnedIndex: Int = 0,
        favoriteIDs: Set<String> = [],
        masteredIDs: Set<String> = [],
        cardReviews: [String: CardReviewState] = [:],
        updatedAt: Date = Date()
    ) {
        self.cards = cards.isEmpty ? LearningDefaults.starterCards : cards
        self.pinnedIndex = pinnedIndex
        self.favoriteIDs = favoriteIDs
        self.masteredIDs = masteredIDs
        self.cardReviews = cardReviews
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case pendingProgress
        case cards, pinnedIndex, favoriteIDs, masteredIDs, cardReviews, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedCards = try c.decodeIfPresent([LearningCard].self, forKey: .cards) ?? []
        self.cards = decodedCards.isEmpty ? LearningDefaults.starterCards : decodedCards
        self.pinnedIndex = try c.decodeIfPresent(Int.self, forKey: .pinnedIndex) ?? 0
        self.favoriteIDs = try c.decodeIfPresent(Set<String>.self, forKey: .favoriteIDs) ?? []
        self.masteredIDs = try c.decodeIfPresent(Set<String>.self, forKey: .masteredIDs) ?? []
        pendingProgress = try c.decodeIfPresent([LearningProgressChange].self, forKey: .pendingProgress) ?? []
        self.cardReviews = try c.decodeIfPresent([String: CardReviewState].self, forKey: .cardReviews) ?? [:]
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    var currentIndexClamped: Int {
        let list = cards.isEmpty ? LearningDefaults.starterCards : cards
        return ((pinnedIndex % list.count) + list.count) % list.count
    }

    var currentCard: LearningCard {
        let list = cards.isEmpty ? LearningDefaults.starterCards : cards
        return list[currentIndexClamped]
    }
}

struct MacLearningSharedStore: Sendable {
    static let appGroupID = "52Q4FQ5XN8.io.github.larsboes.sjel"
    static let widgetKind = "io.github.larsboes.sjel.mac.learning.widget"

    let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID) {
            self.fileURL = groupURL.appendingPathComponent("mac-learning-state.json")
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.fileURL = base
                .appendingPathComponent("Sjel", isDirectory: true)
                .appendingPathComponent("mac-learning-state.json")
        }
    }

    func load() -> MacLearningSnapshot {
        (try? LearningStateFile.read(MacLearningSnapshot.self, at: fileURL)) ?? MacLearningSnapshot()
    }

    @discardableResult
    func update(_ edit: (inout MacLearningSnapshot) throws -> Void) throws -> MacLearningSnapshot {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let value = try LearningStateFile.update(at: fileURL, initial: MacLearningSnapshot(), edit)
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: Self.widgetKind)
        #endif
        return value
    }

}

// MARK: - Mac Widget App Intents

struct MacCycleLearningCardIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Vault Learning"
    static let description = IntentDescription("Shows the next vocab word, affirmation, or learning from your vault.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Step")
    var step: Int

    init() { self.step = 1 }
    init(step: Int) { self.step = step }

    func perform() async throws -> some IntentResult {
        let store = MacLearningSharedStore()
        try store.update { snap in
            let count = max(1, snap.cards.count)
            snap.pinnedIndex = ((snap.pinnedIndex + step) % count + count) % count
        }
        return .result()
    }
}

struct MacShuffleLearningCardIntent: AppIntent {
    static let title: LocalizedStringResource = "Shuffle Vault Learning"
    static let description = IntentDescription("Picks a random vocab word, affirmation, or learning.")
    static let openAppWhenRun: Bool = false

    init() {}

    func perform() async throws -> some IntentResult {
        let store = MacLearningSharedStore()
        try store.update { snap in
            let count = snap.cards.count
            if count > 1 {
                let current = snap.currentIndexClamped
                var next = Int.random(in: 0..<count)
                if next == current { next = (current + 1) % count }
                snap.pinnedIndex = next
            }
        }
        return .result()
    }
}

struct MacToggleFavoriteCardIntent: AppIntent {
    static let title: LocalizedStringResource = "Favorite Vault Learning"
    static let description = IntentDescription("Saves or unsaves the current learning card.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Card ID")
    var cardID: String

    init() { self.cardID = "" }
    init(cardID: String) { self.cardID = cardID }

    func perform() async throws -> some IntentResult {
        let store = MacLearningSharedStore()
        try store.update { snap in
            let id = cardID.isEmpty ? snap.currentCard.id : cardID
            snap.record(.favorite(id, !snap.favoriteIDs.contains(id)))
        }
        return .result()
    }
}
