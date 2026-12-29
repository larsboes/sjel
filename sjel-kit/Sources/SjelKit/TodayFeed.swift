import Foundation
import Observation

/// The homelab's part of Today: the answer of `GET /api/today`, whose format `web/README.md` owns.
/// The same format is saved on the device.
public struct TodayFeed: HomelabAnswer, Codable, Equatable {
    public static let path = "api/today", fileName = "today.json"
    /// The format that this app reads.
    public static let format = 1

    public enum State: String, Codable, Sendable {
        case ok, old, missing
        /// A state from a newer web app says nothing about the data, so it never counts as good.
        public init(from decoder: any Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .missing
        }
    }

    public struct Source<Item: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
        public var state: State
        /// When the source was measured.
        public var at: Date?
        /// Nil when nobody knows them. An empty list means that there are none.
        public var items: [Item]?
        /// The number of all, when `items` holds only the first ones.
        public var count: Int?
        /// The source has gaps, so something can be missing in `items`.
        public var partial: Bool?
        /// The day of the calendar, `YYYY-MM-DD` in Berlin.
        public var date: String?

        public init(state: State = .ok, at: Date? = nil, items: [Item]? = nil, count: Int? = nil, partial: Bool? = nil, date: String? = nil) {
            (self.state, self.at, self.items, self.count, self.partial, self.date) = (state, at, items, count, partial, date)
        }

        /// The items that the device already had stay, as old ones, when the new answer does not know them.
        func over(_ saved: Self?) -> Self {
            guard items == nil, var kept = saved, kept.items != nil else { return self }
            kept.state = .old
            return kept
        }
    }

    public struct Event: Codable, Sendable, Equatable {
        public var title: String
        public var start: Date
        public var end: Date
        public var allDay: Bool
        public init(title: String, start: Date, end: Date, allDay: Bool = false) {
            (self.title, self.start, self.end, self.allDay) = (title, start, end, allDay)
        }
        enum CodingKeys: String, CodingKey { case title, start, end, allDay = "all_day" }

        /// All-day events first, then by time. An event that lies in two calendars counts once.
        static func inOrder(_ events: [Event]) -> [Event] {
            events.sorted { ($0.allDay ? 0 : 1, $0.start, $0.title) < ($1.allDay ? 0 : 1, $1.start, $1.title) }
                .reduce(into: []) { if $0.last != $1 { $0.append($1) } }
        }
    }

    public struct Task: Codable, Sendable, Equatable, Identifiable {
        public var title: String
        public var project: String
        /// Opens the note in Obsidian.
        public var url: URL?
        /// `YYYY-MM-DD`
        public var due: String?
        public var doing: Bool
        public var id: String { url?.absoluteString ?? "\(project)/\(title)" }
        /// The note's path in the vault. Nil unless the link names a note in a task folder of `Projects/`.
        public var note: String? {
            guard let url, url.scheme == "obsidian",
                  let file = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "file" })?.value else { return nil }
            let parts = file.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.first == "Projects", parts.dropFirst(2).dropLast().contains("Tasks"), file.hasSuffix(".md"),
                  parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else { return nil }
            return file
        }
        public init(title: String, project: String, url: URL? = nil, due: String? = nil, doing: Bool = false) {
            (self.title, self.project, self.url, self.due, self.doing) = (title, project, url, due, doing)
        }
    }

    public struct Decision: Codable, Sendable, Equatable {
        public var id, title, detail: String
        public var urgent: Bool
        /// What the owner can answer here. Nil when the decision needs the Mac.
        public var answers: [Answer]?
        /// What the answer is about. The homelab refuses an answer to other evidence.
        public var evidence: String?
        public init(id: String, title: String, detail: String = "", urgent: Bool = false, answers: [Answer]? = nil, evidence: String? = nil) {
            (self.id, self.title, self.detail, self.urgent, self.answers, self.evidence) = (id, title, detail, urgent, answers, evidence)
        }
    }

    /// One possible answer to a decision, such as Confirm. The Mac applies it.
    public struct Answer: Codable, Sendable, Equatable, Identifiable {
        public var id, label, effect: String
        public init(id: String, label: String, effect: String = "") { (self.id, self.label, self.effect) = (id, label, effect) }
    }

    public struct Job: Codable, Sendable, Equatable {
        public var id, title, detail: String
        public var endedAt: Date?
        public init(id: String, title: String, detail: String = "", endedAt: Date? = nil) {
            (self.id, self.title, self.detail, self.endedAt) = (id, title, detail, endedAt)
        }
        enum CodingKeys: String, CodingKey { case id, title, detail, endedAt = "ended_at" }
    }

    public struct Node: Codable, Sendable, Equatable {
        public var name: String
        /// `on`, `off` or `unknown`. `off` can also be a broken link.
        public var state: String
        public var blocked: String?
        public var temperature: Int?
        public var hot: Bool
        public init(name: String, state: String = "on", blocked: String? = nil, temperature: Int? = nil, hot: Bool = false) {
            (self.name, self.state, self.blocked, self.temperature, self.hot) = (name, state, blocked, temperature, hot)
        }
    }

    public struct Services: Codable, Sendable, Equatable {
        public struct Service: Codable, Sendable, Equatable {
            public var name: String
            public var active: Bool
        }
        public struct Backup: Codable, Sendable, Equatable {
            public var name: String
            public var at: Date?
            public var old: Bool
        }
        public var state: State
        public var at: Date?
        public var failed: Int?
        public var items: [Service]?
        public var backups: [Backup]
        public init(state: State = .missing, at: Date? = nil, failed: Int? = nil, items: [Service]? = nil, backups: [Backup] = []) {
            (self.state, self.at, self.failed, self.items, self.backups) = (state, at, failed, items, backups)
        }
    }

    public var schema = TodayFeed.format
    public var savedAt: Date
    public var calendar: Source<Event>
    public var tasks: Source<Task>
    public var decisions: Source<Decision>
    public var jobs: Source<Job>
    public var nodes: Source<Node>
    public var services: Services
    /// Suite names from the last full run. Earlier servers omit this source.
    public var nightly: Source<String>?

    public init(savedAt: Date, calendar: Source<Event> = .init(state: .missing), tasks: Source<Task> = .init(state: .missing),
                decisions: Source<Decision> = .init(state: .missing), jobs: Source<Job> = .init(state: .missing),
                nodes: Source<Node> = .init(state: .missing), services: Services = .init(), nightly: Source<String>? = nil) {
        (self.savedAt, self.calendar, self.tasks, self.decisions) = (savedAt, calendar, tasks, decisions)
        (self.jobs, self.nodes, self.services) = (jobs, nodes, services)
        self.nightly = nightly
    }

    enum CodingKeys: String, CodingKey { case schema, savedAt = "saved_at", calendar, tasks, decisions, jobs, nodes, services, nightly }

    /// Machines and services change by the minute, so their old figures go. The owner's lists stay, with their age.
    func over(_ saved: TodayFeed?) -> TodayFeed {
        var next = self
        next.calendar = calendar.over(saved?.calendar)
        next.tasks = tasks.over(saved?.tasks)
        next.decisions = decisions.over(saved?.decisions)
        next.jobs = jobs.over(saved?.jobs)
        if let prior = saved?.nightly {
            next.nightly = (nightly ?? Source<String>(state: .missing)).over(prior)
        }
        return next
    }

    public static func read(_ data: Data, askedAt: Date?) throws(HomelabFailure) -> Self { try decode(Self.self, schema: format, from: data) }

    /// The file holds the joined lists, so they also survive the next answer without them.
    public func kept(over saved: Self?, data: Data) throws -> (answer: Self, file: Data) {
        let feed = over(saved)
        return (feed, try Self.encoder.encode(feed))
    }

    /// Without the tasks that the owner finished here, until the homelab knows it too.
    public func hiding(tasks hidden: Set<String>) -> TodayFeed {
        guard let items = tasks.items, items.contains(where: { hidden.contains($0.id) }) else { return self }
        var next = self
        let kept = items.filter { !hidden.contains($0.id) }
        next.tasks.items = kept
        next.tasks.count = tasks.count.map { max($0 - (items.count - kept.count), kept.count) }
        return next
    }

    /// Without the decisions that the owner answered here, until the homelab's list knows it.
    public func hiding(decisions hidden: Set<String>) -> TodayFeed {
        guard let items = decisions.items, items.contains(where: { hidden.contains($0.id) }) else { return self }
        var next = self
        let kept = items.filter { !hidden.contains($0.id) }
        next.decisions.items = kept
        next.decisions.count = decisions.count.map { max($0 - (items.count - kept.count), kept.count) }
        return next
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }
}

/// What Today loads from the homelab.
public typealias TodayFeedModel = SavedAnswerModel<TodayFeed>

extension SavedAnswerModel where Answer == TodayFeed {
    public var feed: TodayFeed? { answer }
}
