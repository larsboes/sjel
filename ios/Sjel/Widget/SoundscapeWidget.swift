import SoundscapeKit
import SoundscapeUI
import SwiftUI
import WidgetKit

@main
struct SoundscapeWidgetBundle: WidgetBundle {
    var body: some Widget {
        SjelTodayWidget()
        SjelNeedsWidget()
        SjelHomelabWidget()
        SjelSleepWidget()
        SjelTripWidget()
        SoundscapeWidget()
        MoodCheckInWidget()
        VaultLearningWidget()
        SoundscapeLiveActivity()
        TransitTripLiveActivity()
        SoundscapeToggleControl()
        SoundscapeFocusBlockControl()
        SoundscapeFlowControl()
        SjelMoodCheckInControl()
        SjelCaptureControl()
    }
}

struct SoundscapeWidget: Widget {
    let kind: String = SoundscapeSharedStore.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SjelSoundscapeWidgetProvider()) { entry in
            SoundscapeWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Soundscape")
        .description("Control your Soundscape, circadian curve, and recovery.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

/// The shared Soundscape timeline, plus Smart Stack relevance from the cues the app plans
/// (upcoming legs, bedtime wind-down, active Flow block). Falls back to the shared default.
struct SjelSoundscapeWidgetProvider: TimelineProvider {
    private let base = SoundscapeWidgetProvider()

    func placeholder(in context: Context) -> SoundscapeWidgetEntry {
        base.placeholder(in: context)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (SoundscapeWidgetEntry) -> Void) {
        base.getSnapshot(in: context, completion: completion)
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<SoundscapeWidgetEntry>) -> Void) {
        base.getTimeline(in: context, completion: completion)
    }

    func relevance() async -> WidgetRelevance<Void> {
        let attributes = RelevanceCue.currentWidgetAttributes()
        return attributes.isEmpty ? await base.relevance() : WidgetRelevance(attributes)
    }
}
