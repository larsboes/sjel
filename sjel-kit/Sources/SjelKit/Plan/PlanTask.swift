import Foundation

/// A task or an idea of the owner, read from its record. `web/README.md#tasks` owns the fields.
public struct PlanTask: Identifiable, Equatable, Sendable {
    public enum State: String, Sendable, CaseIterable {
        case idea, open, doing, done, cancelled
        public var isClosed: Bool { self == .done || self == .cancelled }
        /// It counts as work to do.
        public var isActive: Bool { self == .open || self == .doing }
        public var title: String {
            switch self {
            case .idea: "Idea"
            case .open: "Open"
            case .doing: "Doing"
            case .done: "Done"
            case .cancelled: "Cancelled"
            }
        }
    }
    public enum Priority: String, Sendable, CaseIterable, Comparable {
        case now, soon, later
        public var title: String { rawValue.capitalized }
        public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
    }

    public let record: SharedRecord
    public let state: State
    public let priority: Priority
    public let project: String
    /// The start of the day.
    public let due: Date?
    public let remindAt: Date?
    /// The ID of the place that alerts on arriving.
    public let remindPlace: String?
    /// `Every week`, or nil. The web app adds the next task when this one is done.
    public let repeats: String?
    public let minutes: Int?
    public let closedOn: Date?
    /// The ID of its goal.
    public let goal: String?
    public let link: URL?
    public var id: String { record.id }
    public var title: String { record.name }

    /// Nil for a state that this app does not know, so it never shows as something else.
    public init?(_ record: SharedRecord, calendar: Calendar = .current) {
        func text(_ name: String) -> String { record.fields[name]?.text ?? "" }
        guard let state = State(rawValue: text("status").isEmpty ? "open" : text("status")) else { return nil }
        self.record = record
        self.state = state
        priority = Priority(rawValue: text("priority")) ?? .later
        project = RecordValue.linkTarget(text("project"))
        due = PlanDate.day(text("due"), calendar)
        remindAt = PlanDate.moment(text("remind_at"), calendar)
        remindPlace = text("remind_place").isEmpty ? nil : text("remind_place")
        repeats = ["daily": "Every day", "weekly": "Every week", "monthly": "Every month", "yearly": "Every year"][text("repeat")]
        minutes = Int(text("minutes")).flatMap { $0 > 0 ? $0 : nil }
        closedOn = PlanDate.day(text("closed_on"), calendar)
        goal = text("goal").isEmpty ? nil : text("goal")
        link = URL(string: text("url")).flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0 : nil }
    }

    public func isOverdue(_ now: Date, _ calendar: Calendar = .current) -> Bool {
        state.isActive && due.map { $0 < calendar.startOfDay(for: now) } ?? false
    }

    /// `Overdue · 3 Jan`, `Today`, `Tomorrow` or a day.
    public func dueText(_ now: Date, _ calendar: Calendar = .current) -> String? {
        guard let due else { return nil }
        let day = PlanDate.label(due, now: now, calendar)
        return isOverdue(now, calendar) ? "Overdue · \(due.formatted(.dateTime.day().month(.abbreviated)))" : day
    }

    /// What to add to the message after tasks are done: the day when a repeating one comes again.
    /// - Parameter known: the IDs before the change. The web app made the next task, so its ID is new.
    static func nextText(after ids: [String], known: Set<String>, in records: [SharedRecord], now: Date = .now, calendar: Calendar = .current) -> String {
        let tasks = records.compactMap { Self($0, calendar: calendar) }
        let finished = Set(tasks.filter { ids.contains($0.id) && $0.state == .done && $0.repeats != nil }.map(\.title))
        let next = tasks.filter { !known.contains($0.id) && $0.state.isActive && $0.repeats != nil && finished.contains($0.title) }
        if next.count == 1, let due = next[0].due { return ". Next: \(PlanDate.label(due, now: now, calendar))" }
        return next.isEmpty ? "" : ". \(next.count) of them come again"
    }

    /// Home's order: overdue, priority, day, work in progress, name.
    public static func inOrder(_ tasks: [Self], now: Date, calendar: Calendar = .current) -> [Self] {
        tasks.sorted { a, b in
            let (late, other) = (a.isOverdue(now, calendar), b.isOverdue(now, calendar))
            if late != other { return late }
            if a.priority != b.priority { return a.priority < b.priority }
            let (due, next) = (a.due ?? .distantFuture, b.due ?? .distantFuture)
            if due != next { return due < next }
            if a.state != b.state { return a.state == .doing }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }
}

/// The two date formats of the records, on the clock of this device.
public enum PlanDate {
    public static func day(_ text: String, _ calendar: Calendar = .current) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard text.count == 10, parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2] else { return nil }
        let wanted = DateComponents(year: year, month: month, day: day)
        guard let date = gregorian(calendar).date(from: wanted), gregorian(calendar).dateComponents([.year, .month, .day], from: date) == wanted else { return nil }
        return date
    }

    public static func moment(_ text: String, _ calendar: Calendar = .current) -> Date? {
        let parts = text.split(separator: "T")
        guard parts.count == 2, let day = day(String(parts[0]), calendar), let minutes = minutes(String(parts[1])) else { return nil }
        return gregorian(calendar).date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
    }

    /// The minutes after midnight of `19:30`.
    public static func minutes(_ text: String) -> Int? {
        let parts = text.split(separator: ":").map { Int($0) }
        guard text.count == 5, parts.count == 2, let hour = parts[0], let minute = parts[1], (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return hour * 60 + minute
    }

    public static func text(day date: Date, _ calendar: Calendar = .current) -> String {
        let c = gregorian(calendar).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    public static func text(time date: Date, _ calendar: Calendar = .current) -> String {
        let c = gregorian(calendar).dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour!, c.minute!)
    }
    public static func text(moment date: Date, _ calendar: Calendar = .current) -> String { "\(text(day: date, calendar))T\(text(time: date, calendar))" }

    /// `Today`, `Tomorrow`, a weekday within a week, else the date.
    public static func label(_ date: Date, now: Date, _ calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        var style = switch days {
        case 2...6: Date.FormatStyle.dateTime.weekday(.wide)
        case -300...300: Date.FormatStyle.dateTime.day().month(.abbreviated)
        default: Date.FormatStyle.dateTime.day().month(.abbreviated).year()
        }
        style.timeZone = calendar.timeZone
        return days == 0 ? "Today" : days == 1 ? "Tomorrow" : days == -1 ? "Yesterday" : date.formatted(style)
    }

    private static func gregorian(_ calendar: Calendar) -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = calendar.timeZone
        return result
    }
}

/// `90 min` as `1 h 30 min`.
public func sjelDuration(_ minutes: Int) -> String {
    let (hours, rest) = (minutes / 60, minutes % 60)
    return [hours > 0 ? "\(hours) h" : nil, rest > 0 || hours == 0 ? "\(rest) min" : nil].compactMap(\.self).joined(separator: " ")
}
