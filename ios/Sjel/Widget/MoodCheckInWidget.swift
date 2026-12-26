import AppIntents
import SwiftUI
import WidgetKit

struct MoodWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: ReflectSharedSnapshot
}

struct MoodWidgetProvider: TimelineProvider {
    private let store = ReflectSharedStore()

    func placeholder(in context: Context) -> MoodWidgetEntry {
        MoodWidgetEntry(date: Date(), snapshot: ReflectSharedSnapshot())
    }

    func getSnapshot(in context: Context, completion: @escaping (MoodWidgetEntry) -> Void) {
        completion(MoodWidgetEntry(date: Date(), snapshot: store.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MoodWidgetEntry>) -> Void) {
        let entry = MoodWidgetEntry(date: Date(), snapshot: store.load())
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }
}

struct MoodWidgetEntryView: View {
    var entry: MoodWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isFullColor: Bool { renderingMode == .fullColor }
    private var primaryColor: Color { isFullColor ? .white : .primary }
    private var secondaryColor: Color { isFullColor ? .white.opacity(0.65) : .secondary }

    private var latestToday: MoodEntry? {
        entry.snapshot.latestMoodToday
    }

    private var accent: Color {
        latestToday?.mood.accentColor ?? Color(red: 0.56, green: 0.80, blue: 0.82)
    }

    private var secondary: Color {
        latestToday?.mood.secondaryColor ?? Color(red: 0.14, green: 0.22, blue: 0.30)
    }

    private var isAccessory: Bool {
        family == .accessoryCircular || family == .accessoryRectangular
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: latestToday?.mood.systemImage ?? "sun.horizon.fill")
                        .font(.title3.weight(.semibold))
                }
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mood Check-In")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let latest = latestToday {
                        Label(latest.mood.title, systemImage: latest.mood.systemImage)
                            .font(.headline)
                    } else {
                        Text("How are you feeling?")
                            .font(.subheadline.weight(.semibold))
                    }
                }
            case .systemSmall:
                smallView
            default:
                mediumView
            }
        }
        .widgetURL(URL(string: "sjel://reflect/checkin"))
        .containerBackground(for: .widget) {
            if isAccessory || !isFullColor {
                Color.clear
            } else {
                ZStack {
                    Color.sjelNight
                    RadialGradient(
                        colors: [accent.opacity(0.28), secondary.opacity(0.24), .clear],
                        center: .top,
                        startRadius: 8,
                        endRadius: 200
                    )
                }
            }
        }
    }

    private var smallView: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [accent.opacity(0.85), secondary.opacity(0.55), .clear], center: .center, startRadius: 4, endRadius: 30))
                    .frame(width: 54, height: 54)
                Image(systemName: latestToday?.mood.systemImage ?? "plus")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(primaryColor)
                    .widgetAccentable()
            }

            Text(latestToday != nil ? "Feeling \(latestToday!.mood.title)" : "How are you\nfeeling now?")
                .font(.caption.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(primaryColor)

            if let latest = latestToday {
                Text(latest.date.formatted(date: .omitted, time: .shortened))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(secondaryColor)
            } else {
                Text("Tap to check in")
                    .font(.caption2)
                    .foregroundStyle(secondaryColor)
            }
        }
    }

    private var mediumView: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("How are you feeling now?")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(primaryColor)
                    if let latest = latestToday {
                        Text("Last: \(latest.mood.title) at \(latest.date.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(accent)
                            .widgetAccentable()
                    } else {
                        Text("Tap a mood to log straight to your vault")
                            .font(.caption2)
                            .foregroundStyle(secondaryColor)
                    }
                }
                Spacer()
                ZStack {
                    Circle()
                        .fill(accent.opacity(0.24))
                        .frame(width: 34, height: 34)
                    Image(systemName: latestToday?.mood.systemImage ?? "sun.horizon.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accent)
                }
                .widgetAccentable()
            }

            HStack(spacing: 6) {
                ForEach(MoodLevel.allCases) { level in
                    let isSelected = latestToday?.mood == level
                    Button(intent: LogMoodFromWidgetIntent(mood: level)) {
                        Text(level.title)
                            .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? level.accentColor.opacity(0.38) : (isFullColor ? Color.white : Color.primary).opacity(0.10),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    isSelected ? level.accentColor : (isFullColor ? Color.white : Color.primary).opacity(0.14),
                                    lineWidth: 1
                                )
                            )
                            .widgetAccentable(isSelected)
                            .foregroundStyle(primaryColor)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct MoodCheckInWidget: Widget {
    let kind: String = "io.github.larsboes.sjel.mood.widget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MoodWidgetProvider()) { entry in
            MoodWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Mood Check-In")
        .description("Log how you feel right now with one tap, synced to your Obsidian vault.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}
