import Foundation

/// What the owner wants for a year or longer, read from its record with its steps. `web/README.md#life` owns the fields.
public struct LifeGoal: Identifiable, Equatable, Sendable {
    public enum State: String, Sendable { case open, done, dropped }
    /// More than this is a list, not a focus.
    public static let mostInFocus = 3

    public let record: SharedRecord
    public let state: State
    public let isInFocus: Bool
    public let area: String
    public let by: Int?
    public let why, doneWhen: String
    /// The ID of a picture from the board.
    public let picture: String?
    /// Active steps in the order of the task page, the one in progress first.
    public let open: [PlanTask]
    public let doneCount: Int
    public var id: String { record.id }
    public var title: String { record.name }
    public var next: PlanTask? { open.first }
    public var stepCount: Int { open.count + doneCount }

    public init?(_ record: SharedRecord, tasks: [PlanTask] = [], pins: [String: SharedRecord] = [:], now: Date = .now) {
        func text(_ name: String) -> String { record.fields[name]?.text ?? "" }
        guard let state = State(rawValue: text("status").isEmpty ? "open" : text("status")) else { return nil }
        (self.record, self.state) = (record, state)
        isInFocus = text("focus") == "yes"
        (area, by, why, doneWhen) = (text("area"), Int(text("by")), text("why"), text("done_when"))
        picture = ([text("cover")] + (record.fields["pins"]?.words ?? [])).lazy.compactMap { pins[$0]?.fields["picture"]?.text }.first { !$0.isEmpty }
        let own = tasks.filter { $0.goal == record.id }
        let active = PlanTask.inOrder(own.filter(\.state.isActive), now: now)
        open = active.filter { $0.state == .doing } + active.filter { $0.state != .doing }
        doneCount = own.count { $0.state == .done }
    }
}

/// The goals of the page, worked out from the records.
public struct LifeGoals: Equatable, Sendable {
    public struct Year: Identifiable, Equatable, Sendable {
        /// Nil is a goal without a year.
        public let year: Int?
        public let goals: [LifeGoal]
        public var id: Int { year ?? 9999 }
        public var title: String { year.map { "Until the end of \($0)" } ?? "Some day" }
    }
    public private(set) var focus: [LifeGoal] = []
    public private(set) var years: [Year] = []
    public private(set) var closed: [LifeGoal] = []
    /// Open goals of a year that is over, or nearly over in December. Each needs an answer.
    public private(set) var unanswered: [LifeGoal] = []
    /// The year of `unanswered`, and the year that a new goal gets.
    public let ending, coming: Int

    public init(_ goals: [SharedRecord], tasks: [SharedRecord], pins: [SharedRecord] = [], now: Date = .now, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month], from: now)
        let year = parts.year ?? 2000, isLast = parts.month == 12
        (ending, coming) = (isLast ? year : year - 1, isLast ? year + 1 : year)
        let steps = tasks.compactMap { PlanTask($0, calendar: calendar) }
        let board = Dictionary(pins.map { ($0.id, $0) }) { first, _ in first }
        let all = goals.compactMap { LifeGoal($0, tasks: steps, pins: board, now: now) }.sorted { ($0.by ?? 9999, $0.title) < ($1.by ?? 9999, $1.title) }
        let open = all.filter { $0.state == .open }
        focus = open.filter(\.isInFocus)
        years = Dictionary(grouping: open.filter { !$0.isInFocus }, by: \.by).map { Year(year: $0, goals: $1) }.sorted { $0.id < $1.id }
        closed = all.filter { $0.state != .open }
        unanswered = open.filter { goal in goal.by.map { $0 <= ending } ?? false }
    }
}

extension RecordBook {
    /// Says no when the focus is full, because a longer focus is a list.
    public func focus(_ goal: LifeGoal, _ isInFocus: Bool, others: Int) async {
        guard !isInFocus || others < LifeGoal.mostInFocus else { return fail("Three goals are in focus. Take one out first.") }
        await save(goal.record, values: ["focus": isInFocus ? "yes" : "no"], done: isInFocus ? "In focus: \(goal.title)" : "Not in focus: \(goal.title)")
    }

    public func close(_ goal: LifeGoal, as state: LifeGoal.State) async {
        let word = switch state {
        case .open: "Open again"
        case .done: "Reached"
        case .dropped: "Let go"
        }
        await save(goal.record, values: ["status": .text(state.rawValue)], done: "\(word): \(goal.title)")
    }
}
