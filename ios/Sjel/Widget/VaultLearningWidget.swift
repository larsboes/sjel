import AppIntents
import LearningKit
import SwiftUI
import WidgetKit

struct VaultLearningWidgetEntry: TimelineEntry {
    let date: Date
    let card: VaultLearningCard
    let currentIndex: Int
    let totalCount: Int
    let isFavorite: Bool
}

struct VaultLearningWidgetProvider: AppIntentTimelineProvider {
    typealias Intent = LearningWidgetConfigurationIntent
    private let store = ReflectSharedStore()

    func placeholder(in context: Context) -> VaultLearningWidgetEntry {
        let snap = ReflectSharedSnapshot()
        let card = snap.currentCard
        return VaultLearningWidgetEntry(
            date: Date(),
            card: card,
            currentIndex: snap.currentIndexClamped,
            totalCount: snap.learningCards.count,
            isFavorite: snap.favoriteCardIDs.contains(card.id)
        )
    }

    func snapshot(for configuration: LearningWidgetConfigurationIntent, in context: Context) async -> VaultLearningWidgetEntry {
        let snap = store.load()
        let cards = configuration.deck.widgetDeck(
            from: snap.learningCards,
            favorites: snap.favoriteCardIDs,
            fallback: ReflectDefaults.starterCards
        )
        let idx = snap.currentIndexClamped % max(1, cards.count)
        let card = cards[idx]
        return VaultLearningWidgetEntry(
            date: Date(),
            card: card,
            currentIndex: idx,
            totalCount: cards.count,
            isFavorite: snap.favoriteCardIDs.contains(card.id)
        )
    }

    func timeline(for configuration: LearningWidgetConfigurationIntent, in context: Context) async -> Timeline<VaultLearningWidgetEntry> {
        let snap = store.load()
        let cards = configuration.deck.widgetDeck(
            from: snap.learningCards,
            favorites: snap.favoriteCardIDs,
            fallback: ReflectDefaults.starterCards
        )
        let baseIdx = snap.currentIndexClamped % max(1, cards.count)
        let now = Date()
        var entries: [VaultLearningWidgetEntry] = []
        let slots = min(4, max(1, cards.count))
        for step in 0..<slots {
            let idx = (baseIdx + step) % cards.count
            let card = cards[idx]
            entries.append(VaultLearningWidgetEntry(
                date: now.addingTimeInterval(TimeInterval(step * 4 * 3600)),
                card: card,
                currentIndex: idx,
                totalCount: cards.count,
                isFavorite: snap.favoriteCardIDs.contains(card.id)
            ))
        }
        let nextRefresh = now.addingTimeInterval(TimeInterval(slots * 4 * 3600))
        return Timeline(entries: entries, policy: .after(nextRefresh))
    }
}

struct VaultLearningWidgetEntryView: View {
    var entry: VaultLearningWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isAccessory: Bool {
        family == .accessoryRectangular
    }

    private var controlTint: Color {
        renderingMode == .fullColor ? .white.opacity(0.65) : .secondary
    }

    var body: some View {
        let card = entry.card
        let accent = card.kind.accentColor

        Group {
            if isAccessory {
                accessoryView(card: card)
            } else {
                standardView(card: card, accent: accent)
            }
        }
        .widgetURL(URL(string: "sjel://reflect"))
        .containerBackground(for: .widget) {
            if isAccessory {
                Color.clear
            } else {
                LearningWidgetBackground(accent: accent)
            }
        }
    }

    private func accessoryView(card: VaultLearningCard) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(card.kind.rawValue, systemImage: card.kind.systemImage)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            if card.kind == .vocab {
                Text(card.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(card.snippet)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(card.snippet)
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
            }
        }
    }

    private func standardView(card: VaultLearningCard, accent: Color) -> some View {
        LearningWidgetCardContent(
            card: card,
            currentIndex: entry.currentIndex,
            totalCount: entry.totalCount,
            family: family
        ) {
            HStack(spacing: 5) {
                Button(intent: ToggleFavoriteCardIntent(cardID: card.id)) {
                    Image(systemName: entry.isFavorite ? "heart.fill" : "heart")
                        .font(.caption)
                        .foregroundStyle(entry.isFavorite ? Color(red: 0.95, green: 0.45, blue: 0.55) : controlTint)
                        .widgetAccentable(entry.isFavorite)
                }
                .buttonStyle(.plain)

                Button(intent: CycleLearningCardIntent(step: -1)) {
                    Image(systemName: "chevron.left.circle.fill")
                        .font(.callout)
                        .foregroundStyle(controlTint)
                }
                .buttonStyle(.plain)

                Button(intent: ShuffleLearningCardIntent()) {
                    Image(systemName: "shuffle.circle.fill")
                        .font(.callout)
                        .foregroundStyle(controlTint)
                }
                .buttonStyle(.plain)

                Button(intent: CycleLearningCardIntent(step: 1)) {
                    Image(systemName: "chevron.right.circle.fill")
                        .font(.callout)
                        .foregroundStyle(accent)
                        .widgetAccentable()
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct VaultLearningWidget: Widget {
    let kind: String = "io.github.larsboes.sjel.learning.widget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: LearningWidgetConfigurationIntent.self,
            provider: VaultLearningWidgetProvider()
        ) { entry in
            VaultLearningWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Vocab, Learnings & Affirmations")
        .description("Surface vocabulary flashcards, affirmations, quotes, and concepts from your Obsidian vault.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
    }
}
