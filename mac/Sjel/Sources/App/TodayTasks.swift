import Foundation
import RoomsKit
import SjelKit

struct TodayTask: Identifiable, Sendable {
    let title: String
    let project: String
    let url: URL
    let relativePath: String
    let priority: Int
    var due: Date?
    var doing: Bool
    /// The record in the web app. Nil for a note of the vault.
    var record: SharedRecord?
    var id: URL { url }
    /// Names the task in the list of snoozed tasks, which has commas between its entries. Two records can have one name.
    var snoozeID: String { "task:" + (record?.id ?? relativePath) }

    func deadline(now: Date, calendar: Calendar = .current) -> String? {
        guard let due else { return nil }
        if calendar.isDate(due, inSameDayAs: now) { return "Today" }
        let label = due.formatted(.dateTime.month(.abbreviated).day())
        return due < calendar.startOfDay(for: now) ? "Overdue · \(label)" : label
    }

    /// The task notes of the vault with the open tasks of the web app, from the copy on this Mac. Nil without the Projects folder.
    static func all(root: URL, store: RecordStore?, app: URL?) async -> [Self]? {
        async let notes = Task.detached(priority: .userInitiated) { load(root: root) }.value
        var records: [Self] = []
        if let store, let app {
            records = ((try? await store.records(.tasks)) ?? []).compactMap { Self(record: $0, app: app) }
        }
        return await notes.map { ($0 + records).sorted(by: rank(day: Calendar.current.startOfDay(for: .now))) }
    }

    /// Follow the personal vault's Task rules. Only task folders contain actionable notes.
    static func load(root: URL, now: Date = .now, calendar: Calendar = .current) -> [Self]? {
        let projects = root.appending(path: "Projects", directoryHint: .isDirectory)
        guard let entries = FileManager.default.enumerator(
            at: projects, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return nil }
        let day = calendar.startOfDay(for: now)
        let date = dayFormatter(calendar)
        var priorities: [String: Int] = [:]
        var found: [Self] = []
        func fields(_ file: URL) -> [String: String]? {
            guard (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            guard let head = try? handle.read(upToCount: 8192) else { return nil }
            return Frontmatter.fields(String(decoding: head, as: UTF8.self))
        }
        for case let file as URL in entries {
            if Task.isCancelled { return nil }
            if ["Archive", "Assets", "Documents", "Sources"].contains(file.lastPathComponent) {
                entries.skipDescendants()
                continue
            }
            guard file.pathExtension == "md" else { continue }
            let parts = file.pathComponents.suffix(entries.level)
            // A project can be inside another one, so its folder is the one that holds `Tasks`.
            guard let tasks = parts.dropFirst().dropLast().firstIndex(of: "Tasks"), let project = parts[..<tasks].last,
                  let values = fields(file), values["type"] == "task",
                  let status = values["status"], ["open", "doing"].contains(status) else { continue }
            let home = parts[..<tasks].joined(separator: "/")
            if priorities[home] == nil {
                let owner = projects.appending(path: home).appending(path: project + ".md")
                priorities[home] = fields(owner)?["priority"].flatMap(Int.init) ?? 3
            }
            let priority = values["priority"].flatMap(Int.init) ?? priorities[home] ?? 3
            found.append(Self(
                title: file.deletingPathExtension().lastPathComponent, project: project, url: file,
                relativePath: "Projects/" + parts.joined(separator: "/"),
                priority: (1...3).contains(priority) ? priority : 3,
                due: values["due"].flatMap(date.date(from:)), doing: status == "doing"
            ))
        }
        return found.sorted(by: rank(day: day))
    }

    /// Home's order (`Tasks.base`): overdue first, then priority, then the due date.
    static func rank(day: Date) -> (Self, Self) -> Bool {
        { a, b in
            let lhs = a.due ?? .distantFuture
            let rhs = b.due ?? .distantFuture
            if (lhs < day) != (rhs < day) { return lhs < day }
            if a.priority != b.priority { return a.priority < b.priority }
            if lhs != rhs { return lhs < rhs }
            if a.doing != b.doing { return a.doing }
            return a.relativePath < b.relativePath
        }
    }

    /// The vault's `due:` format.
    static func dayFormatter(_ calendar: Calendar = .current) -> DateFormatter {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.calendar = Calendar(identifier: .gregorian)
        date.timeZone = calendar.timeZone
        date.dateFormat = "yyyy-MM-dd"
        return date
    }
}

extension TodayTask {
    /// Nil for a finished task. `web/README.md#tasks` owns the fields.
    init?(record: SharedRecord, app: URL) {
        let status = record.fields["status"]?.text ?? "open"
        guard status == "open" || status == "doing" else { return nil }
        let project = record.fields["project"]?.text ?? ""
        self.init(
            title: record.name, project: project, url: app.appending(path: "tasks/\(record.id)"),
            relativePath: "\(project)/\(record.name)",
            priority: ["now": 1, "soon": 2][record.fields["priority"]?.text ?? ""] ?? 3,
            due: record.fields["due"]?.text.flatMap(Self.dayFormatter().date(from:)), doing: status == "doing", record: record
        )
    }

    typealias Undo = @Sendable () async throws -> Void

    /// Saves `status` and `due` where the task lives. Returns what takes the change back.
    func save(_ changes: TaskNoteEdit.Fields, store: RecordStore?) async throws -> Undo {
        let expected = shown(changes.keys)
        guard let record else {
            let url = url
            let write: @Sendable (TaskNoteEdit.Fields, TaskNoteEdit.Fields) async throws -> TaskNoteEdit.Fields = { new, old in
                try await Task.detached(priority: .userInitiated) { try TaskNoteEdit.apply(new, expecting: old, to: url) }.value
            }
            let previous = try await write(changes, expected)
            return { _ = try await write(previous, changes) }
        }
        guard let store else { throw RecordStore.Failure.unreachable }
        switch try await store.change(.tasks, [RecordChange(record, values: changes.mapValues(RecordValue.text))]) {
        case .saved(let batch):
            // Without a batch nothing was different.
            return { if !batch.isEmpty, try await store.undo(.tasks, batch: batch) > 0 { throw RecordStore.Failure.stale } }
        case .waiting:
            // It can be on its way by then, so the way back starts from the newest copy.
            return {
                guard let now = try await store.records(.tasks).first(where: { $0.id == record.id }) else { throw RecordStore.Failure.stale }
                _ = try await store.change(.tasks, [RecordChange(now, values: expected.mapValues(RecordValue.text))])
            }
        }
    }

    /// The values as Today shows them, in the spelling of the note and of the record.
    private func shown(_ keys: some Sequence<String>) -> TaskNoteEdit.Fields {
        keys.reduce(into: [:]) { fields, key in
            switch key {
            case "status": fields[key] = doing ? "doing" : "open"
            case "due": fields[key] = due.map { Self.dayFormatter().string(from: $0) } ?? ""
            default: break
            }
        }
    }
}
