import SjelKit
import SwiftUI
import WidgetKit

// MARK: - Now and Needs You

struct NowWidgetEntry: TimelineEntry {
    let moment: NowMoment
    var date: Date { moment.date }
}

/// Loads the homelab's part of Today itself, so the widget stays fresh without the app. The entries go on from event to event.
struct NowWidgetProvider: TimelineProvider {
    private static let server = (Bundle.main.object(forInfoDictionaryKey: "SjelWebURL") as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }

    func placeholder(in context: Context) -> NowWidgetEntry { NowWidgetEntry(moment: .sample()) }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (NowWidgetEntry) -> Void) {
        guard !context.isPreview else { return completion(NowWidgetEntry(moment: .sample())) }
        Task {
            let feed = await Self.server.map(SavedAnswer<TodayFeed>.shared)?.saved()
            completion(NowWidgetEntry(moment: NowTimeline.moments(.load(), events: await DeviceCalendar.shared.events(), feed: feed, hasServer: Self.server != nil)[0]))
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<NowWidgetEntry>) -> Void) {
        Task {
            let moments = await NowTimeline.load(store: Self.server.map(SavedAnswer<TodayFeed>.shared), events: await DeviceCalendar.shared.events())
            completion(Timeline(entries: moments.map(NowWidgetEntry.init), policy: .after(.now.addingTimeInterval(NowTimeline.reloadAfter))))
        }
    }
}

/// The kind is the one of the older overview, so a widget that is already on the Home Screen changes into this one.
struct SjelTodayWidget: Widget {
    let kind: String = SjelWidgetStore.todayWidgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NowWidgetProvider()) { NowWidgetView($0.moment) }
            .configurationDisplayName("Now")
            .description("The most important thing now, and what follows.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline])
    }
}

struct SjelNeedsWidget: Widget {
    let kind: String = SjelWidgetStore.needsWidgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NowWidgetProvider()) { NeedsWidgetView($0.moment) }
            .configurationDisplayName("Needs You")
            .description("Open decisions and failed nightly checks of your homelab, the most urgent one first.")
            .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryInline])
    }
}

struct SjelHomelabWidget: Widget {
    let kind: String = SjelWidgetStore.homelabWidgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NowWidgetProvider()) { HomelabWidgetView($0.moment) }
            .configurationDisplayName("Homelab")
            .description("All well, or the one thing that needs attention.")
            .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

// MARK: - Sleep & Recovery Widget

struct SjelSleepWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: SjelSleepSnapshot
}

struct SjelSleepWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> SjelSleepWidgetEntry {
        SjelSleepWidgetEntry(
            date: Date(),
            snapshot: SjelSleepSnapshot(
                lastNightHours: 7.6,
                weekAverageHours: 7.4,
                recoveryScore: 86,
                recoveryState: "Peak",
                circadianPhase: "Daylight",
                recentNightHours: [7.2, 6.8, 7.5, 8.0, 7.1, 7.4, 7.6]
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (SjelSleepWidgetEntry) -> Void) {
        completion(SjelSleepWidgetEntry(date: Date(), snapshot: SjelSleepSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<SjelSleepWidgetEntry>) -> Void) {
        let now = Date()
        let snapshot = SjelSleepSnapshot.load()
        let entry = SjelSleepWidgetEntry(date: now, snapshot: snapshot)
        let refreshMinutes = snapshot.isNightActive ? 15 : (snapshot.wakeTarget != nil ? 30 : 60)
        let next = Calendar.current.date(byAdding: .minute, value: refreshMinutes, to: now)
            ?? now.addingTimeInterval(Double(refreshMinutes) * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct SjelSleepWidget: Widget {
    let kind: String = SjelWidgetStore.sleepWidgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SjelSleepWidgetProvider()) { entry in
            SjelSleepWidgetView(snapshot: entry.snapshot, date: entry.date)
        }
        .configurationDisplayName("Sleep & Recovery")
        .description("Track last night's sleep, 7-day trend, readiness, and active Sleep Night.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

// MARK: - Next Trip Widget

struct SjelTripWidgetEntry: TimelineEntry {
    let moment: NextLegSnapshot.Moment
    var date: Date { moment.date }
}

/// Reads only the saved legs. The entries go on from leg to leg, so the widget needs neither the app nor a connection.
struct SjelTripWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> SjelTripWidgetEntry { SjelTripWidgetEntry(moment: .sample) }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (SjelTripWidgetEntry) -> Void) {
        let saved = NextLegSnapshot.load().timeline()[0]
        completion(SjelTripWidgetEntry(moment: context.isPreview && saved.leg == nil ? .sample : saved))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<SjelTripWidgetEntry>) -> Void) {
        // The app reloads the widget when it saves other legs.
        completion(Timeline(entries: NextLegSnapshot.load().timeline().map(SjelTripWidgetEntry.init), policy: .never))
    }
}

struct SjelTripWidget: Widget {
    let kind: String = SjelWidgetStore.tripWidgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SjelTripWidgetProvider()) { entry in
            NextLegWidgetView(entry.moment)
        }
        .configurationDisplayName("Next Leg")
        .description("The next train, flight or ferry of your trip, with the time on the clock there. Works offline.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}
