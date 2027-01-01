import Foundation

/// The facts of a week, for the review: what got done, what is late, and which ideas and events wait for a decision.
public struct WeekReview: Equatable, Sendable {
    public var done: [PlanTask] = []
    public var late: [PlanTask] = []
    public var ideas: [PlanTask] = []
    /// Events that are Maybe or not judged, in the next four weeks.
    public var undecided: [PlanEvent] = []
    /// Free minutes of the next seven days, by day.
    public var free: [(day: Date, minutes: Int)] = []

    public init(tasks: [SharedRecord], events: [SharedRecord] = [], calendarEvents: [TodayFeed.Event] = [], hours: PlanHours? = nil, now: Date, calendar: Calendar = .current) {
        let all = tasks.compactMap { PlanTask($0, calendar: calendar) }, today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -6, to: today)!, end = calendar.date(byAdding: .day, value: 28, to: today)!
        done = all.filter { $0.state == .done && $0.closedOn.map { $0 >= start } ?? false }.sorted { $0.closedOn! > $1.closedOn! }
        late = PlanTask.inOrder(all.filter { $0.isOverdue(now, calendar) }, now: now, calendar: calendar)
        ideas = all.filter { $0.state == .idea }
        undecided = events.compactMap { PlanEvent($0, calendar: calendar) }
            .filter { event in (event.verdict == nil || event.verdict == .maybe) && event.day.map { $0 >= today && $0 <= end } ?? true }
            .sorted { ($0.day ?? .distantFuture) < ($1.day ?? .distantFuture) }
        let gaps = FreeTime(hours).gaps(calendarEvents, minutes: 30, now: now, days: 7, calendar: calendar)
        free = (0..<7).map { offset in
            let day = calendar.date(byAdding: .day, value: offset, to: today)!
            return (day, Int(gaps.filter { calendar.isDate($0.start, inSameDayAs: day) }.reduce(0) { $0 + $1.duration } / 60))
        }
    }

    public static func == (a: Self, b: Self) -> Bool {
        (a.done, a.late, a.ideas, a.undecided) == (b.done, b.late, b.ideas, b.undecided) && a.free.map(\.minutes) == b.free.map(\.minutes)
    }
}
