import SoundscapeKit
import SoundscapeUI
import SwiftUI
import WidgetKit

@main
struct SoundscapeWidgetBundle: WidgetBundle {
    var body: some Widget {
        SjelTodayWidget()
        SjelHomelabWidget()
        SjelSleepWidget()
        SjelTripWidget()
        SoundscapeWidget()
        VaultLearningWidget()
        SoundscapeMacToggleControl()
        SoundscapeMacFocusControl()
        SoundscapeMacFlowControl()
    }
}

struct SoundscapeWidget: Widget {
    let kind: String = SoundscapeSharedStore.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SoundscapeWidgetProvider()) { entry in
            SoundscapeWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Soundscape")
        .description("Control your current Soundscape, circadian curve, and recovery.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}
