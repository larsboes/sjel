import Foundation

/// What Today knows right now. Each app fills it from its own sources. A nil field means
/// "not known", not "nothing".
public struct MomentContext: Sendable {
    public enum Place: Sendable { case atMac, away }

    public struct Timed: Sendable, Equatable {
        public var title: String
        public var start: Date
        public var detail: String?
        public init(title: String, start: Date, detail: String? = nil) {
            self.title = title
            self.start = start
            self.detail = detail
        }
    }

    /// A booked leg between its planned departure and its arrival, which is live for a tracked leg.
    public struct Trip: Sendable, Equatable {
        public var title: String
        public var arrives: Date
        public var detail: String?
        public init(title: String, arrives: Date, detail: String? = nil) {
            self.title = title
            self.arrives = arrives
            self.detail = detail
        }
    }

    public struct Decisions: Sendable, Equatable {
        public var count: Int
        /// Names the subjects, for example "Decide on Google Chrome and 1 more".
        public var headline: String
        /// A key leak or a known exploited advisory. Urgent decisions lead Today.
        public var urgent: Bool
        /// The first decision, so the walk-through starts there.
        public var firstID: String?
        public init(count: Int, headline: String, urgent: Bool = false, firstID: String? = nil) {
            self.count = count
            self.headline = headline
            self.urgent = urgent
            self.firstID = firstID
        }
    }

    public struct Tasks: Sendable, Equatable {
        /// All open tasks, including the overdue and today's.
        public var open: Int
        public var overdue: Int
        public var dueToday: Int
        public var top: String?
        public init(open: Int = 0, overdue: Int = 0, dueToday: Int = 0, top: String? = nil) {
            self.open = max(open, overdue + dueToday)
            self.overdue = overdue
            self.dueToday = dueToday
            self.top = top
        }
    }

    /// Sleep facts from Apple Health and Sjel's night log. The adaptive moments read it.
    public struct Rest: Codable, Sendable, Equatable {
        /// Hours asleep last night.
        public var lastNightHours: Double?
        /// Mean hours over the last 7 nights.
        public var weekAverageHours: Double?
        /// Mean hours over the 7 nights before those.
        public var previousWeekAverageHours: Double?
        /// Rated wakes in the last 7 days.
        public var freshWakes: Int
        public var groggyWakes: Int
        /// Minutes from waking to leaving, from the sleep plan.
        public var readyMinutes: Int
        public init(lastNightHours: Double? = nil, weekAverageHours: Double? = nil, previousWeekAverageHours: Double? = nil,
                    freshWakes: Int = 0, groggyWakes: Int = 0, readyMinutes: Int = 60) {
            self.lastNightHours = lastNightHours
            self.weekAverageHours = weekAverageHours
            self.previousWeekAverageHours = previousWeekAverageHours
            self.freshWakes = freshWakes
            self.groggyWakes = groggyWakes
            self.readyMinutes = readyMinutes
        }
    }

    /// Homelab nodes that need you, from `HomelabStore`. Nil when all are fine or none was checked.
    public struct Homelab: Sendable, Equatable {
        public var nodesNeedingYou: Int
        public var headline: String
        /// A node is offline, on battery or too hot.
        public var critical: Bool
        public init(nodesNeedingYou: Int, headline: String, critical: Bool) {
            self.nodesNeedingYou = nodesNeedingYou
            self.headline = headline
            self.critical = critical
        }
    }

    public var now: Date
    public var calendar: Calendar
    public var place: Place
    /// Nil while the report loads or when there is none. See `decisionsProblem`.
    public var decisions: Decisions?
    /// Why the decision count is unknown, for example "Run a full scan".
    public var decisionsProblem: String?
    public var nextEvent: Timed?
    public var nextDeparture: Timed?
    /// When to leave for `nextDeparture`. Nil while the way to the station is not known.
    public var leaveBy: LeaveByAdvice?
    /// The leg you travel on now, nil when none is under way.
    public var tripUnderWay: Trip?
    public var tasks: Tasks?
    /// The title of what plays now, nil when nothing plays.
    public var playing: String?
    /// Access Sjel needs and does not have, for example "Calendar".
    public var missingAccess: [String]
    /// Nil when no sleep data is known. The adaptive moments then stay off.
    public var rest: Rest?
    public var homelab: Homelab?
    /// The owner's thresholds and quiet rules from the settings.
    public var preferences: SjelPreferences

    public init(
        now: Date,
        calendar: Calendar = .current,
        place: Place,
        decisions: Decisions? = nil,
        decisionsProblem: String? = nil,
        nextEvent: Timed? = nil,
        nextDeparture: Timed? = nil,
        leaveBy: LeaveByAdvice? = nil,
        tripUnderWay: Trip? = nil,
        tasks: Tasks? = nil,
        playing: String? = nil,
        missingAccess: [String] = [],
        rest: Rest? = nil,
        homelab: Homelab? = nil,
        preferences: SjelPreferences = SjelPreferences()
    ) {
        self.now = now
        self.preferences = preferences
        self.calendar = calendar
        self.place = place
        self.decisions = decisions
        self.decisionsProblem = decisionsProblem
        self.nextEvent = nextEvent
        self.nextDeparture = nextDeparture
        self.leaveBy = leaveBy
        self.tripUnderWay = tripUnderWay
        self.tasks = tasks
        self.playing = playing
        self.missingAccess = missingAccess
        self.rest = rest
        self.homelab = homelab
    }
}

/// One card on Today. The composer decides which moments show and in which order. A view only
/// draws them.
public struct Moment: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable {
        case departure, decisions, decisionsUnknown, event, tasks, windDown, focus, playing, access
        /// A booked leg under way: when it arrives.
        case trip
        /// A homelab node needs you. Shows only then.
        case homelab
        /// The day after a short night: a nap slot and an earlier night.
        case recovery
        /// The evening before an early departure: when to wake and when to sleep.
        case earlyStart
        /// Sunday evening and Monday morning: the week's sleep and one suggestion.
        case week
    }

    /// `lead` is the one big card at the top. `card` is a normal card. `quiet` is one line at the end.
    public enum Prominence: Int, Sendable, Comparable {
        case quiet, card, lead
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Action: Sendable, Equatable {
        public var title: String
        public var route: SjelRoute
        public init(title: String, route: SjelRoute) {
            self.title = title
            self.route = route
        }
    }

    public var kind: Kind
    public var prominence: Prominence
    public var title: String
    public var detail: String?
    /// Opens the place the moment is about.
    public var route: SjelRoute?
    public var action: Action?
    /// Higher ranks first. Shown only in tests and debug output.
    public var score: Int
    /// The suggested session length, for a focus moment.
    public var minutes: Int? = nil

    public var id: Kind { kind }
}

/// Picks and orders Today's moments from the context, by fixed rules: the same context gives the
/// same screen. No model takes part. Open decisions always show; urgent ones can lead.
public enum MomentComposer {
    /// A departure leads within this many minutes.
    public static let departureLeadMinutes = 60
    /// An event leads within this many minutes.
    public static let eventLeadMinutes = 90
    /// The wind-down moment shows from this hour.
    public static let windDownHour = 21
    /// The focus moment shows at the Mac in this hour range.
    public static let focusHours = 6..<12
    /// With a known calendar gap, the focus moment shows in this wider range.
    public static let gapFocusHours = 8..<18
    /// Minutes kept free before the next event.
    public static let focusBufferMinutes = 10
    /// The shortest gap worth a focus block, and the block after a short night.
    public static let shortFocusMinutes = 25
    /// The block after a normal night.
    public static let longFocusMinutes = 50
    /// The night Sjel plans for.
    public static let sleepNeedHours = 7.5
    /// A night this much below `sleepNeedHours` is short.
    public static let shortNightMarginHours = 1.0
    /// A week average this much below `sleepNeedHours` counts as sleep debt.
    public static let debtMarginHours = 0.5
    /// The power nap after a short night: start (minutes after midnight), length, and the latest start.
    public static let napStartMinute = 13 * 60 + 30
    public static let napMinutes = 25
    public static let napLatestMinute = 15 * 60
    /// The early-start moment shows from this hour, for a departure tomorrow before `earlyDepartureHour`.
    public static let eveningHour = 17
    public static let earlyDepartureHour = 9
    /// A critical homelab alert ranks below a departure within the hour, above routine decisions.
    public static let homelabCriticalScore = 160
    public static let homelabWarningScore = 68
    /// A trip under way leads, except when a connection leaves within 30 minutes: that departure scores 200 minus its minutes.
    public static let tripScore = 170

    public static func compose(_ context: MomentContext) -> [Moment] {
        compose(context, preferences: context.preferences)
    }

    /// Composes with `preferences` instead of those of the context, and with the moments of `providers`.
    public static func compose(
        _ context: MomentContext,
        preferences: SjelPreferences,
        providers: [any MomentProvider] = []
    ) -> [Moment] {
        let prefs = preferences.clamped()
        var moments: [Moment] = []
        let now = context.now

        let rest = Self.restState(context, preferences: prefs)
        let early = earlyStart(context, rest: rest, preferences: prefs)
        if let early { moments.append(early.moment) }

        if let departure = context.nextDeparture, early == nil {
            let minutes = minutesUntil(departure.start, from: now)
            if minutes >= 0, minutes <= 12 * 60 {
                // A departure whose time changed since needs a new way.
                let leaveBy = context.leaveBy.flatMap { $0.departure == departure.start ? $0 : nil }
                let left = leaveBy.map { max(0, minutesUntil($0.leaveBy, from: now)) } ?? minutes
                let soon = left <= prefs.departureLeadMinutes
                moments.append(Moment(
                    kind: .departure,
                    prominence: soon ? .lead : .card,
                    title: leaveBy.map { $0.headline(now: now, calendar: context.calendar) } ?? (soon ? "Departs in \(durationText(minutes))" : "Next departure at \(clock(departure.start, context))"),
                    detail: [leaveBy.map { "Departs \(clock(departure.start, context)) · \($0.detail())" }, departure.title, departure.detail].compactMap(\.self).joined(separator: " · "),
                    route: .transit,
                    action: nil,
                    score: soon ? 200 - left : 40
                ))
            }
        }

        if let trip = context.tripUnderWay, trip.arrives > now {
            moments.append(Moment(
                kind: .trip,
                prominence: .lead,
                title: "Arrives \(clock(trip.arrives, context))",
                detail: ["\(durationText(minutesUntil(trip.arrives, from: now))) left", trip.title, trip.detail]
                    .compactMap(\.self).joined(separator: " · "),
                route: .transit,
                action: nil,
                score: tripScore
            ))
        }

        if let decisions = context.decisions, decisions.count > 0 {
            let first = decisions.firstID.map(SjelRoute.decision) ?? .mac(.needsYou)
            moments.append(Moment(
                kind: .decisions,
                prominence: decisions.urgent ? .lead : .card,
                title: decisions.headline,
                detail: decisions.count == 1 ? "1 decision" : "\(decisions.count) decisions",
                route: .mac(.needsYou),
                action: context.place == .atMac ? Moment.Action(title: "Walk me through", route: first) : nil,
                score: decisions.urgent ? 150 : 70
            ))
        } else if let problem = context.decisionsProblem {
            moments.append(Moment(
                kind: .decisionsUnknown,
                prominence: .card,
                title: "Decisions unknown",
                detail: problem,
                route: .mac(.needsYou),
                action: nil,
                score: 65
            ))
        }

        if let homelab = context.homelab, homelab.nodesNeedingYou > 0 {
            moments.append(Moment(
                kind: .homelab,
                prominence: homelab.critical ? .lead : .card,
                title: homelab.headline,
                detail: homelab.critical ? "Homelab needs you now" : "Homelab",
                route: .homelab,
                action: nil,
                score: homelab.critical ? homelabCriticalScore : homelabWarningScore
            ))
        }

        if let event = context.nextEvent {
            let minutes = minutesUntil(event.start, from: now)
            let today = context.calendar.isDate(event.start, inSameDayAs: now)
            if minutes >= 0, today || minutes <= prefs.eventLeadMinutes {
                let soon = minutes <= prefs.eventLeadMinutes
                moments.append(Moment(
                    kind: .event,
                    prominence: soon ? .lead : .card,
                    title: event.title,
                    detail: soon ? "In \(durationText(minutes))" : "At \(clock(event.start, context))",
                    route: .calendar,
                    action: nil,
                    score: soon ? 180 - minutes : 50
                ))
            } else if minutes >= 0, context.calendar.isDate(event.start, inSameDayAs: context.calendar.date(byAdding: .day, value: 1, to: now) ?? now) {
                // The first thing tomorrow, so the evening shows what the morning needs.
                moments.append(Moment(
                    kind: .event,
                    prominence: .quiet,
                    title: event.title,
                    detail: "Tomorrow at \(clock(event.start, context))",
                    route: .calendar,
                    action: nil,
                    score: 8
                ))
            }
        }

        if let tasks = context.tasks, tasks.open > 0 {
            var parts: [String] = []
            if tasks.overdue > 0 { parts.append("\(tasks.overdue) overdue") }
            if tasks.dueToday > 0 { parts.append("\(tasks.dueToday) due today") }
            if parts.isEmpty { parts.append(tasks.open == 1 ? "1 open task" : "\(tasks.open) open tasks") }
            moments.append(Moment(
                kind: .tasks,
                prominence: .card,
                title: tasks.top ?? parts.joined(separator: ", "),
                detail: tasks.top == nil ? nil : parts.joined(separator: ", "),
                route: .today,
                action: nil,
                score: tasks.overdue > 0 ? 75 : tasks.dueToday > 0 ? 55 : 35
            ))
        }

        if let recovery = recovery(context, rest: rest, preferences: prefs) { moments.append(recovery) }
        if let week = week(context, rest: rest, preferences: prefs) { moments.append(week) }

        // One listening moment at most: wind-down in the evening, else what plays, else a focus offer,
        // else (at the Mac) the idle player.
        let hour = context.calendar.component(.hour, from: now)
        let minuteOfDay = hour * 60 + context.calendar.component(.minute, from: now)
        let windDown = windDownMinute(rest: rest, early: early, preferences: prefs)
        if minuteOfDay >= windDown || hour < 4 {
            let reason: String? = if early != nil { "Early start tomorrow" }
                else if rest.shortNight { "After a short night, sleep early" }
                else if rest.debt { "Short nights this week" }
                else { nil }
            moments.append(Moment(
                kind: .windDown,
                prominence: .card,
                title: "Wind down",
                detail: context.playing.map { "\($0) is playing" } ?? reason ?? "Sleep sound and alarm",
                route: .sleep,
                action: nil,
                score: 60
            ))
        } else if let playing = context.playing {
            moments.append(Moment(kind: .playing, prominence: .quiet, title: playing, detail: "Playing",
                                  route: .soundscape, action: nil, score: 10))
        } else if context.place == .atMac, let focus = focus(context, rest: rest, hour: hour, preferences: prefs) {
            moments.append(focus)
        } else if context.place == .atMac {
            // The player stays in reach on the Mac, as one quiet line.
            moments.append(Moment(kind: .playing, prominence: .quiet, title: "Soundscape", detail: "Not playing",
                                  route: .soundscape, action: nil, score: 10))
        }

        if !context.missingAccess.isEmpty {
            moments.append(Moment(
                kind: .access,
                prominence: .quiet,
                title: "Sjel has no access to \(context.missingAccess.joined(separator: " and "))",
                detail: "Some moments cannot show",
                route: nil,
                action: nil,
                score: 5
            ))
        }

        for provider in providers {
            moments.append(contentsOf: provider.moments(in: context, preferences: prefs))
        }

        // Mute only quiet, non-urgent moments explicitly opted out by the owner.
        let neverMuted: Set<Moment.Kind> = [.decisions, .decisionsUnknown, .homelab, .trip, .access]
        if !prefs.mutedQuietAreas.isEmpty {
            moments.removeAll { moment in
                moment.prominence == .quiet
                    && !neverMuted.contains(moment.kind)
                    && prefs.mutedQuietAreas.contains(moment.kind.rawValue)
            }
        }

        // One lead at most: the highest-scored lead candidate keeps it, the others become cards.
        moments.sort { ($0.prominence, $0.score) > ($1.prominence, $1.score) }
        var leadTaken = false
        for index in moments.indices where moments[index].prominence == .lead {
            if leadTaken { moments[index].prominence = .card } else { leadTaken = true }
        }
        moments.sort { ($0.prominence, $0.score) > ($1.prominence, $1.score) }
        return moments
    }

    // MARK: - Adaptive moments

    struct RestState {
        var shortNight = false
        var debt = false
        var lastNightHours: Double?
    }

    static func restState(_ context: MomentContext, preferences: SjelPreferences = .init()) -> RestState {
        guard let rest = context.rest else { return RestState() }
        return RestState(
            shortNight: rest.lastNightHours.map { $0 < preferences.sleepNeedHours - preferences.shortNightMarginHours } ?? false,
            debt: rest.weekAverageHours.map { $0 < preferences.sleepNeedHours - preferences.debtMarginHours } ?? false,
            lastNightHours: rest.lastNightHours
        )
    }

    /// Minutes after midnight when the wind-down moment starts: earlier after a short night, with
    /// sleep debt, or before an early start.
    static func windDownMinute(
        rest: RestState,
        early: (moment: Moment, bedBy: Int)?,
        preferences: SjelPreferences = .init()
    ) -> Int {
        var start = preferences.windDownHour * 60 - (rest.shortNight ? 60 : rest.debt ? 30 : 0)
        if let early { start = min(start, early.bedBy - 30) }
        return max(start, preferences.eveningHour * 60)
    }

    static func recovery(_ context: MomentContext, rest: RestState, preferences: SjelPreferences = .init()) -> Moment? {
        guard rest.shortNight, let hours = rest.lastNightHours else { return nil }
        let minute = context.calendar.component(.hour, from: context.now) * 60 + context.calendar.component(.minute, from: context.now)
        guard minute >= 5 * 60, minute < preferences.eveningHour * 60 + 60 else { return nil }
        let windDown = clock(minuteOfDay: windDownMinute(rest: rest, early: nil, preferences: preferences), context)
        let detail: String
        var action: Moment.Action?
        if minute < napStartMinute {
            detail = "Power nap \(clock(minuteOfDay: napStartMinute, context))–\(clock(minuteOfDay: napStartMinute + napMinutes, context)) · wind down at \(windDown)"
        } else if minute < napLatestMinute {
            detail = "Power nap now, \(napMinutes) min · wind down at \(windDown)"
            action = Moment.Action(title: "Power nap", route: .sleep)
        } else {
            detail = "Wind down at \(windDown) tonight"
        }
        return Moment(kind: .recovery, prominence: .card, title: "Short night: \(hoursText(hours))",
                      detail: detail, route: .sleep, action: action, score: 58)
    }

    /// The evening before a departure tomorrow morning. Suggests times; it never arms an alarm.
    static func earlyStart(
        _ context: MomentContext,
        rest: RestState,
        preferences: SjelPreferences = .init()
    ) -> (moment: Moment, bedBy: Int)? {
        guard let departure = context.nextDeparture else { return nil }
        let cal = context.calendar
        guard let tomorrow = cal.date(byAdding: .day, value: 1, to: context.now),
              cal.isDate(departure.start, inSameDayAs: tomorrow),
              cal.component(.hour, from: departure.start) < preferences.earlyDepartureHour,
              cal.component(.hour, from: context.now) >= preferences.eveningHour else { return nil }
        let ready = context.rest?.readyMinutes ?? preferences.readyMinutes
        let wake = departure.start.addingTimeInterval(-Double(ready) * 60)
        let bed = wake.addingTimeInterval(-preferences.sleepNeedHours * 3600)
        let bedMinute = cal.component(.hour, from: bed) * 60 + cal.component(.minute, from: bed)
        // A bedtime after midnight belongs to the next day; keep the minute count rising.
        let bedBy = bedMinute < 12 * 60 ? bedMinute + 24 * 60 : bedMinute
        let moment = Moment(
            kind: .earlyStart,
            prominence: .card,
            title: "Early start: \(departure.title) at \(clock(departure.start, context))",
            detail: "Wake by \(clock(wake, context)) · in bed by \(clock(bed, context)) · plan Critical Wake",
            route: .sleep,
            action: Moment.Action(title: "Plan the night", route: .sleep),
            score: 66
        )
        return (moment, bedBy)
    }

    /// A focus block sized to the gap before the next event, shorter after a short night.
    static func focus(
        _ context: MomentContext,
        rest: RestState,
        hour: Int,
        preferences: SjelPreferences = .init()
    ) -> Moment? {
        // Unknown sleep keeps the earlier 25-minute default.
        let block = context.rest == nil || rest.shortNight ? shortFocusMinutes : longFocusMinutes
        if let event = context.nextEvent, context.calendar.isDate(event.start, inSameDayAs: context.now),
           gapFocusHours.contains(hour) {
            let gap = minutesUntil(event.start, from: context.now) - preferences.focusBufferMinutes
            guard gap >= shortFocusMinutes else { return nil }
            let length = min(block, gap)
            let count = max(1, gap / length)
            let end = event.start.addingTimeInterval(-Double(preferences.focusBufferMinutes) * 60)
            return Moment(
                kind: .focus, prominence: .card, title: "Focus until \(clock(end, context))",
                detail: "Free until \(event.title) · \(count == 1 ? "\(length) min" : "\(count) × \(length) min")",
                route: .soundscape, action: nil, score: 32, minutes: length
            )
        }
        guard focusHours.contains(hour) else { return nil }
        return Moment(kind: .focus, prominence: .card, title: "Start a focus block",
                      detail: "\(block) minutes with Soundscape", route: .soundscape, action: nil, score: 30, minutes: block)
    }

    /// Sunday from `eveningHour` and Monday morning: the week in one card and one suggestion.
    static func week(_ context: MomentContext, rest: RestState, preferences: SjelPreferences = .init()) -> Moment? {
        guard let facts = context.rest, let average = facts.weekAverageHours else { return nil }
        let cal = context.calendar
        let weekday = cal.component(.weekday, from: context.now)
        let hour = cal.component(.hour, from: context.now)
        guard (weekday == 1 && hour >= preferences.eveningHour) || (weekday == 2 && hour < 12) else { return nil }
        var parts: [String] = []
        if let previous = facts.previousWeekAverageHours {
            let delta = Int(((average - previous) * 60).rounded())
            if abs(delta) >= 10 { parts.append("\(abs(delta)) min \(delta > 0 ? "more" : "less") than last week") }
        }
        if facts.freshWakes + facts.groggyWakes > 0 {
            parts.append("\(facts.freshWakes) fresh, \(facts.groggyWakes) groggy")
        }
        parts.append(rest.debt ? "Try: wind down 30 min earlier"
            : facts.groggyWakes >= 2 && facts.groggyWakes > facts.freshWakes ? "Try: a wider wake window"
            : "Keep this rhythm")
        return Moment(kind: .week, prominence: .card, title: "This week: \(hoursText(average)) a night",
                      detail: parts.joined(separator: " · "), route: .sleep, action: nil, score: 25)
    }

    static func hoursText(_ hours: Double) -> String {
        durationText(Int((hours * 60).rounded()))
    }

    static func clock(minuteOfDay: Int, _ context: MomentContext) -> String {
        let day = context.calendar.startOfDay(for: context.now)
        return clock(context.calendar.date(byAdding: .minute, value: minuteOfDay, to: day) ?? day, context)
    }

    static func minutesUntil(_ date: Date, from now: Date) -> Int {
        Int((date.timeIntervalSince(now) / 60).rounded(.up))
    }

    static func durationText(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    static func clock(_ date: Date, _ context: MomentContext) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.calendar = context.calendar
        style.timeZone = context.calendar.timeZone
        return date.formatted(style)
    }
}
