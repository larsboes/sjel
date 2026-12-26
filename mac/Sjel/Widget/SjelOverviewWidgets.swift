import SjelKit
import SwiftUI
import WidgetKit

// MARK: - Today Overview Widget

struct SjelTodayWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: SjelTodaySnapshot
}

struct SjelTodayWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> SjelTodayWidgetEntry {
        SjelTodayWidgetEntry(
            date: Date(),
            snapshot: SjelTodaySnapshot(
                items: [
                    .init(id: "event", title: "Standup · 10:00", detail: "Studio", symbol: "calendar", isLead: true),
                    .init(id: "tasks", title: "3 tasks open", detail: "Review PRs", symbol: "checklist")
                ],
                openTasksCount: 3,
                decisionsCount: 1
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (SjelTodayWidgetEntry) -> Void) {
        completion(SjelTodayWidgetEntry(date: Date(), snapshot: SjelTodaySnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<SjelTodayWidgetEntry>) -> Void) {
        let now = Date()
        let entry = SjelTodayWidgetEntry(date: now, snapshot: SjelTodaySnapshot.load())
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct SjelTodayWidget: Widget {
    let kind: String = SjelWidgetStore.todayWidgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SjelTodayWidgetProvider()) { entry in
            SjelTodayWidgetView(snapshot: entry.snapshot, date: entry.date)
        }
        .configurationDisplayName("Today Overview")
        .description("See what is next, open tasks, and items that need a decision.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct SjelHomelabWidgetEntry: TimelineEntry {
    let moment: NowMoment
    var date: Date { moment.date }
}

struct SjelHomelabWidgetProvider: TimelineProvider {
    private static let server = (Bundle.main.object(forInfoDictionaryKey: "SjelWebURL") as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
    private static var store: SavedAnswer<TodayFeed>? {
        server.map { SavedAnswer(server: $0, file: SjelWidgetStore.fileURL(fileName: "Today/\($0.host() ?? "app")-\($0.port ?? 443).json")) }
    }

    func placeholder(in context: Context) -> SjelHomelabWidgetEntry { SjelHomelabWidgetEntry(moment: .sample()) }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (SjelHomelabWidgetEntry) -> Void) {
        guard !context.isPreview else { return completion(SjelHomelabWidgetEntry(moment: .sample())) }
        Task {
            let feed = await Self.store?.saved()
            completion(SjelHomelabWidgetEntry(moment: NowTimeline.moments(NowInput(), feed: feed, hasServer: Self.server != nil)[0]))
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<SjelHomelabWidgetEntry>) -> Void) {
        Task {
            let moments = await NowTimeline.load(store: Self.store, input: NowInput())
            completion(Timeline(entries: moments.map(SjelHomelabWidgetEntry.init), policy: .after(.now.addingTimeInterval(NowTimeline.reloadAfter))))
        }
    }
}

struct SjelHomelabWidget: Widget {
    let kind: String = SjelWidgetStore.homelabWidgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SjelHomelabWidgetProvider()) { HomelabWidgetView($0.moment) }
            .configurationDisplayName("Homelab")
            .description("All well, or the one thing that needs attention.")
            .supportedFamilies([.systemSmall])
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
        let entry = SjelSleepWidgetEntry(date: now, snapshot: SjelSleepSnapshot.load())
        let next = Calendar.current.date(byAdding: .minute, value: 30, to: now) ?? now.addingTimeInterval(1800)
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
        .description("Track last night's sleep, 7-day rhythm, readiness, and active Sleep Night.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - Next Trip / Commute Widget

struct SjelTripWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: SjelTripSnapshot
}

struct SjelTripWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> SjelTripWidgetEntry {
        SjelTripWidgetEntry(
            date: Date(),
            snapshot: SjelTripSnapshot(
                code: "ICE 542",
                origin: "Hamburg Hbf",
                destination: "Berlin Hbf",
                departs: Date().addingTimeInterval(2400),
                platform: "4",
                delayMin: 0
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (SjelTripWidgetEntry) -> Void) {
        completion(SjelTripWidgetEntry(date: Date(), snapshot: SjelTripSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<SjelTripWidgetEntry>) -> Void) {
        let now = Date()
        let entry = SjelTripWidgetEntry(date: now, snapshot: SjelTripSnapshot.load())
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct SjelTripWidget: Widget {
    let kind: String = SjelWidgetStore.tripWidgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SjelTripWidgetProvider()) { entry in
            SjelTripWidgetView(snapshot: entry.snapshot, date: entry.date)
        }
        .configurationDisplayName("Next Trip & Commute")
        .description("Countdown to your next booked leg, platform, delay status, or recommended commute.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
