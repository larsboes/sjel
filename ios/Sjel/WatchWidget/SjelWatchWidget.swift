import SleepCore
import SwiftUI
import WidgetKit

private struct WatchWidgetSnapshot: Sendable {
    let modeTitle: String
    let isPlaying: Bool
    let wakeTarget: Date?
    let windowEnd: Date?

    static func load() -> WatchWidgetSnapshot {
        let defaults = UserDefaults(suiteName: "group.io.github.larsboes.sjel") ?? .standard
        let title = defaults.string(forKey: "watch.soundscapeModeTitle") ?? "Soundscape"
        let playing = defaults.bool(forKey: "watch.soundscapePlaying")
        let wake = defaults.object(forKey: "watch.wakeTarget") as? Date
        let end = defaults.object(forKey: "watch.windowEnd") as? Date
        return WatchWidgetSnapshot(modeTitle: title, isPlaying: playing, wakeTarget: wake, windowEnd: end)
    }
}

private struct WatchWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WatchWidgetSnapshot
}

private struct WatchWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> WatchWidgetEntry {
        WatchWidgetEntry(date: Date(), snapshot: WatchWidgetSnapshot(modeTitle: "Focus", isPlaying: true, wakeTarget: nil, windowEnd: nil))
    }

    func getSnapshot(in context: Context, completion: @escaping (WatchWidgetEntry) -> Void) {
        completion(WatchWidgetEntry(date: Date(), snapshot: WatchWidgetSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchWidgetEntry>) -> Void) {
        let now = Date()
        let snapshot = WatchWidgetSnapshot.load()
        let entry = WatchWidgetEntry(date: now, snapshot: snapshot)
        let isActive = snapshot.isPlaying || (snapshot.wakeTarget.map { $0 > now } ?? false)
        let refreshMinutes = isActive ? 30 : 60
        let next = Calendar.current.date(byAdding: .minute, value: refreshMinutes, to: now)
            ?? now.addingTimeInterval(Double(refreshMinutes) * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

private struct SjelWatchWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WatchWidgetEntry

    private let nightAccent = Color(red: 0.62, green: 0.58, blue: 1.0)

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: entry.snapshot.wakeTarget != nil ? "moon.stars.fill" : "waveform")
                        .font(.title3.weight(.semibold))
                        .widgetAccentable()
                }
            case .accessoryInline:
                if let wake = entry.snapshot.wakeTarget, wake > entry.date {
                    Label("Wake \(wake.formatted(date: .omitted, time: .shortened))", systemImage: "moon.stars.fill")
                } else {
                    Label(entry.snapshot.modeTitle, systemImage: "waveform")
                }
            case .accessoryCorner:
                Image(systemName: entry.snapshot.wakeTarget != nil ? "moon.stars.fill" : "waveform")
                    .font(.title3.weight(.semibold))
                    .widgetAccentable()
                    .widgetLabel {
                        if let wake = entry.snapshot.wakeTarget, wake > entry.date {
                            Text(wake.formatted(date: .omitted, time: .shortened))
                        } else {
                            Text(entry.snapshot.modeTitle)
                        }
                    }
            default:
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Image(systemName: entry.snapshot.wakeTarget != nil ? "moon.stars.fill" : "waveform")
                            .foregroundStyle(nightAccent)
                            .widgetAccentable()
                        Text(entry.snapshot.wakeTarget != nil ? "Sleep Alarm" : entry.snapshot.modeTitle)
                            .font(.headline)
                            .lineLimit(1)
                    }
                    if let wake = entry.snapshot.wakeTarget, wake > entry.date {
                        Text("Aiming \(wake.formatted(date: .omitted, time: .shortened))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if let end = entry.snapshot.windowEnd {
                            Text("Latest \(end.formatted(date: .omitted, time: .shortened))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(entry.snapshot.isPlaying ? "Playing on iPhone" : "Tap to control")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

@main
struct SjelWatchWidgetBundle: WidgetBundle {
    var body: some Widget {
        SjelWatchStatusWidget()
    }
}

struct SjelWatchStatusWidget: Widget {
    let kind = "io.github.larsboes.sjel.watch.widget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: WatchWidgetProvider()) { entry in
            SjelWatchWidgetView(entry: entry)
        }
        .configurationDisplayName("Sjel Soundscape & Sleep")
        .description("See your active Soundscape mode or tonight's wake window on your Watch face and Smart Stack.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}
