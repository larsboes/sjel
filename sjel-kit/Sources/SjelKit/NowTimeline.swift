import Foundation

/// What the iPhone itself knows for the widgets Now and Needs You: booked legs and sleep. The homelab's part is the saved `TodayFeed`.
/// The app writes it to the App Group. The widgets read it without the app.
public struct NowInput: Codable, Sendable, Equatable {
    public static let fileName = "widget-now.json"

    public var journeys: [TodayBoard.Journey]
    /// False until the app has read the trips once. Then no journey does not mean a free day.
    public var knowsTrips: Bool
    /// The sleep facts count only on the day that they were saved.
    public var rest: MomentContext.Rest?
    public var restDay: Date?
    /// Nil in a file of an older app, which means the defaults.
    public var preferences: SjelPreferences?

    public init(journeys: [TodayBoard.Journey] = [], knowsTrips: Bool = false, rest: MomentContext.Rest? = nil, restDay: Date? = nil,
                preferences: SjelPreferences? = nil) {
        (self.journeys, self.knowsTrips, self.rest, self.restDay, self.preferences) = (journeys, knowsTrips, rest, restDay, preferences)
    }

    public static func load(customDirectory: URL? = nil) -> NowInput {
        SjelWidgetStore.load(Self.self, fileName: fileName, fallback: NowInput(), customDirectory: customDirectory)
    }

    /// Reloads the widgets only when something changed.
    public func save(customDirectory: URL? = nil) {
        SjelWidgetStore.save(self, fileName: Self.fileName, widgetKinds: SjelWidgetStore.nowWidgetKinds, customDirectory: customDirectory)
    }
}

/// What the widgets Now and Needs You show from one time on, by the rules of `TodayBoard`.
public struct NowMoment: Sendable, Equatable {
    /// One later thing with a time.
    public struct Following: Sendable, Equatable {
        public var title, symbol: String
        public var start: Date
        public init(title: String, symbol: String, start: Date) { (self.title, self.symbol, self.start) = (title, symbol, start) }
    }

    /// Homelab health summarised from `TodayFeed`. Off machines are intentional, never an alert.
    public struct HomelabStatus: Sendable, Equatable {
        public var summary: String
        public var detail: String?
        public var problemCount: Int
        public var isUnknown: Bool
        public init(summary: String, detail: String? = nil, problemCount: Int = 0, isUnknown: Bool = false) {
            (self.summary, self.detail, self.problemCount, self.isUnknown) = (summary, detail, problemCount, isUnknown)
        }
    }

    public var date: Date
    /// What kind of thing leads, for a place that must not show titles, such as the Lock Screen.
    public var kind: String
    public var title: String
    public var detail: String?
    public var symbol: String
    /// The start of what leads. The widget counts down to it once it is near.
    public var start: Date?
    public var route: SjelRoute
    /// The titles come from the calendar, the tasks or the decisions.
    public var isPrivate: Bool
    /// Something is missing, so the lead is not a free day.
    public var isUnknown: Bool
    /// What comes after the lead within a day, in order.
    public var following: [Following]
    /// Tasks overdue or due today, for the medium Day widget.
    public var dueTasks: [String] = []
    public var dueTasksCount: Int = 0
    public var needs: [TodayBoard.Need]
    public var needsCount: Int
    /// Nil when the needs are known, else why not.
    public var needsProblem: String?
    public var homelab: HomelabStatus = .init(summary: "Unknown", isUnknown: true)
    /// When the homelab answered, once that is long ago.
    public var savedAt: Date?

    /// A start within this time gets a countdown.
    public static let countdown: TimeInterval = 90 * 60
    public var countsDown: Bool { start.map { $0 > date && $0.timeIntervalSince(date) <= Self.countdown } ?? false }
}

extension NowMoment {
    /// Invented, for the widget gallery.
    public static func sample(now: Date = .now) -> NowMoment {
        func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
        return NowMoment(date: now, kind: Moment.Kind.event.caption, title: "Lunch with Kim", symbol: Moment.Kind.event.symbol, start: at(42), route: .calendar,
                         isPrivate: true, isUnknown: false, following: [
                            .init(title: "Swimming", symbol: "calendar", start: at(260)), .init(title: "Film night", symbol: "calendar", start: at(380)),
                         ], dueTasks: ["Send invoice"], dueTasksCount: 1,
                         needs: [.init(id: "sample", kind: .job, title: "Backup failed", detail: "", urgent: false)], needsCount: 2,
                         homelab: .init(summary: "All well", detail: "2 nodes on"))
    }
}

public enum NowTimeline {
    /// iOS decides when a widget loads, often only once or twice an hour. A younger answer counts as current.
    public static let currentFor: TimeInterval = 3 * 3600
    /// The widget asks iOS for a new timeline after this time.
    public static let reloadAfter: TimeInterval = 30 * 60
    /// The widgets share one answer, so the second one does not ask again.
    public static let sharedFor: TimeInterval = 5 * 60
    private static let day: TimeInterval = 86_400
    private static let maxEntries = 40

    /// One entry now, and one at each time when the widget must say something else.
    public static func moments(_ input: NowInput, events device: [TodayFeed.Event]? = nil, feed: TodayFeed?, problem: HomelabFailure? = nil, hasServer: Bool = true,
                               now: Date = .now, calendar: Calendar = .current) -> [NowMoment] {
        let events = device ?? feed?.calendar.items ?? [], preferences = input.preferences ?? SjelPreferences()
        var changes = events.flatMap { [$0.start.addingTimeInterval(-NowMoment.countdown), $0.start.addingTimeInterval(1), $0.end] }
        changes += input.journeys.flatMap {
            [$0.departs.addingTimeInterval(-12 * 3600), $0.departs.addingTimeInterval(-Double(preferences.departureLeadMinutes) * 60),
             $0.departs.addingTimeInterval(1), $0.arrives]
        }
        if let feed { changes.append(feed.savedAt.addingTimeInterval(currentFor + 1)) }
        // The evening, midnight and the morning change what leads.
        for hour in [0, 4, preferences.eveningHour, preferences.windDownHour] {
            if let next = calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: 0, second: 0), matchingPolicy: .nextTime) { changes.append(next) }
        }
        let dates = Set(changes.filter { $0 > now && $0 <= now.addingTimeInterval(day) }).sorted().prefix(maxEntries - 1)
        return ([now] + dates).map { moment(input, events: device, feed: feed, problem: problem, hasServer: hasServer, at: $0, calendar: calendar) }
    }

    static func moment(_ input: NowInput, events device: [TodayFeed.Event]?, feed: TodayFeed?, problem: HomelabFailure?, hasServer: Bool, at now: Date, calendar: Calendar) -> NowMoment {
        let journeys = input.journeys.filter { $0.arrives > now }
        let next = journeys.first { $0.departs > now }, current = journeys.first { $0.departs <= now }
        let context = MomentContext(
            now: now, calendar: calendar, place: .away,
            nextDeparture: next.map { .init(title: "\($0.origin) → \($0.destination)", start: $0.departs, detail: $0.code) },
            tripUnderWay: current.map { .init(title: "\($0.origin) → \($0.destination)", arrives: $0.arrives, detail: $0.code) },
            rest: input.restDay.map { calendar.isDate($0, inSameDayAs: now) } == true ? input.rest : nil,
            preferences: input.preferences ?? SjelPreferences()
        )
        // A failed request matters only when no answer is saved. An old one shows its age.
        let board = TodayBoard(context: context, journeys: journeys, events: device, knowsTrips: input.knowsTrips, feed: feed, problem: feed == nil ? problem : nil,
                               hasServer: hasServer, currentFor: currentFor)
        let lead = board.lead, kind = lead.moment?.kind
        var result = NowMoment(date: now, kind: "Today", title: lead.title, detail: lead.detail, symbol: lead.isUnknown ? "questionmark.circle" : "checkmark.circle",
                               route: .today, isPrivate: false, isUnknown: lead.isUnknown, following: [], needs: board.needs, needsCount: board.needsCount)
        if let kind {
            result.kind = kind.caption
            result.symbol = kind.symbol
            result.route = lead.moment?.route ?? .today
        }
        // The words of the composer hold the minutes of one time. The widget counts by itself, so it gets the times.
        switch kind {
        case .departure:
            (result.title, result.detail, result.start) = (context.nextDeparture?.title ?? lead.title, next?.code, next?.departs)
        case .trip:
            result.detail = current.map { "\($0.destination) · \($0.code)" }
        case .event:
            (result.detail, result.isPrivate) = (nil, true)
            result.start = board.allEvents.first { !$0.allDay && $0.start >= now }?.start
        case .decisions, .tasks: result.isPrivate = true
        default: break
        }
        if lead.journey != nil { (result.kind, result.symbol, result.route) = ("Next trip", "tram.fill", .transit) }

        let later = journeys.filter { $0.departs > now && $0.departs != result.start }
            .map { NowMoment.Following(title: "\($0.origin) → \($0.destination)", symbol: "tram.fill", start: $0.departs) }
        let events = board.events.filter { !$0.allDay && $0.start > now }.map { NowMoment.Following(title: $0.title, symbol: "calendar", start: $0.start) }
        result.following = (later + events).filter { $0.start.timeIntervalSince(now) <= day }.sorted { $0.start < $1.start }
        let due = board.tasks.filter { $0.due == .overdue || $0.due == .today }
        result.dueTasks = due.prefix(2).map(\.task.title)
        result.dueTasksCount = due.count
        result.homelab = homelabStatus(feed: feed, problem: problem, hasServer: hasServer)
        if case .unknown(let why) = board.needsTrust { result.needsProblem = why }
        if let feed, now.timeIntervalSince(feed.savedAt) > currentFor { result.savedAt = feed.savedAt }
        return result
    }

    static func homelabStatus(feed: TodayFeed?, problem: HomelabFailure?, hasServer: Bool) -> NowMoment.HomelabStatus {
        guard hasServer else { return .init(summary: "Not set up", isUnknown: true) }
        guard let feed else {
            return .init(summary: "Unknown", detail: problem?.localizedDescription, isUnknown: true)
        }
        var problems: [String] = []
        let failedJobs = (feed.jobs.items ?? []).count
        if failedJobs > 0 { problems.append(failedJobs == 1 ? "1 failed job" : "\(failedJobs) failed jobs") }
        if let failedServices = feed.services.failed, failedServices > 0 {
            problems.append(failedServices == 1 ? "1 service failed" : "\(failedServices) services failed")
        }
        let nodes = feed.nodes.items ?? []
        if let hot = nodes.first(where: \.hot) {
            problems.append("\(hot.name) hot")
        } else if let blocked = nodes.first(where: { $0.blocked != nil }) {
            problems.append("\(blocked.name) blocked")
        }
        let oldBackups = feed.services.backups.filter(\.old).count
        if oldBackups > 0 { problems.append(oldBackups == 1 ? "1 old backup" : "\(oldBackups) old backups") }
        if let first = problems.first {
            return .init(summary: first, detail: problems.count > 1 ? problems.dropFirst().joined(separator: " · ") : nil, problemCount: problems.count)
        }
        guard feed.nodes.items != nil || feed.services.state == .ok || feed.jobs.items != nil else {
            return .init(summary: "Unknown", isUnknown: true)
        }
        let onCount = nodes.filter { $0.state == "on" }.count
        return .init(summary: "All well", detail: onCount > 0 ? "\(onCount) \(onCount == 1 ? "node" : "nodes") on" : nil)
    }

    /// Loads the homelab's part unless a widget or the app did so just now, and works out the entries.
    public static func load(store: SavedAnswer<TodayFeed>?, input: NowInput = .load(), events: [TodayFeed.Event]? = nil, now: Date = .now) async -> [NowMoment] {
        var feed = await store?.saved(), problem: HomelabFailure?
        if let store, now.timeIntervalSince(feed?.savedAt ?? .distantPast) > sharedFor {
            do throws(HomelabFailure) { feed = try await store.refresh() } catch {
                problem = error
                // Lost access deletes the copy.
                feed = await store.saved()
            }
        }
        return moments(input, events: events, feed: feed, problem: problem, hasServer: store != nil, now: now)
    }
}
