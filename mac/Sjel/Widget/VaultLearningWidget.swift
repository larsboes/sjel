import AppIntents
import LearningKit
import SwiftUI
import WidgetKit

struct VaultLearningWidgetEntry: TimelineEntry {
    let date: Date
    let card: LearningCard
    let currentIndex: Int
    let totalCount: Int
    let isFavorite: Bool
}

struct VaultLearningWidgetProvider: AppIntentTimelineProvider {
    typealias Intent = LearningWidgetConfigurationIntent
    private let store = MacLearningSharedStore()

    func placeholder(in context: Context) -> VaultLearningWidgetEntry {
        let snap = MacLearningSnapshot()
        let card = snap.currentCard
        return VaultLearningWidgetEntry(
            date: Date(),
            card: card,
            currentIndex: snap.currentIndexClamped,
            totalCount: snap.cards.count,
            isFavorite: snap.favoriteIDs.contains(card.id)
        )
    }

    func snapshot(for configuration: LearningWidgetConfigurationIntent, in context: Context) async -> VaultLearningWidgetEntry {
        let snap = store.load()
        let cards = configuration.deck.widgetDeck(
            from: snap.cards,
            favorites: snap.favoriteIDs,
            fallback: LearningDefaults.starterCards
        )
        let idx = snap.currentIndexClamped % max(1, cards.count)
        let card = cards[idx]
        return VaultLearningWidgetEntry(
            date: Date(),
            card: card,
            currentIndex: idx,
            totalCount: cards.count,
            isFavorite: snap.favoriteIDs.contains(card.id)
        )
    }

    func timeline(for configuration: LearningWidgetConfigurationIntent, in context: Context) async -> Timeline<VaultLearningWidgetEntry> {
        let snap = store.load()
        let cards = configuration.deck.widgetDeck(
            from: snap.cards,
            favorites: snap.favoriteIDs,
            fallback: LearningDefaults.starterCards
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
                isFavorite: snap.favoriteIDs.contains(card.id)
            ))
        }
        let nextRefresh = now.addingTimeInterval(TimeInterval(slots * 4 * 3600))
        return Timeline(entries: entries, policy: .after(nextRefresh))
    }
}

struct VaultLearningWidgetEntryView: View {
    var entry: VaultLearningWidgetEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let card = entry.card
        let accent = card.kind.accentColor

        LearningWidgetCardContent(
            card: card,
            currentIndex: entry.currentIndex,
            totalCount: entry.totalCount,
            family: family
        ) {
            HStack(spacing: 5) {
                Button(intent: MacToggleFavoriteCardIntent(cardID: card.id)) {
                    Image(systemName: entry.isFavorite ? "heart.fill" : "heart")
                        .font(.caption)
                        .foregroundStyle(entry.isFavorite ? Color(red: 0.95, green: 0.45, blue: 0.55) : .white.opacity(0.55))
                }
                .buttonStyle(.plain)

                Button(intent: MacCycleLearningCardIntent(step: -1)) {
                    Image(systemName: "chevron.left.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.60))
                }
                .buttonStyle(.plain)

                Button(intent: MacShuffleLearningCardIntent()) {
                    Image(systemName: "shuffle.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.55))
                }
                .buttonStyle(.plain)

                Button(intent: MacCycleLearningCardIntent(step: 1)) {
                    Image(systemName: "chevron.right.circle.fill")
                        .font(.callout)
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
            }
        }
        .widgetURL(URL(string: "sjel://today"))
        .containerBackground(for: .widget) {
            LearningWidgetBackground(accent: accent)
        }
    }
}

struct VaultLearningWidget: Widget {
    let kind: String = MacLearningSharedStore.widgetKind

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
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}
