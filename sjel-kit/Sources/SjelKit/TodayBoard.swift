import Foundation

/// Everything that the iPhone's Today shows, worked out from the native sources and the homelab's `TodayFeed`.
/// Each place has a fixed meaning. One thing shows once: what leads is not repeated below, a booked journey replaces
/// its calendar entry, and a node that the iPhone asked itself replaces the homelab's word about it.
public struct TodayBoard: Sendable, Equatable {
    /// A booked leg, from whichever store the app reads its trips.
    public struct Journey: Codable, Sendable, Equatable {
        public var trip, code, origin, destination: String
        public var departs, arrives: Date
        public init(trip: String, code: String, origin: String, destination: String, departs: Date, arrives: Date) {
            (self.trip, self.code, self.origin, self.destination) = (trip, code, origin, destination)
            (self.departs, self.arrives) = (departs, arrives)
        }

        /// The same journey as a calendar entry: about the same start, and the title names the train, the flight or an end.
        func matches(_ event: TodayFeed.Event) -> Bool {
            func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
            if event.allDay { return plain(event.title) == plain(trip) }
            guard abs(event.start.timeIntervalSince(departs)) <= 20 * 60 else { return false }
            let title = plain(event.title)
            let names = [code] + [origin, destination].compactMap { $0.split(separator: " ").first.map(String.init) }
            return names.map(plain).contains { $0.count >= 3 && title.contains($0) }
        }
    }

    /// What the iPhone knows about the homelab nodes from its own requests (`HomelabStore`).
    public struct Nodes: Sendable, Equatable {
        public var names: [String]
        /// How many of them answered.
        public var answered: Int
        public var attention: MomentContext.Homelab?
        public init(names: [String], answered: Int, attention: MomentContext.Homelab? = nil) {
            (self.names, self.answered, self.attention) = (names, answered, attention)
        }
    }

    /// Whether a place can be trusted now.
    public enum Trust: Sendable, Equatable {
        case current
        /// Known, but measured at this time. Nil when even the time is unknown.
        case old(Date?)
        /// Nobody knows it. The text says why.
        case unknown(String)

        public var isKnown: Bool { if case .unknown = self { false } else { true } }
    }

    public struct Need: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable { case decision, job, nightly }
        public var id: String
        public var kind: Kind
        public var title, detail: String
        public var urgent: Bool
        /// The decision, when the owner can answer it here.
        public var question: TodayFeed.Decision?
        public init(id: String, kind: Kind, title: String, detail: String, urgent: Bool, question: TodayFeed.Decision? = nil) {
            (self.id, self.kind, self.title, self.detail, self.urgent, self.question) = (id, kind, title, detail, urgent, question)
        }
    }

    public struct Task: Sendable, Equatable, Identifiable {
        public enum Due: Sendable, Equatable { case overdue, today, later(Date), none }
        public var task: TodayFeed.Task
        public var due: Due
        public var id: String { task.id }
    }

    /// The top of the screen: the next thing, or why there is none.
    public struct Lead: Sendable, Equatable {
        /// Nil when nothing is next.
        public var moment: Moment?
        /// The next journey, when the rest of the day is unknown. It can be days away.
        public var journey: Journey?
        public var title: String
        public var detail: String?
        /// Something is missing, so the lead must not read as a free day.
        public var isUnknown = false
    }

    /// Why the homelab's data is missing or old. Show it once.
    public struct Notice: Sendable, Equatable {
        public var text: String
        /// Asking again can help.
        public var canRetry: Bool
    }

    public var lead: Lead
    public var notice: Notice?
    /// Today's events that have not ended, for the page of the calendar.
    public var allEvents: [TodayFeed.Event]
    /// The same without the one that leads.
    public var events: [TodayFeed.Event]
    public var eventsTrust: Trust
    /// Urgent decisions, nightly checks, failed jobs, then the other decisions.
    public var needs: [Need]
    public var needsCount: Int
    public var needsTrust: Trust
    public var tasks: [Task]
    public var tasksCount: Int
    public var tasksTrust: Trust
    /// The next journey that does not lead.
    public var journey: Journey?
    /// The trip of the journey that leads, when no other journey follows.
    public var currentTrip: String?
    /// The moment about sleep, when it does not lead.
    public var rest: Moment?
    public var homelab: Homelab

    public struct Homelab: Sendable, Equatable {
        public enum Level: Sendable { case fine, attention, unknown }
        public var level: Level
        public var title: String
        public var detail: String
    }

    /// An answer older than this shows its time.
    public static let currentFor: TimeInterval = 15 * 60
    /// The calendar service and the web app use the days of this zone.
    static let zone = TimeZone(identifier: "Europe/Berlin") ?? .current

    /// - Parameters:
    ///   - context: the moments' input from the native sources. The board adds events, decisions and tasks.
    ///   - journeys: the booked legs in order, without the ones that ended.
    ///   - events: from the calendars of this device. Nil without access, and then the calendar of the homelab counts.
    ///   - knowsTrips: false until the trips were read. Then no journey does not mean a free day.
    ///   - nodes: nil before the first native load.
    ///   - currentFor: an answer older than this is old. A widget loads less often than the app.
    public init(context: MomentContext, journeys: [Journey] = [], events device: [TodayFeed.Event]? = nil, knowsTrips: Bool = true, feed: TodayFeed?, problem: HomelabFailure? = nil,
                hasServer: Bool = true, isStarting: Bool = false, nodes: Nodes? = nil,
                currentFor: TimeInterval = Self.currentFor) {
        let now = context.now
        notice = problem.map { Notice(text: $0.localizedDescription, canRetry: $0 == .unreachable) }
            ?? (hasServer ? nil : Notice(text: "This build has no homelab address.", canRetry: false))
        let why = problem?.short ?? (hasServer ? "Not loaded yet" : "Not set up")

        func trust<Item>(_ source: TodayFeed.Source<Item>?) -> Trust {
            guard let source, source.items != nil else {
                return .unknown(isStarting ? "Loading" : feed == nil || problem != nil ? why : "No data yet")
            }
            let isOld = source.state != .ok || now.timeIntervalSince(feed?.savedAt ?? .distantPast) > currentFor
            return isOld ? .old(source.at) : .current
        }

        // Calendar
        let day = now.formatted(Date.ISO8601FormatStyle(timeZone: Self.zone).year().month().day())
        eventsTrust = device == nil ? trust(feed?.calendar) : .current
        var today: [TodayFeed.Event] = []
        if let device {
            today = device.filter { event in event.end > now && !journeys.contains { $0.matches(event) } }
        } else if eventsTrust.isKnown, feed?.calendar.date == day {
            today = (feed?.calendar.items ?? []).filter { event in event.end > now && !journeys.contains { $0.matches(event) } }
        } else if eventsTrust.isKnown {
            // Yesterday's list says nothing about today.
            eventsTrust = .unknown(problem == nil ? "Not loaded yet" : why)
        }

        // What needs the owner
        let decisions = (feed?.decisions.items ?? []).map {
            Need(id: $0.id, kind: .decision, title: $0.title, detail: $0.detail, urgent: $0.urgent,
                 question: $0.evidence != nil && $0.answers?.isEmpty == false ? $0 : nil)
        }
        let jobs = (feed?.jobs.items ?? []).map { Need(id: $0.id, kind: .job, title: "\($0.title) failed", detail: $0.detail, urgent: false) }
        let nightly = Self.nightlyNeed(feed?.nightly, now: now)
        needs = decisions.filter(\.urgent) + [nightly].compactMap { $0 } + jobs + decisions.filter { !$0.urgent }
        needsCount = max(feed?.decisions.count ?? 0, decisions.count) + jobs.count + (nightly == nil ? 0 : 1)
        switch (trust(feed?.decisions), trust(feed?.jobs)) {
        case (.unknown(let reason), .unknown): needsTrust = nightly == nil ? .unknown(reason) : trust(feed?.nightly)
        case (.unknown, _): needsTrust = needs.isEmpty ? .unknown("No security scan") : .current
        case (let known, .unknown): needsTrust = needs.isEmpty ? .unknown("No live queue") : known
        case (.old(let time), _), (_, .old(let time)): needsTrust = .old(time)
        case (.current, .current):
            needsTrust = needs.isEmpty && feed?.decisions.partial == true ? .unknown("The security scan has gaps.") : .current
        }

        // Tasks. The day can have changed since the answer, so the words come from the date.
        var calendar = context.calendar
        calendar.timeZone = Self.zone
        tasks = (feed?.tasks.items ?? []).map { task in
            guard let due = task.due, let date = try? Date(due, strategy: Date.ISO8601FormatStyle(timeZone: Self.zone).year().month().day()) else {
                return Task(task: task, due: .none)
            }
            return Task(task: task, due: due < day ? .overdue : due == day ? .today : .later(date))
        }
        tasksCount = max(feed?.tasks.count ?? 0, tasks.count)
        tasksTrust = trust(feed?.tasks)

        // Homelab
        homelab = Self.homelab(feed: feed, isCurrent: feed.map { now.timeIntervalSince($0.savedAt) <= currentFor } ?? false,
                               problem: problem, hasServer: hasServer, nodes: nodes)

        // The needs list carries the failed suites. Keep machine and backup problems visible beside them.
        if nightly != nil, homelab.level == .fine {
            homelab.level = .attention
            if let nodes, !nodes.names.isEmpty {
                homelab.title = "\(nodes.answered) of \(nodes.names.count) responding"
                homelab.detail = nodes.names.joined(separator: ", ")
            }
        }

        // Moments
        var context = context
        context.nextEvent = context.nextEvent ?? today.first { !$0.allDay && $0.start >= now }.map { MomentContext.Timed(title: $0.title, start: $0.start) }
        if let first = needs.first {
            context.decisions = MomentContext.Decisions(count: needsCount, headline: first.title, urgent: first.urgent)
        }
        if tasksCount > 0 {
            context.tasks = MomentContext.Tasks(open: tasksCount, overdue: tasks.count { $0.due == .overdue },
                                                dueToday: tasks.count { $0.due == .today }, top: tasks.first?.task.title)
        }
        // Without any answer the connection is the likely problem, not the node. The homelab place says so.
        context.homelab = nodes.map { $0.answered > 0 || problem == nil && feed != nil ? $0.attention : nil } ?? nil
        let moments = MomentComposer.compose(context)

        let empty = ["events"] + (knowsTrips ? ["journeys"] : []) + (tasksTrust == .current ? ["tasks"] : [])
        lead = Self.lead(moments, context: context, needs: needs, empty: empty, trust: eventsTrust, journey: journeys.first { $0.arrives > now })
        allEvents = today
        if lead.moment?.kind == .event, let first = today.firstIndex(where: { !$0.allDay && $0.start >= now }) { today.remove(at: first) }
        events = today

        let leads: Journey? = switch lead.moment?.kind {
        case .departure, .earlyStart: journeys.first { $0.departs > now }
        case .trip: journeys.first { $0.departs <= now && $0.arrives > now }
        default: lead.journey
        }
        journey = journeys.first { $0.departs > now && $0 != leads } ?? (leads == nil ? journeys.first { $0.arrives > now } : nil)
        currentTrip = journey == nil ? leads?.trip : nil
        rest = moments.first { $0.kind.isAboutRest && $0.kind != lead.moment?.kind }
        if lead.moment?.kind == .homelab { homelab.title = "Needs you" }
    }

    /// Which places show old data, for the one line that says so. No names when everything that is known is old.
    public struct Age: Sendable, Equatable {
        public var places: [String]
        /// The last contact when everything is old, else the oldest of the places. Nil when no time is known.
        public var time: Date?
    }

    public var age: Age? {
        let known = [("Calendar", eventsTrust), ("Homelab", needsTrust), ("Tasks", tasksTrust)].filter(\.1.isKnown)
        let old = known.compactMap { name, trust -> (String, Date?)? in if case .old(let time) = trust { (name, time) } else { nil } }
        guard !old.isEmpty else { return nil }
        let times = old.compactMap(\.1), isAll = old.count == known.count
        return Age(places: isAll ? [] : old.map(\.0), time: isAll ? times.max() : times.min())
    }

    /// The first need and the first task that do not lead.
    public var nextNeed: Need? { needs.dropFirst(lead.moment?.kind == .decisions ? 1 : 0).first }
    public var nextTask: Task? { tasks.dropFirst(lead.moment?.kind == .tasks ? 1 : 0).first }

    /// The composer's lead, else the next thing with a time, else what is due, else what is open.
    private static func lead(_ moments: [Moment], context: MomentContext, needs: [Need], empty: [String], trust: Trust, journey: Journey?) -> Lead {
        func first(_ kinds: Moment.Kind...) -> Moment? { moments.first { kinds.contains($0.kind) } }
        let event = first(.event).flatMap { $0.prominence == .quiet ? nil : $0 }, departure = first(.departure)
        let timed: Moment? = if let event, let departure {
            (context.nextEvent?.start ?? .distantFuture) < (context.nextDeparture?.start ?? .distantFuture) ? event : departure
        } else { event ?? departure }
        let isDue = (context.tasks?.overdue ?? 0) + (context.tasks?.dueToday ?? 0) > 0
        let pick = moments.first { $0.prominence == .lead } ?? timed ?? first(.earlyStart, .windDown)
            ?? (isDue ? first(.tasks) : nil) ?? first(.homelab, .decisions) ?? first(.tasks)
        guard let pick else {
            // Only what is known can be empty.
            if trust == .current {
                return Lead(title: "Nothing left today", detail: "No \(empty.formatted(.list(type: .or).locale(Locale(identifier: "en_GB"))))")
            }
            // The best thing that the iPhone knows itself.
            if let journey {
                return Lead(journey: journey, title: journey.trip, detail: "\(journey.origin) → \(journey.destination) · \(journey.code)", isUnknown: true)
            }
            if let rest = first(.recovery, .week) { return Lead(moment: rest, title: rest.title, detail: rest.detail, isUnknown: true) }
            return trust.isKnown ? Lead(title: "Nothing known for today", detail: "The calendar is not up to date.", isUnknown: true)
                : Lead(title: "Day not loaded", isUnknown: true)
        }
        var lead = Lead(moment: pick, title: pick.title, detail: pick.detail)
        switch pick.kind {
        case .event:
            if let start = context.nextEvent?.start {
                let minutes = MomentComposer.minutesUntil(start, from: context.now)
                lead.detail = "\(MomentComposer.clock(start, context)) · \(minutes == 0 ? "now" : "in \(MomentComposer.durationText(minutes))")"
            }
        case .decisions: lead.detail = needs.first?.detail
        default: break
        }
        return lead
    }

    /// Recheck the measurement time on the device. An offline copy can cross the web app's 36-hour limit.
    private static func nightlyNeed(_ report: TodayFeed.Source<String>?, now: Date) -> Need? {
        guard let report else { return nil }
        let age = report.at.map { now.timeIntervalSince($0) } ?? .infinity
        let fresh = report.state == .ok && age >= -3600 && age <= 36 * 3600
        let failures = report.items ?? []
        guard !fresh || !failures.isEmpty || report.items == nil else { return nil }
        let title = !fresh || report.items == nil ? "Nightly checks out of date" : "Nightly checks failed"
        let time = report.at?.formatted(.dateTime.day().month(.abbreviated).hour().minute()) ?? "Time unknown"
        let names = failures.prefix(3).joined(separator: ", ") + (failures.count > 3 ? " +\(failures.count - 3)" : "")
        let detail = failures.isEmpty ? time : "\(fresh ? "" : "Last failure · ")\(names) · \(time)"
        return Need(id: "nightly-gate", kind: .nightly, title: title, detail: detail, urgent: false)
    }

    private static func homelab(feed: TodayFeed?, isCurrent: Bool, problem: HomelabFailure?, hasServer: Bool, nodes: Nodes?) -> Homelab {
        let backup = isCurrent ? feed?.services.backups.first(where: \.old).map { "\($0.name) is old" } : nil
        if let nodes, nodes.answered > 0 || (problem == nil && feed != nil && !nodes.names.isEmpty) {
            if let attention = nodes.attention {
                return Homelab(level: .attention, title: attention.headline, detail: backup ?? sjelCount(nodes.names.count, "node"))
            }
            return Homelab(level: backup == nil ? .fine : .attention, title: backup ?? "All fine", detail: sjelCount(nodes.names.count, "node"))
        }
        // Only the web app answered, so its word about the machines counts.
        if let feed, isCurrent, problem == nil, let machines = feed.nodes.items {
            let hot = machines.first(where: \.hot).map { "\($0.name) is hot" }
            let failed = (feed.services.failed ?? 0) > 0 ? "\(sjelCount(feed.services.failed ?? 0, "failed unit"))" : nil
            let stopped = feed.services.items?.first { !$0.active }.map { "\($0.name) is not running" }
            let problem = hot ?? stopped ?? failed ?? backup
            let on = machines.count { $0.state == "on" }
            return Homelab(level: problem == nil ? .fine : .attention, title: problem ?? "\(on) of \(machines.count) on",
                           detail: machines.map(\.name).joined(separator: ", "))
        }
        guard hasServer || nodes?.names.isEmpty == false else {
            return Homelab(level: .unknown, title: "Not set up", detail: "")
        }
        // `notice` has the reason.
        return Homelab(level: .unknown, title: problem != nil || nodes != nil ? "Unknown" : "Checking", detail: "")
    }
}

extension Moment.Kind {
    /// The moment already speaks about sleep.
    public var isAboutRest: Bool {
        switch self {
        case .recovery, .earlyStart, .week, .windDown: true
        default: false
        }
    }
}
