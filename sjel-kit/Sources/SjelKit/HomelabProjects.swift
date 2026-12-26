import Foundation

/// The answer of `GET /api/projects`: every project with its updates, findings and tasks. `web/README.md#projects` owns the format.
public struct HomelabProjects: HomelabAnswer, Decodable, Equatable {
    public static let path = "api/projects", fileName = "projects.json"

    public let savedAt: Date
    public let sources: [HomelabSource]
    public let projects: [Project]

    /// Nil when nobody measured it.
    public let security: Security?
    /// Findings outside the projects, such as in a Homebrew package. Nil when nobody measured them.
    public let otherFindings: [HomelabFinding]?

    public struct Project: Decodable, Equatable, Sendable, Identifiable {
        /// Such as `own/data-kit`.
        public let name: String
        /// The folder of the project. Empty for a project beside the folders.
        public let group: String
        public let technologies, packages: Int
        /// How its updates are applied. Empty when the scan does not say.
        public let policy: String
        /// Nil when nobody measured them. An empty list means that there are none. The same is true for `findings` and `tasks`.
        public let updates: [Update]?
        public let findings: Findings?
        /// In the order of Home: overdue first, then by priority.
        public let tasks: [Task]?
        public var id: String { name }
        /// The name without its folder.
        public var title: String { !group.isEmpty && name.hasPrefix(group + "/") ? String(name.dropFirst(group.count + 1)) : name }

        public var isUrgent: Bool { findings?.items.contains(where: \.urgent) == true || updates?.contains { $0.needsYou && $0.severity == "critical" } == true }
        /// An urgent finding, or an update that no rule applies.
        public var needsYou: Bool { isUrgent || updates?.contains(where: \.needsYou) == true }
    }

    public struct Update: Decodable, Equatable, Sendable {
        public let package, current, latest, severity, vuln, reason: String
        /// Who acts on it, as a label such as `Needs you`.
        public let route: String
        public let needsYou: Bool
        enum CodingKeys: String, CodingKey { case package, current, latest, severity, vuln, reason, route, needsYou = "needs_you" }
    }

    public struct Findings: Decodable, Equatable, Sendable {
        /// All findings. `items` can hold fewer, because the scan does not name every package here.
        public let count: Int
        /// The urgent ones first.
        public let items: [HomelabFinding]
    }

    /// The last scan, as the Security page of the web app shows it.
    public struct Security: Decodable, Equatable, Sendable {
        public struct Decision: Decodable, Equatable, Sendable, Identifiable {
            public let id, target, title, why: String
            /// For a terminal on the Mac, or empty.
            public let command: String
            public let urgent: Bool
        }
        /// One update for all projects that need it.
        public struct Fix: Decodable, Equatable, Sendable, Identifiable {
            public let package, current, latest, severity, reason: String
            public let projects: [String]
            public var id: String { "\(package)@\(latest)" }
        }
        public let headline: String
        /// What the scan did not cover, or empty. Then a short list is no proof that nothing else is open.
        public let gap: String
        public let urgent: Bool
        public let decisions: [Decision]
        /// Updates that no rule applies, and those that wait for somebody else.
        public let fixes, waiting: [Fix]
        /// How many updates apply themselves, and how many are only reported.
        public let automatic, reported: Int

        public var count: Int { decisions.count + fixes.count }
        /// One line, such as `3 need you`. Nil when nothing does.
        public var glance: String? { needYou(count) }
    }

    public struct Task: Decodable, Equatable, Sendable, Identifiable {
        public let title: String
        /// Opens the note in Obsidian.
        public let url: URL
        /// `YYYY-MM-DD`
        public let due: String?
        public let doing: Bool
        public var id: URL { url }
    }

    enum CodingKeys: String, CodingKey { case savedAt = "saved_at", sources, projects, security, otherFindings = "other_findings" }

    public static func read(_ data: Data, askedAt: Date?) throws(HomelabFailure) -> Self { try decode(Self.self, schema: 1, from: data) }

    /// Every finding that names its package, in the projects and beside them, the worst first.
    public var findings: [HomelabFinding] {
        (projects.flatMap { $0.findings?.items ?? [] } + (otherFindings ?? [])).enumerated()
            .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element)
    }

    // MARK: Three levels of detail

    /// One line, such as `2 need you`. Nil when nothing needs attention.
    public var glance: String? { needYou(projects.count(where: \.needsYou)) }

    /// The projects that need the owner, the urgent ones first.
    public func short(limit: Int = 5) -> (projects: [Project], hidden: Int) {
        let all = projects.filter(\.isUrgent) + projects.filter { $0.needsYou && !$0.isUrgent }
        return (Array(all.prefix(limit)), max(0, all.count - limit))
    }

    public enum Filter: String, Sendable, CaseIterable { case all, updates, findings, tasks }

    /// The complete list by group, in the order of the answer. Every word of the search must occur in the name.
    public func groups(search: String = "", filter: Filter = .all) -> [(name: String, projects: [Project])] {
        let words = search.lowercased().split(whereSeparator: \.isWhitespace)
        let shown = projects.filter { project in
            let name = project.name.lowercased()
            let fits = switch filter {
            case .all: true
            case .updates: project.updates?.isEmpty == false
            case .findings: (project.findings?.count ?? 0) > 0
            case .tasks: project.tasks?.isEmpty == false
            }
            return fits && words.allSatisfy { name.contains($0) }
        }
        var names: [String] = []
        for project in shown where !names.contains(project.group) { names.append(project.group) }
        return names.map { name in (name, shown.filter { $0.group == name }) }
    }
}

private func needYou(_ count: Int) -> String? { count == 0 ? nil : count == 1 ? "1 needs you" : "\(count) need you" }
