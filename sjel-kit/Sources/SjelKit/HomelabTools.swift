import Foundation

/// The technologies, packages and repositories, each with its details: the answer of `GET /api/tools`. `web/README.md#tools` owns the format.
public struct HomelabTools: HomelabAnswer, Decodable, Equatable {
    public static let path = "api/tools", fileName = "tools.json"

    public let savedAt: Date
    public let sources: [HomelabSource]
    /// Nil when nobody knows them. The same is true for `packages` and `repositories`.
    public let technologies: [Technology]?
    /// What most projects use comes first, in `repositories` too.
    public let packages: [Package]?
    public let repositories: [Repository]?
    enum CodingKeys: String, CodingKey { case savedAt = "saved_at", sources, technologies, packages, repositories }

    /// Another technology. Only a `known` one has details here.
    public struct Reference: Decodable, Equatable, Sendable {
        public let name: String
        /// No note states it.
        public let inferred: Bool
        public let known: Bool
    }

    public struct Technology: Decodable, Equatable, Sendable, Identifiable {
        public struct Project: Decodable, Equatable, Sendable, Identifiable {
            public let name: String
            /// One line per package and version.
            public let uses: [String]
            public var id: String { name }
        }
        public let name, area, use, because, `where`, installed: String
        /// The path in the vault, without an extension.
        public let note: String
        /// `adopt`, `trial`, `assess`, `hold`, or empty.
        public let verdict: String
        /// The owner has not confirmed the verdict.
        public let proposed: Bool
        public let insteadOf, connectsTo: [Reference]
        /// Such as `npm:svelte`.
        public let packages: [String]
        /// Web addresses only.
        public let links: [String]
        public let projects: [Project]
        /// The worst first.
        public let findings: [HomelabFinding]
        public var id: String { name }
        enum CodingKeys: String, CodingKey {
            case name, area, use, because, `where`, installed, note, verdict, proposed, packages, links, projects, findings
            case insteadOf = "instead_of", connectsTo = "connects_to"
        }
    }

    public struct Package: Decodable, Equatable, Sendable, Identifiable {
        public struct Use: Decodable, Equatable, Sendable { public let by, version: String }
        public let id, name: String
        /// A label such as `PyPI`.
        public let kind: String
        public let description, repository, technology, verdict: String
        public let findings, urgent: Int
        /// By a project, or by `This Mac`.
        public let uses: [Use]
    }

    public struct Repository: Decodable, Equatable, Sendable, Identifiable {
        /// `owner/name` on GitHub.
        public let name: String
        public let description, language, verdict, radar, technology: String
        public let topics, usedBy: [String]
        public let stars: Int
        public let archived, `private`, starred, own, forked, contributed: Bool
        public var id: String { name }
        enum CodingKeys: String, CodingKey {
            case name, description, language, verdict, radar, technology, topics, stars, archived, `private`, starred, own, forked, contributed, usedBy = "used_by"
        }
    }

    public static func read(_ data: Data, askedAt: Date?) throws(HomelabFailure) -> Self { try decode(Self.self, schema: 1, from: data) }

    // MARK: Lists, with the filters of the web app

    public func technology(_ name: String) -> Technology? { technologies?.first { $0.name == name } }

    /// By area, in the order of the notes. An empty verdict shows all.
    public func areas(search: String = "", verdict: String = "") -> [(name: String, technologies: [Technology])] {
        let matches = WordMatch(search)
        let shown = (technologies ?? []).filter { (verdict.isEmpty || $0.verdict == verdict) && matches([$0.name, $0.use] + $0.insteadOf.map(\.name)) }
        var names: [String] = []
        for one in shown where !names.contains(one.area) { names.append(one.area) }
        return names.map { name in (name, shown.filter { $0.area == name }) }
    }

    public enum PackageFilter: String, Sendable, CaseIterable { case all, findings, undecided }

    /// - Parameters:
    ///   - kind: one of the `kind` labels, or empty for all.
    ///   - user: a project or `This Mac`, or empty for all.
    public func packages(search: String = "", filter: PackageFilter = .all, kind: String = "", user: String = "") -> [Package] {
        let matches = WordMatch(search)
        return Self.namesFirst((packages ?? []).filter { one in
            let fits = switch filter {
            case .all: true
            case .findings: one.findings > 0
            case .undecided: one.verdict.isEmpty
            }
            return fits && (kind.isEmpty || one.kind == kind) && (user.isEmpty || one.uses.contains { $0.by == user })
                && matches([one.name, one.id, one.description, one.repository, one.technology])
        }, matches, \.name)
    }

    public enum RepositoryFilter: String, Sendable, CaseIterable { case all, used, undecided, unused, own, forked, contributed, judged }

    public func repositories(search: String = "", filter: RepositoryFilter = .all) -> [Repository] {
        let matches = WordMatch(search)
        return Self.namesFirst((repositories ?? []).filter { one in
            let isUsed = !one.usedBy.isEmpty, isJudged = !one.verdict.isEmpty || !one.radar.isEmpty
            let fits = switch filter {
            case .all: true
            case .used: isUsed
            case .undecided: isUsed && !isJudged
            case .unused: one.starred && !isUsed
            case .own: one.own
            case .forked: one.forked
            case .contributed: one.contributed
            case .judged: isJudged
            }
            return fits && matches([one.name, one.description, one.language, one.technology] + one.topics)
        }, matches, \.name)
    }

    /// A match in the name comes before a match in another text.
    private static func namesFirst<Row>(_ rows: [Row], _ matches: WordMatch, _ name: (Row) -> String) -> [Row] {
        rows.filter { matches([name($0)]) } + rows.filter { !matches([name($0)]) }
    }
}
