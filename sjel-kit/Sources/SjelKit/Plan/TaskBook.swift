import Foundation

/// The lists of the task screen, worked out from the records.
public struct TaskLists: Equatable, Sendable {
    /// The days that count as next.
    static let week = 7
    /// Late, due today, in progress or with the priority now.
    public var now: [PlanTask] = []
    /// Due within a week or with the priority soon.
    public var next: [PlanTask] = []
    public var later: [PlanTask] = []
    public var ideas: [PlanTask] = []
    /// The last ones first.
    public var closed: [PlanTask] = []

    public init(_ records: [SharedRecord], now date: Date, calendar: Calendar = .current, search: String = "", project: String? = nil) {
        let words = search.lowercased().split(whereSeparator: \.isWhitespace)
        let all = records.compactMap { PlanTask($0, calendar: calendar) }.filter { task in
            let text = [task.title, task.project, task.record.text, task.record.fields["summary"]?.text ?? ""].joined(separator: "\n").lowercased()
            return (project == nil || task.project == project) && words.allSatisfy { text.contains($0) }
        }
        let today = calendar.startOfDay(for: date)
        let week = calendar.date(byAdding: .day, value: Self.week, to: today)!
        for task in PlanTask.inOrder(all.filter(\.state.isActive), now: date, calendar: calendar) {
            if task.state == .doing || task.priority == .now || task.due.map({ $0 <= today }) ?? false { now.append(task) }
            else if task.priority == .soon || task.due.map({ $0 <= week }) ?? false { next.append(task) }
            else { later.append(task) }
        }
        ideas = all.filter { $0.state == .idea }
        closed = all.filter(\.state.isClosed).sorted { ($0.closedOn ?? .distantPast, $1.title) > ($1.closedOn ?? .distantPast, $0.title) }
    }

    /// The tasks of **Later** by project, in the order of the names. The ones without a project come last.
    public var laterByProject: [(project: String, tasks: [PlanTask])] {
        Dictionary(grouping: later, by: \.project).map { (project: $0.key, tasks: $0.value) }
            .sorted { $0.project.isEmpty != $1.project.isEmpty ? $1.project.isEmpty : $0.project.localizedStandardCompare($1.project) == .orderedAscending }
    }
    /// A day is a decision already, so only the tasks without one wait for an answer.
    public var unsorted: [PlanTask] { later.filter { $0.due == nil } }

    public var isEmpty: Bool { now.isEmpty && next.isEmpty && later.isEmpty && ideas.isEmpty && closed.isEmpty }
    public static func projects(_ records: [SharedRecord]) -> [String] {
        Set(records.compactMap { PlanTask($0) }.filter { !$0.state.isClosed }.map(\.project)).subtracting([""]).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

extension RecordBook {
    public func move(_ task: PlanTask, to state: PlanTask.State) async {
        let word = switch state {
        case .done: "Done"
        case .idea: "Idea again"
        case .open: task.state == .idea ? "A task now" : "Open again"
        case .doing: "Started"
        case .cancelled: "Cancelled"
        }
        await save(task.record, values: ["status": .text(state.rawValue)], done: "\(word): \(task.title)")
    }

    public func postpone(_ task: PlanTask, to day: Date, calendar: Calendar = .current) async {
        await save(task.record, values: task.values(due: day, calendar: calendar), done: "\(PlanDate.label(day, now: .now, calendar)): \(task.title)")
    }

    /// - Parameter project: the project on the screen. A name in the text wins.
    public func capture(_ capture: PlanCapture, as kind: PlanCapture.Kind, in project: String? = nil, calendar: Calendar = .current) async -> Bool {
        var values = capture.values(kind, calendar: calendar)
        if let project, values["project"] == nil { values["project"] = .text(project) }
        return await add(name: capture.recordName, values: values, done: "\(kind == .idea ? "Idea" : "Task") saved: \(capture.recordName)")
    }
}

extension PlanCapture {
    /// A name of a record has no signs of a link and a length limit in the web app.
    public var recordName: String { Self.recordName(title) }
    static func recordName(_ text: String) -> String {
        String(text.map { "[]|#^\n\r".contains($0) ? " " : $0 }.prefix(200)).split(separator: " ").joined(separator: " ")
    }
}
