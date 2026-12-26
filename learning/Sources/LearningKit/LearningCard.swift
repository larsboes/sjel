import Foundation
import SwiftUI

public struct LearningCard: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case vocab = "Vocab"
        case affirmation = "Affirmation"
        case quote = "Quote"
        case concept = "Concept"
        case claim = "Claim"
        case learning = "Learning"

        public var systemImage: String {
            switch self {
            case .vocab: return "text.book.closed.fill"
            case .affirmation: return "sparkles"
            case .quote: return "quote.opening"
            case .concept: return "lightbulb.fill"
            case .claim: return "checkmark.seal.fill"
            case .learning: return "book.pages.fill"
            }
        }

        public var accentColor: Color {
            switch self {
            case .vocab: return Color(red: 0.44, green: 0.86, blue: 0.94)
            case .affirmation: return Color(red: 0.85, green: 0.68, blue: 0.96)
            case .quote: return Color(red: 0.94, green: 0.68, blue: 0.62)
            case .concept: return Color(red: 0.95, green: 0.78, blue: 0.42)
            case .claim: return Color(red: 0.55, green: 0.84, blue: 0.74)
            case .learning: return Color(red: 0.58, green: 0.74, blue: 0.98)
            }
        }
    }

    public let id: String
    public let title: String
    public let kind: Kind
    public let snippet: String
    public let example: String?
    public let tag: String?
    public let sourcePath: String?
    public let maturity: String?

    public init(
        id: String,
        title: String,
        kind: Kind,
        snippet: String,
        example: String? = nil,
        tag: String? = nil,
        sourcePath: String? = nil,
        maturity: String? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.snippet = snippet
        self.example = example
        self.tag = tag
        self.sourcePath = sourcePath
        self.maturity = maturity
    }
}

public enum LearningDefaults {
    public static let starterVocab: [LearningCard] = [
        LearningCard(
            id: "starter-vocab-1",
            title: "Sonder",
            kind: .vocab,
            snippet: "The realization that each random passerby is living a life as vivid and complex as your own.",
            example: "Sitting in the train watching strangers rush past brings a quiet wave of sonder.",
            tag: "English"
        ),
        LearningCard(
            id: "starter-vocab-2",
            title: "Equanimity",
            kind: .vocab,
            snippet: "Mental calmness, composure, and evenness of temper, especially in a difficult situation.",
            example: "She handled the sudden schedule change with remarkable equanimity.",
            tag: "English"
        )
    ]

    public static let starterAffirmations: [LearningCard] = [
        LearningCard(
            id: "starter-aff-1",
            title: "Notice without judging",
            kind: .affirmation,
            snippet: "You don't have to fix every feeling immediately. Naming what is present creates space around it."
        ),
        LearningCard(
            id: "starter-aff-2",
            title: "Small steady steps",
            kind: .affirmation,
            snippet: "One honest step today matters more than a perfect plan for next month."
        ),
        LearningCard(
            id: "starter-aff-3",
            title: "Loving kindness",
            kind: .affirmation,
            snippet: "May I meet what arises today with patience, clarity, and steadiness."
        ),
        LearningCard(
            id: "starter-quote-1",
            title: "Clarity through writing",
            kind: .quote,
            snippet: "Writing things down turns vague tension into something concrete you can look at and work with."
        )
    ]

    public static let starterCards: [LearningCard] = starterVocab + starterAffirmations
}

public enum ReviewCardRating: String, CaseIterable, Identifiable, Sendable {
    case again = "Again"
    case good = "Good"
    case easy = "Easy"

    public var id: String { rawValue }
}

public struct CardReviewState: Codable, Equatable, Sendable {
    public var box: Int
    public var lastReviewedAt: Date
    public var nextReviewAt: Date

    public init(box: Int, lastReviewedAt: Date, nextReviewAt: Date) {
        self.box = box
        self.lastReviewedAt = lastReviewedAt
        self.nextReviewAt = nextReviewAt
    }

    public static func updated(from current: CardReviewState?, rating: ReviewCardRating, now: Date = Date()) -> CardReviewState {
        let prevBox = current?.box ?? 0
        let nextBox: Int
        let interval: TimeInterval
        switch rating {
        case .again:
            nextBox = 0
            interval = 600
        case .good:
            nextBox = min(prevBox + 1, 5)
            let days: Double = switch nextBox {
            case 1: 1
            case 2: 3
            case 3: 7
            case 4: 14
            default: 30
            }
            interval = days * 86_400
        case .easy:
            nextBox = min(max(prevBox + 2, 2), 5)
            let days: Double = switch nextBox {
            case 2: 3
            case 3: 7
            case 4: 14
            default: 30
            }
            interval = days * 86_400
        }
        return CardReviewState(
            box: nextBox,
            lastReviewedAt: now,
            nextReviewAt: now.addingTimeInterval(interval)
        )
    }
}

/// Shared deck filter for Mac and iOS learning card browsers.
public enum LearningCardFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case vocab = "Vocab"
    case affirmations = "Affirmations"
    case quotes = "Quotes"
    case knowledge = "Knowledge"
    case saved = "Saved"

    public var id: String { rawValue }

    /// Compact label suited for narrow segmented controls (e.g., menu bar popover).
    public var shortTitle: String {
        switch self {
        case .affirmations: return "Affirm"
        default: return rawValue
        }
    }

    public var systemImage: String {
        switch self {
        case .all: return "square.stack.3d.up.fill"
        case .vocab: return "text.book.closed.fill"
        case .affirmations: return "sparkles"
        case .quotes: return "quote.opening"
        case .knowledge: return "lightbulb.fill"
        case .saved: return "heart.fill"
        }
    }

    /// Standard category filters without the favorites-only bucket.
    public static let categoryCases: [LearningCardFilter] = [.all, .vocab, .affirmations, .quotes, .knowledge]

    public func matches(_ card: LearningCard, isFavorite: Bool = false) -> Bool {
        switch self {
        case .all: return true
        case .vocab: return card.kind == .vocab
        case .affirmations: return card.kind == .affirmation
        case .quotes: return card.kind == .quote
        case .knowledge: return card.kind == .concept || card.kind == .claim || card.kind == .learning
        case .saved: return isFavorite
        }
    }

    public func filter(_ cards: [LearningCard], favorites: Set<String> = []) -> [LearningCard] {
        cards.filter { matches($0, isFavorite: favorites.contains($0.id)) }
    }
}
