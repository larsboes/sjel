import Foundation

/// The quick changes of a task, for one task, for several and for the sorting. The web app has the same ones in `web/src/lib/tasks/moves.ts`.
public enum PlanMove: String, CaseIterable, Identifiable, Sendable {
    case now, next, later, done, idea, cancel, tomorrow, week, month
    public var id: Self { self }

    /// The list, the state and the day.
    static let lists: [Self] = [.now, .next, .later]
    static let days: [Self] = [.tomorrow, .week, .month]

    public var title: String {
        switch self {
        case .now: "Now"
        case .next: "Next"
        case .later: "Later"
        case .done: "Done"
        case .idea: "Idea"
        case .cancel: "Cancel Task"
        case .tomorrow: "Tomorrow"
        case .week: "In a Week"
        case .month: "In a Month"
        }
    }

    var symbol: String {
        switch self {
        case .now: "flag"
        case .next: "arrow.right.circle"
        case .later: "tray"
        case .done: "checkmark.circle"
        case .idea: "lightbulb"
        case .cancel: "xmark.circle"
        case .tomorrow: "sunrise"
        case .week: "calendar"
        case .month: "calendar"
        }
    }

    /// `Done: Water the plants` or `Next: 4 tasks`.
    public func report(_ tasks: [PlanTask]) -> String {
        let word = switch self {
        case .idea: "Idea again"
        case .cancel: "Cancelled"
        default: title
        }
        return "\(word): \(tasks.count == 1 ? tasks[0].title : sjelCount(tasks.count, "task"))"
    }

    public func change(_ task: PlanTask, now: Date, calendar: Calendar = .current) -> RecordChange {
        let today = calendar.startOfDay(for: now)
        func day(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today)! }
        /// A day before this one would keep the task in the list before. So it goes, and so does the work in progress.
        func into(_ priority: PlanTask.Priority, from first: Int) -> [String: RecordValue] {
            var values: [String: RecordValue] = ["priority": .text(priority.rawValue)]
            if task.state == .doing { values["status"] = "open" }
            if let due = task.due, due < day(first) { values["due"] = "" }
            return values
        }
        let values: [String: RecordValue] = switch self {
        case .now: ["priority": "now"]
        case .next: into(.soon, from: 1)
        case .later: into(.later, from: TaskLists.week + 1)
        case .done: ["status": "done"]
        case .idea: ["status": "idea"]
        case .cancel: ["status": "cancelled"]
        case .tomorrow: task.values(due: day(1), calendar: calendar)
        case .week: task.values(due: day(7), calendar: calendar)
        case .month: task.values(due: day(30), calendar: calendar)
        }
        return RecordChange(task.record, values: values)
    }
}

extension PlanTask {
    /// Moves the day and an alert together, so the alert keeps its time.
    func values(due day: Date, calendar: Calendar = .current) -> [String: RecordValue] {
        var values: [String: RecordValue] = ["due": .text(PlanDate.text(day: day, calendar))]
        if let alert = remindAt { values["remind_at"] = .text("\(PlanDate.text(day: day, calendar))T\(PlanDate.text(time: alert, calendar))") }
        return values
    }
}

extension RecordBook {
    /// Moves all of these tasks or none, with one undo.
    @discardableResult
    public func move(_ tasks: [PlanTask], _ move: PlanMove, now: Date = .now, calendar: Calendar = .current) async -> Done? {
        await save(tasks.map { move.change($0, now: now, calendar: calendar) }, done: move.report(tasks))
    }

    /// - Parameter project: an empty name takes the project away.
    @discardableResult
    public func assign(_ tasks: [PlanTask], to project: String) async -> Done? {
        await save(tasks.map { RecordChange($0.record, values: ["project": .text(project)]) },
                   done: "\(project.isEmpty ? "No project" : project): \(tasks.count == 1 ? tasks[0].title : sjelCount(tasks.count, "task"))")
    }
}
