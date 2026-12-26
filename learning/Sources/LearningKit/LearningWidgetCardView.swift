import AppIntents
import SwiftUI
import WidgetKit

extension LearningCardFilter: AppEnum {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Learning Deck")
    }

    public static var caseDisplayRepresentations: [LearningCardFilter: DisplayRepresentation] {
        [
            .all: DisplayRepresentation(title: "All Cards", image: .init(systemName: "square.stack.3d.up.fill")),
            .vocab: DisplayRepresentation(title: "Vocabulary", image: .init(systemName: "text.book.closed.fill")),
            .affirmations: DisplayRepresentation(title: "Affirmations", image: .init(systemName: "sparkles")),
            .quotes: DisplayRepresentation(title: "Quotes", image: .init(systemName: "quote.opening")),
            .knowledge: DisplayRepresentation(title: "Concepts & Learnings", image: .init(systemName: "lightbulb.fill")),
            .saved: DisplayRepresentation(title: "Favorites", image: .init(systemName: "heart.fill")),
        ]
    }

    /// Returns cards matching this filter, falling back to the full deck or starter cards if empty.
    public func widgetDeck(from cards: [LearningCard], favorites: Set<String>, fallback: [LearningCard]) -> [LearningCard] {
        let base = cards.isEmpty ? fallback : cards
        let filtered = filter(base, favorites: favorites)
        return filtered.isEmpty ? base : filtered
    }
}

/// Per-instance configuration for `VaultLearningWidget` on iOS and macOS.
public struct LearningWidgetConfigurationIntent: WidgetConfigurationIntent {
    public static var title: LocalizedStringResource { "Learning Deck" }
    public static var description: IntentDescription {
        IntentDescription("Choose which cards from your Obsidian vault appear in this widget.")
    }

    @Parameter(title: "Deck", default: .all)
    public var deck: LearningCardFilter

    public init() {}

    public init(deck: LearningCardFilter) {
        self.deck = deck
    }
}

/// Shared widget card body used by both iOS and macOS `VaultLearningWidget`.
public struct LearningWidgetCardContent<Controls: View>: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    public let card: LearningCard
    public let currentIndex: Int
    public let totalCount: Int
    public let family: WidgetFamily
    private let controls: Controls

    public init(
        card: LearningCard,
        currentIndex: Int,
        totalCount: Int,
        family: WidgetFamily,
        @ViewBuilder controls: () -> Controls
    ) {
        self.card = card
        self.currentIndex = currentIndex
        self.totalCount = totalCount
        self.family = family
        self.controls = controls()
    }

    private var isFullColor: Bool { renderingMode == .fullColor }
    private var primaryColor: Color { isFullColor ? .white : .primary }
    private var secondaryColor: Color { isFullColor ? .white.opacity(0.82) : .secondary }
    private var mutedColor: Color { isFullColor ? .white.opacity(0.55) : .secondary }
    private var isLarge: Bool {
        #if os(macOS)
        return family == .systemLarge || family == .systemExtraLarge
        #else
        return family == .systemLarge
        #endif
    }

    public var body: some View {
        let accent = card.kind.accentColor

        VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 8) {
            HStack(spacing: 6) {
                Label(card.kind.rawValue, systemImage: card.kind.systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(accent.opacity(0.18), in: Capsule())
                    .foregroundStyle(accent)
                    .widgetAccentable()
                    .lineLimit(1)

                if family != .systemSmall, let tag = card.tag, !tag.isEmpty {
                    Text(tag)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(mutedColor)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if family != .systemSmall {
                    controls
                }
            }

            switch card.kind {
            case .vocab:
                Text(card.title)
                    .font(family == .systemSmall ? .system(.subheadline, design: .rounded, weight: .bold) : .system(.title3, design: .rounded, weight: .bold))
                    .foregroundStyle(primaryColor)
                    .lineLimit(2)

                Text(card.snippet)
                    .font(family == .systemSmall ? .caption2 : .caption)
                    .foregroundStyle(secondaryColor)
                    .lineLimit(isLarge ? 5 : (family == .systemMedium ? 2 : 3))

                if isLarge, let example = card.example, !example.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Rectangle()
                            .fill(accent.opacity(0.65))
                            .frame(width: 2)
                            .widgetAccentable()
                        Text(example)
                            .font(.caption2.italic())
                            .foregroundStyle(mutedColor)
                            .lineLimit(3)
                    }
                    .padding(.top, 2)
                }

            case .affirmation:
                Text("“\(card.snippet)”")
                    .font(family == .systemSmall ? .system(.caption, design: .serif) : .system(.subheadline, design: .serif, weight: .medium))
                    .foregroundStyle(primaryColor.opacity(isFullColor ? 0.92 : 1.0))
                    .lineLimit(isLarge ? 7 : 4)

            case .quote:
                Text(card.snippet)
                    .font(family == .systemSmall ? .system(.caption2, design: .serif) : .system(.caption, design: .serif))
                    .italic()
                    .foregroundStyle(primaryColor.opacity(isFullColor ? 0.90 : 1.0))
                    .lineLimit(isLarge ? 7 : (family == .systemMedium ? 3 : 4))

                if family != .systemSmall, card.title != "Saved Quote" {
                    Text("— \(card.title)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accent.opacity(0.85))
                        .widgetAccentable()
                        .lineLimit(1)
                }

            case .concept, .claim, .learning:
                Text(card.title)
                    .font(family == .systemSmall ? .subheadline.weight(.semibold) : .headline)
                    .foregroundStyle(primaryColor)
                    .lineLimit(2)

                Text(card.snippet)
                    .font(family == .systemSmall ? .caption2 : .caption)
                    .foregroundStyle(secondaryColor)
                    .lineLimit(isLarge ? 8 : 3)
            }

            Spacer(minLength: 0)

            if family != .systemSmall {
                HStack {
                    Text(card.sourcePath ?? "Starter deck")
                        .font(.system(size: 10))
                        .foregroundStyle(mutedColor)
                        .lineLimit(1)
                    Spacer()
                    Text("\(currentIndex + 1) / \(max(1, totalCount))")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(mutedColor)
                }
            }
        }
    }
}

/// Shared adaptive widget backdrop respecting Clear / Tinted Liquid Glass rendering modes.
public struct LearningWidgetBackground: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    public let accent: Color

    public init(accent: Color) {
        self.accent = accent
    }

    public var body: some View {
        if renderingMode == .fullColor {
            ZStack {
                Color(red: 0.04, green: 0.05, blue: 0.08)
                RadialGradient(
                    colors: [accent.opacity(0.24), .clear],
                    center: .topTrailing,
                    startRadius: 8,
                    endRadius: 220
                )
            }
        } else {
            Color.clear
        }
    }
}
