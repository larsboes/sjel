import AppIntents
import Foundation
import LearningKit
import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

typealias VaultLearningCard = LearningCard

/// Named semantic palette for Reflect views so RGB literals live in one place.
enum ReflectPalette {
    static let calmTeal = Color(red: 0.56, green: 0.80, blue: 0.82)
    static let chartTeal = Color(red: 0.48, green: 0.86, blue: 0.82)
    static let chartSlate = Color(red: 0.72, green: 0.78, blue: 0.90)
    static let mastered = Color(red: 0.52, green: 0.90, blue: 0.70)
    static let favorite = Color(red: 0.95, green: 0.45, blue: 0.55)
    static let again = Color(red: 0.90, green: 0.52, blue: 0.48)
}

// MARK: - Mood & Check-In Models

enum MoodLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case awesome
    case good
    case okay
    case bad
    case terrible

    var id: String { rawValue }

    var title: String {
        switch self {
        case .awesome: return "Awesome"
        case .good: return "Good"
        case .okay: return "Okay"
        case .bad: return "Bad"
        case .terrible: return "Terrible"
        }
    }

    var score: Int {
        switch self {
        case .awesome: return 5
        case .good: return 4
        case .okay: return 3
        case .bad: return 2
        case .terrible: return 1
        }
    }

    var systemImage: String {
        switch self {
        case .awesome: return "sun.max.fill"
        case .good: return "sun.horizon.fill"
        case .okay: return "cloud.sun.fill"
        case .bad: return "cloud.rain.fill"
        case .terrible: return "cloud.bolt.rain.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .awesome: return Color(red: 0.48, green: 0.86, blue: 0.82)
        case .good: return Color(red: 0.56, green: 0.82, blue: 0.62)
        case .okay: return Color(red: 0.72, green: 0.76, blue: 0.85)
        case .bad: return Color(red: 0.90, green: 0.64, blue: 0.44)
        case .terrible: return Color(red: 0.88, green: 0.45, blue: 0.48)
        }
    }

    var secondaryColor: Color {
        switch self {
        case .awesome: return Color(red: 0.16, green: 0.44, blue: 0.48)
        case .good: return Color(red: 0.18, green: 0.40, blue: 0.34)
        case .okay: return Color(red: 0.22, green: 0.27, blue: 0.38)
        case .bad: return Color(red: 0.42, green: 0.25, blue: 0.18)
        case .terrible: return Color(red: 0.42, green: 0.16, blue: 0.22)
        }
    }

    static func from(label: String) -> MoodLevel? {
        let lower = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "okey" { return .okay }
        return MoodLevel(rawValue: lower)
    }
}

struct MoodEntry: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let date: Date
    let mood: MoodLevel
    let emotions: [String]
    let triggers: [String]
    let note: String

    init(
        id: String = UUID().uuidString,
        date: Date = Date(),
        mood: MoodLevel,
        emotions: [String] = [],
        triggers: [String] = [],
        note: String = ""
    ) {
        self.id = id
        self.date = date
        self.mood = mood
        self.emotions = emotions
        self.triggers = triggers
        self.note = note
    }
}

// MARK: - Vault Learnings, Vocab & Affirmations (backed by LearningKit)

enum ReflectDefaults {
    static let emotions: [String] = [
        "Balanced", "Proud", "Grateful", "Calm", "Energized",
        "Focused", "Worried", "Vulnerable", "Confused", "Stressed",
        "Angry", "Tired"
    ]

    static let triggers: [String] = [
        "Work", "Partner", "Family", "Friends", "Health",
        "Sleep", "Food", "Exercise", "Reading", "Weather"
    ]

    static var starterVocab: [VaultLearningCard] { LearningDefaults.starterVocab }
    static var starterAffirmations: [VaultLearningCard] { LearningDefaults.starterAffirmations }
    static var starterCards: [VaultLearningCard] { LearningDefaults.starterCards }
}

// MARK: - Shared App Group Store

struct ReflectSharedSnapshot: LearningProgressCache, Codable, Equatable, Sendable {
    var recentEntries: [MoodEntry]
    var pendingWidgetEntries: [MoodEntry]
    var learningCards: [VaultLearningCard]
    var pinnedCardIndex: Int
    var favoriteCardIDs: Set<String>
    var masteredCardIDs: Set<String>
    var cardReviews: [String: CardReviewState]
    var pendingProgress: [LearningProgressChange] = []
    var progress: LearningProgressSnapshot {
        get { LearningProgressSnapshot(favoriteIDs: favoriteCardIDs, masteredIDs: masteredCardIDs, cardReviews: cardReviews, updatedAt: updatedAt) }
        set {
            favoriteCardIDs = newValue.favoriteIDs
            masteredCardIDs = newValue.masteredIDs
            cardReviews = newValue.cardReviews
            updatedAt = newValue.updatedAt
        }
    }
    var updatedAt: Date

    init(
        recentEntries: [MoodEntry] = [],
        pendingWidgetEntries: [MoodEntry] = [],
        learningCards: [VaultLearningCard] = ReflectDefaults.starterCards,
        pinnedCardIndex: Int = 0,
        favoriteCardIDs: Set<String> = [],
        masteredCardIDs: Set<String> = [],
        cardReviews: [String: CardReviewState] = [:],
        updatedAt: Date = Date()
    ) {
        self.recentEntries = recentEntries
        self.pendingWidgetEntries = pendingWidgetEntries
        self.learningCards = learningCards.isEmpty ? ReflectDefaults.starterCards : learningCards
        self.pinnedCardIndex = pinnedCardIndex
        self.favoriteCardIDs = favoriteCardIDs
        self.masteredCardIDs = masteredCardIDs
        self.cardReviews = cardReviews
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case pendingProgress
        case recentEntries, pendingWidgetEntries, learningCards, pinnedCardIndex
        case favoriteCardIDs, masteredCardIDs, cardReviews, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.recentEntries = try c.decodeIfPresent([MoodEntry].self, forKey: .recentEntries) ?? []
        self.pendingWidgetEntries = try c.decodeIfPresent([MoodEntry].self, forKey: .pendingWidgetEntries) ?? []
        let cards = try c.decodeIfPresent([VaultLearningCard].self, forKey: .learningCards) ?? []
        self.learningCards = cards.isEmpty ? ReflectDefaults.starterCards : cards
        self.pinnedCardIndex = try c.decodeIfPresent(Int.self, forKey: .pinnedCardIndex) ?? 0
        self.favoriteCardIDs = try c.decodeIfPresent(Set<String>.self, forKey: .favoriteCardIDs) ?? []
        self.masteredCardIDs = try c.decodeIfPresent(Set<String>.self, forKey: .masteredCardIDs) ?? []
        pendingProgress = try c.decodeIfPresent([LearningProgressChange].self, forKey: .pendingProgress) ?? []
        self.cardReviews = try c.decodeIfPresent([String: CardReviewState].self, forKey: .cardReviews) ?? [:]
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    func isDue(_ card: VaultLearningCard, at now: Date = Date()) -> Bool {
        guard let review = cardReviews[card.id] else { return card.kind == .vocab }
        return review.nextReviewAt <= now
    }

    var currentIndexClamped: Int {
        let cards = learningCards.isEmpty ? ReflectDefaults.starterCards : learningCards
        return ((pinnedCardIndex % cards.count) + cards.count) % cards.count
    }

    var currentCard: VaultLearningCard {
        let cards = learningCards.isEmpty ? ReflectDefaults.starterCards : learningCards
        return cards[currentIndexClamped]
    }

    var latestMoodToday: MoodEntry? {
        let cal = Calendar.current
        return recentEntries
            .filter { cal.isDateInToday($0.date) }
            .sorted { $0.date > $1.date }
            .first
    }
}

struct ReflectSharedStore: Sendable {
    static let appGroupID = AppGroupJSONStore<ReflectSharedSnapshot>.defaultAppGroupID
    private let backing: AppGroupJSONStore<ReflectSharedSnapshot>

    var fileURL: URL { backing.fileURL }

    init(fileURL: URL? = nil) {
        self.backing = AppGroupJSONStore(
            fileName: "reflect-state.json",
            appGroupID: Self.appGroupID,
            fallbackSubfolder: "Reflect",
            widgetKinds: [
                "io.github.larsboes.sjel.mood.widget",
                "io.github.larsboes.sjel.learning.widget"
            ],
            fileURL: fileURL,
            defaultValue: { ReflectSharedSnapshot() }
        )
    }

    func load() -> ReflectSharedSnapshot { backing.load() }
    @discardableResult
    func update(_ edit: (inout ReflectSharedSnapshot) throws -> Void) throws -> ReflectSharedSnapshot {
        try backing.update(edit)
    }
}

// MARK: - Widget App Intents

enum WidgetMoodOption: String, AppEnum, Sendable {
    case awesome, good, okay, bad, terrible

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Mood" }
    static var caseDisplayRepresentations: [WidgetMoodOption: DisplayRepresentation] {
        [
            .awesome: "Awesome",
            .good: "Good",
            .okay: "Okay",
            .bad: "Bad",
            .terrible: "Terrible"
        ]
    }

    var level: MoodLevel {
        MoodLevel(rawValue: rawValue) ?? .okay
    }
}

struct LogMoodFromWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Mood Check-In"
    static let description = IntentDescription("Logs how you feel right now; Sjel syncs it to your Obsidian vault.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Mood")
    var mood: WidgetMoodOption

    init() { self.mood = .good }
    init(mood: MoodLevel) {
        self.mood = WidgetMoodOption(rawValue: mood.rawValue) ?? .good
    }

    func perform() async throws -> some IntentResult {
        let store = ReflectSharedStore()
        try store.update { snapshot in
            let entry = MoodEntry(mood: mood.level)
            snapshot.recentEntries.insert(entry, at: 0)
            snapshot.pendingWidgetEntries.append(entry)
        }
        return .result()
    }
}

struct CycleLearningCardIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Vault Learning"
    static let description = IntentDescription("Shows the next vocab word, learning, or affirmation from your vault.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Step")
    var step: Int

    init() { self.step = 1 }
    init(step: Int) { self.step = step }

    func perform() async throws -> some IntentResult {
        let store = ReflectSharedStore()
        try store.update { snapshot in
            let count = max(1, snapshot.learningCards.count)
            snapshot.pinnedCardIndex = ((snapshot.pinnedCardIndex + step) % count + count) % count
        }
        return .result()
    }
}

struct ShuffleLearningCardIntent: AppIntent {
    static let title: LocalizedStringResource = "Shuffle Vault Learning"
    static let description = IntentDescription("Picks a random vocab word, learning, or affirmation.")
    static let openAppWhenRun: Bool = false

    init() {}

    func perform() async throws -> some IntentResult {
        let store = ReflectSharedStore()
        try store.update { snapshot in
            let count = snapshot.learningCards.count
            if count > 1 {
                let current = snapshot.currentIndexClamped
                var next = Int.random(in: 0..<count)
                if next == current { next = (current + 1) % count }
                snapshot.pinnedCardIndex = next
            }
        }
        return .result()
    }
}

struct ToggleFavoriteCardIntent: AppIntent {
    static let title: LocalizedStringResource = "Favorite Vault Learning"
    static let description = IntentDescription("Saves or unsaves the current learning card.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Card ID")
    var cardID: String

    init() { self.cardID = "" }
    init(cardID: String) { self.cardID = cardID }

    func perform() async throws -> some IntentResult {
        let store = ReflectSharedStore()
        try store.update { snapshot in
            let id = cardID.isEmpty ? snapshot.currentCard.id : cardID
            snapshot.record(.favorite(id, !snapshot.favoriteCardIDs.contains(id)))
        }
        return .result()
    }
}
