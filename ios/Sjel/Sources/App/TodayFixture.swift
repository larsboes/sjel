import Foundation
import SjelKit

/// The time that Today draws for. A UI test can move it to a chosen hour.
enum TodayClock {
    static func now(_ date: Date = .now) -> Date {
        #if DEBUG
        TodayFixture.fixed ?? date
        #else
        date
        #endif
    }

    /// For the backdrop.
    static var hour: Int { Calendar.current.component(.hour, from: now()) }
}

#if DEBUG
/// Invented days for UI tests and screenshots: `--ui-testing --ui-today <day> --ui-today-at 09:10`.
/// The homelab's answer comes from here, so a test never asks the real one.
enum TodayFixture: String {
    /// `full` is the day of a test that names none.
    case full, empty, travel, offline, stale, newer

    private static let arguments = ProcessInfo.processInfo.arguments
    private static func value(_ name: String) -> String? {
        arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
    }

    static let current: TodayFixture? = arguments.contains("--ui-testing") ? value("--ui-today").flatMap(TodayFixture.init) ?? .full : nil

    /// The time in `--ui-today-at`, today. It stands still, so a countdown is always the same.
    static let fixed: Date? = {
        guard current != nil, let parts = value("--ui-today-at")?.split(separator: ":").compactMap({ Int($0) }), parts.count == 2 else { return nil }
        return Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: .now)
    }()

    @MainActor func model() -> TodayFeedModel {
        let file = URL.temporaryDirectory.appending(path: "today-fixture-\(UUID().uuidString)/today.json")
        let now = TodayClock.now()
        let day = self
        if self == .stale {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Self.encode(feed(at: now.addingTimeInterval(-3 * 3600), day: now)).write(to: file)
        }
        return TodayFeedModel(SavedAnswer<TodayFeed>(server: URL(string: "https://sjel.example")!, file: file) { request in
            guard day != .offline, day != .stale, let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { throw URLError(.notConnectedToInternet) }
            let now = TodayClock.now()
            return (day == .newer ? Data(#"{"schema": 2}"#.utf8) : Self.encode(day.feed(at: now, day: now)), response)
        })
    }

    private static func encode(_ feed: TodayFeed) -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return (try? encoder.encode(feed)) ?? Data()
    }

    private static func time(_ hour: Int, _ minute: Int = 0, of day: Date) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    private static func taskNote(_ title: String, _ project: String) -> String { "Projects/\(project)/Tasks/\(title).md" }

    /// The notes of the invented tasks, by their path in the vault. Their status is the one in the list.
    static let taskNotes = [
        taskNote("Order the seeds", "Garden"): "open", taskNote("Draw the raised beds", "Garden"): "doing",
        taskNote("Oil the kitchen table", "Flat"): "open", taskNote("Compare tents", "Sample Coast"): "open",
    ].mapValues { "---\ntype: task\nstatus: \($0)\n---\n" }

    private static func isoDay(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: TimeZone(identifier: "Europe/Berlin") ?? .current).year().month().day())
    }

    private func feed(at now: Date, day: Date) -> TodayFeed {
        func event(_ title: String, _ from: (Int, Int), _ to: (Int, Int)) -> TodayFeed.Event {
            .init(title: title, start: Self.time(from.0, from.1, of: day), end: Self.time(to.0, to.1, of: day))
        }
        let midnight = Calendar.current.startOfDay(for: day)
        let events: [TodayFeed.Event] = switch self {
        case .empty: []
        case .travel: [event("ICE 100 Alpha – Beta", (10, 16), (12, 46)), event("Harbour walk with Kim", (15, 0), (16, 30)), event("Dinner at the pier", (19, 0), (21, 0))]
        default: [
                .init(title: "Market day", start: midnight, end: midnight.addingTimeInterval(86_400), allDay: true),
                event("Design review", (9, 0), (10, 15)), event("Dentist", (11, 0), (11, 30)),
                event("Lunch with Kim", (12, 30), (13, 30)), event("Swimming", (18, 0), (19, 0)), event("Film night", (20, 0), (22, 30)),
            ]
        }
        let yesterday = Self.isoDay(day.addingTimeInterval(-86_400))
        func task(_ title: String, _ project: String, due: String? = nil, doing: Bool = false) -> TodayFeed.Task {
            var link = URLComponents(string: "obsidian://open")
            link?.queryItems = [.init(name: "vault", value: "Sample"), .init(name: "file", value: Self.taskNote(title, project))]
            return .init(title: title, project: project, url: link?.url, due: due, doing: doing)
        }
        let tasks: [TodayFeed.Task] = self == .empty ? [] : [
            task("Order the seeds", "Garden", due: yesterday),
            task("Draw the raised beds", "Garden", due: Self.isoDay(day), doing: true),
            task("Oil the kitchen table", "Flat"),
            task("Compare tents", "Sample Coast", due: Self.isoDay(day.addingTimeInterval(4 * 86_400))),
        ]
        let quiet = self == .empty || self == .travel
        return TodayFeed(
            savedAt: now, calendar: .init(at: now, items: events, date: Self.isoDay(day)),
            tasks: .init(at: now.addingTimeInterval(-1200), items: tasks, count: self == .empty ? 0 : 14),
            decisions: .init(at: now.addingTimeInterval(-7 * 3600), items: quiet ? [] : [
                .init(id: "a", title: "Update alpha to 2.1", detail: "high · own/app"),
                .init(id: "b", title: "New background item: example-sync", detail: "It runs: example-sync run. If you installed it, confirm it.",
                      answers: [.init(id: "confirm", label: "Confirm", effect: "Records that you installed it.")], evidence: "sample"),
            ], count: quiet ? 0 : 3),
            jobs: .init(at: now, items: quiet ? [] : [.init(id: "1", title: "own/app build", detail: "Exit code 1", endedAt: now.addingTimeInterval(-900))]),
            nodes: .init(at: now, items: [.init(name: "example-node", temperature: 41)]),
            nightly: .init(at: now.addingTimeInterval(-3600), items: self == .full ? ["web"] : [])
        )
    }

    /// The booked legs of the travel day. The other days keep the trip of the fixture vault.
    var legs: [BookedLeg]? {
        guard self == .travel else { return nil }
        let day = TodayClock.now()
        func leg(_ mode: LegMode, _ code: String, _ from: String, _ to: String, _ departs: (Int, Int), _ arrives: (Int, Int), seat: String? = nil) -> BookedLeg {
            BookedLeg(id: code, mode: mode, tripName: "Sample Coast", noteRelativePath: "", code: code, origin: from, destination: to,
                      departs: Self.time(departs.0, departs.1, of: day), arrives: Self.time(arrives.0, arrives.1, of: day), coachSeat: seat)
        }
        return [leg(.train, "ICE 100", "Alpha Hbf", "Beta Hbf", (10, 16), (12, 46), seat: "Coach 7 Seat 42"),
                leg(.train, "RE 7", "Beta Hbf", "Gamma Pier", (13, 8), (13, 56))]
    }

    /// The last nights in hours, the newest first. The empty day has none.
    var nights: [Double]? { self == .full || self == .travel || self == .stale ? [7.2, 6.8, 7.9, 6.1, 7.6, 7.4, 7.7] : nil }
}
#endif
