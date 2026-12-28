import Foundation
import RoomsKit

struct TodayTask: Identifiable, Sendable {
    let title: String
    let project: String
    let url: URL
    let relativePath: String
    let priority: Int
    var due: Date?
    var doing: Bool
    var id: URL { url }

    func deadline(now: Date, calendar: Calendar = .current) -> String? {
        guard let due else { return nil }
        if calendar.isDate(due, inSameDayAs: now) { return "Today" }
        let label = due.formatted(.dateTime.month(.abbreviated).day())
        return due < calendar.startOfDay(for: now) ? "Overdue · \(label)" : label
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
