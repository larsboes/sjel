import Foundation

/// The job queue of the homelab: the answer of `GET /api/queue`. `web/README.md#live-dispatch` owns the format.
///
/// The copy on the device is never live. It still lists the jobs, for a screen that shows its age, and offers no action.
public struct HomelabQueue: HomelabAnswer, Equatable {
    public static let path = "api/queue", fileName = "queue.json"

    /// When the queue last wrote its state.
    public let savedAt: Date
    public let jobs: [Job]
    public let nodes: [Node]
    let checkedAt, expiresAt: Date
    let askedAt: Date?

    public enum Action: String, Sendable, CaseIterable { case cancel, retry }

    public struct Job: Decodable, Equatable, Sendable, Identifiable {
        public struct Waiting: Decodable, Equatable, Sendable { public let node, reason: String }
        public struct Estimate: Decodable, Equatable, Sendable {
            public let node: String
            public let startAt, endAt: Date
        }
        public let id, project, kind: String
        /// Such as `queued`, `running` or `failed`. A newer queue can send another one.
        public let state: String
        public let node: String?
        public let needs: [String]
        public let position: Int?
        public let waiting: [Waiting]
        public let submittedAt, startedAt, endedAt: Date?
        public let estimate: Estimate?
        public let reason: String
        /// What the queue allows now. Ask `HomelabQueue.actions(for:)`, which also knows whether the data is live.
        let actions: [String]

        /// The kind in words, such as `Train model`.
        public var title: String {
            let words = kind.replacing("-", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }

    public struct Node: Decodable, Equatable, Sendable, Identifiable {
        public let name: String
        /// `on`, `off` or `unknown`. `off` can also be a broken link.
        public let state: String
        public let blocked: String?
        public let load, temperatureC, freeMemoryMb: Double?
        public let threads: Double?
        let freshUntil: Date
        public var id: String { name }
    }

    /// A stale queue and a missing one throw `noData`, so the last jobs stay in the copy with their age.
    public static func read(_ data: Data, askedAt: Date?) throws(HomelabFailure) -> Self {
        struct Answer: Decodable {
            struct Queue: Decodable { let expiresAt: Date; let nodes: [Node]; let jobs: [Job] }
            let checkedAt, updatedAt: Date
            let queue: Queue?
        }
        guard let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else { throw .unreachable }
        if json is NSNull { throw .noData }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let answer = try? decoder.decode(Answer.self, from: data) else { throw .unsupported }
        guard let queue = answer.queue else { throw .noData }
        return Self(savedAt: answer.updatedAt, jobs: queue.jobs, nodes: queue.nodes, checkedAt: answer.checkedAt, expiresAt: queue.expiresAt, askedAt: askedAt)
    }

    // MARK: Time

    /// The clocks of the device and the server can differ, so the time since the question counts from the server's time.
    func serverTime(_ now: Date) -> Date { askedAt.map { checkedAt + now.timeIntervalSince($0) } ?? now }

    /// False for the copy, and for an answer that has expired since.
    public func isLive(now: Date = .now) -> Bool {
        guard let askedAt, now >= askedAt else { return false }
        return serverTime(now) <= expiresAt
    }

    /// Whether the figures of the machine count. Otherwise only its name is known.
    public func isKnown(_ node: Node, now: Date = .now) -> Bool { isLive(now: now) && node.state != "off" && serverTime(now) <= node.freshUntil }

    /// What the owner can do with a job. Nothing without live data.
    public func actions(for job: Job, now: Date = .now) -> [Action] {
        isLive(now: now) ? job.actions.compactMap(Action.init) : []
    }

    // MARK: Three levels of detail

    public struct Glance: Equatable, Sendable {
        public enum Tone: Sendable { case normal, attention, unknown }
        public let text: String
        public let tone: Tone
    }

    /// One line, such as `1 failed` or `3 running`. Nil when nothing runs, waits or needs attention.
    /// Without live data only the failed jobs count, because running and waiting ones have moved on since.
    public func glance(now: Date = .now) -> Glance? {
        let failed = needsOwner(now: now).count
        if failed > 0 { return Glance(text: "\(failed) failed", tone: .attention) }
        guard isLive(now: now) else { return Glance(text: "No live data", tone: .unknown) }
        let groups = groups(now: now)
        if !groups.running.isEmpty { return Glance(text: "\(groups.running.count) running", tone: .normal) }
        return groups.waiting.isEmpty ? nil : Glance(text: "\(groups.waiting.count) waiting", tone: .normal)
    }

    /// The few jobs that matter: the failed ones, then the running ones, then the waiting ones.
    public func short(limit: Int = 5, now: Date = .now) -> (jobs: [Job], hidden: Int) {
        let groups = groups(now: now), all = groups.failed + groups.running + groups.waiting
        return (Array(all.prefix(limit)), max(0, all.count - limit))
    }

    public struct Groups: Equatable, Sendable { public var failed: [Job] = [], running: [Job] = [], waiting: [Job] = [], finished: [Job] = [] }

    private static let failedFor: TimeInterval = 24 * 3600
    private static let failedStates: Set = ["failed", "timeout", "interrupted"]

    /// The complete list, by the rules of `group` in `web/src/lib/queue/view.ts`. A failure stays on top for a day, or until a newer
    /// job of the same project and kind passes.
    public func groups(now: Date = .now) -> Groups {
        let now = serverTime(now), repaired = repairs()
        var groups = Groups()
        for job in jobs {
            if job.state == "queued" { groups.waiting.append(job) }
            else if ["running", "cancelling"].contains(job.state) { groups.running.append(job) }
            else if Self.failedStates.contains(job.state) {
                let old = job.endedAt.map { now.timeIntervalSince($0) > Self.failedFor } ?? false
                if old || repaired(job) { groups.finished.append(job) } else { groups.failed.append(job) }
            } else if ["passed", "cancelled", "expired"].contains(job.state) || job.endedAt != nil { groups.finished.append(job) }
            else { groups.running.append(job) }
        }
        groups.failed = Self.latest(groups.failed)
        groups.finished = Self.latest(groups.finished)
        groups.waiting = Self.sorted(groups.waiting) { ($0.position ?? .max) < ($1.position ?? .max) }
        return groups
    }

    /// The failed jobs of the last day that nothing newer repaired, as on Home. One without any time would never leave, so it does not count.
    func needsOwner(now: Date) -> [Job] {
        let now = serverTime(now), repaired = repairs()
        return Self.latest(jobs.filter { job in
            guard Self.failedStates.contains(job.state), let time = job.endedAt ?? job.submittedAt else { return false }
            return now.timeIntervalSince(time) <= Self.failedFor && !repaired(job)
        })
    }

    /// An older input can pass later, so the time of the submission decides which job is newer.
    private func repairs() -> (Job) -> Bool {
        var passed: [[String]: Date] = [:]
        for job in jobs where job.state == "passed" { passed[[job.project, job.kind], default: job.age] = max(job.age, passed[[job.project, job.kind]] ?? job.age) }
        return { job in passed[[job.project, job.kind]].map { $0 > job.age } ?? false }
    }

    private static func latest(_ jobs: [Job]) -> [Job] { sorted(jobs) { ($0.endedAt ?? $0.age) > ($1.endedAt ?? $1.age) } }
    /// Equal jobs keep the order of the queue.
    private static func sorted(_ jobs: [Job], by before: (Job, Job) -> Bool) -> [Job] {
        jobs.enumerated().sorted { before($0.element, $1.element) || (!before($1.element, $0.element) && $0.offset < $1.offset) }.map(\.element)
    }

    // MARK: Texts

    /// The short text of a row, such as `about 10 min left`, and a second one for a place with more room.
    public func text(for job: Job, now: Date = .now) -> (main: String, more: String) {
        let now = serverTime(now), more = job.node.map { "on \($0)" } ?? ""
        switch job.state {
        case "queued":
            let why = job.waiting.first { $0.node == job.estimate?.node } ?? job.waiting.first
            let starts = job.estimate.map { $0.startAt > now ? "starts in \(Self.about($0.startAt.timeIntervalSince(now)))" : "starts about now" }
            return (why.map(Self.text) ?? (job.reason.isEmpty ? "Waiting" : job.reason), starts ?? "")
        case "running":
            if let end = job.estimate?.endAt, end > now { return ("\(Self.about(end.timeIntervalSince(now))) left", more) }
            return (job.startedAt.map { "for \(Self.duration(max(0, now.timeIntervalSince($0))))" } ?? "Running", more)
        default:
            let state = Self.states[job.state] ?? job.state
            return (job.endedAt.map { "\(state) \(Self.ago(now.timeIntervalSince($0)))" } ?? state, more)
        }
    }

    /// How much of a running job is done, from 0 to 1. Nil without an estimate, because nobody knows its end.
    public func progress(of job: Job, now: Date = .now) -> Double? {
        guard job.state == "running", let estimate = job.estimate, estimate.endAt > estimate.startAt else { return nil }
        return min(1, max(0, serverTime(now).timeIntervalSince(estimate.startAt) / estimate.endAt.timeIntervalSince(estimate.startAt)))
    }

    private static let states = ["running": "Running", "cancelling": "Cancelling", "passed": "Passed", "failed": "Failed", "interrupted": "Interrupted",
                                 "expired": "Expired", "cancelled": "Cancelled", "timeout": "Timed out"]
    private static let reasons = ["busy": "is busy", "off": "does not answer", "thermal": "is too warm", "memory": "is low on memory",
                                  "game": "runs a game", "ci": "runs CI", "battery": "is on battery"]
    private static func text(_ waiting: Job.Waiting) -> String { reasons[waiting.reason].map { "\(waiting.node) \($0)" } ?? "\(waiting.node): \(waiting.reason)" }

    private static func about(_ seconds: TimeInterval) -> String { seconds < 60 ? "less than 1 min" : "about \(duration(seconds))" }
    private static func ago(_ seconds: TimeInterval) -> String { seconds < 60 ? "\(max(0, Int(seconds))) s ago" : "\(duration(seconds)) ago" }
    private static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded()), hours = minutes / 60
        if minutes < 1 { return "less than 1 min" }
        if minutes < 60 { return "\(minutes) min" }
        if hours < 24 { return minutes % 60 == 0 ? "\(hours) h" : "\(hours) h \(minutes % 60) min" }
        return hours < 48 ? "1 day" : "\(hours / 24) days"
    }
}

private extension HomelabQueue.Job {
    var age: Date { submittedAt ?? endedAt ?? Date(timeIntervalSince1970: 0) }
}

/// Sends Retry and Cancel to the queue. Each call sends one request and never repeats it, because the first one can have worked.
public struct QueueControl: Sendable {
    public enum Problem: String, LocalizedError, Equatable, Sendable {
        case changed, unavailable, off, timeout, failed, noAccess
        /// No connection, or an answer that is not from the web app.
        case offline
        /// Nobody knows whether it happened. Load the queue again before the owner decides.
        public var isUncertain: Bool { self == .timeout || self == .offline }
        public var errorDescription: String? {
            switch self {
            case .changed: "The job changed in the meantime, so nothing was done."
            case .unavailable: "This is not possible for the job now."
            case .off: "The queue takes no actions now. Nothing was done."
            case .timeout: "No answer from the queue. The list shows whether it worked."
            case .failed: "The queue did not accept this."
            case .noAccess: "This device has no access to Sjel’s web app."
            case .offline: "No connection. The list shows whether it worked."
            }
        }
    }

    private let address: URL
    private let transport: RecordStore.Send

    public init(server: URL, send: RecordStore.Send? = nil) {
        address = server.appending(path: "api/queue/actions")
        // The server waits three seconds for the queue.
        transport = send ?? HomelabSession.send(timeout: 8)
    }

    /// Ask the owner first. The queue compares the state that the owner saw, so an action never hits a job that moved on.
    /// Without live data it sends nothing and throws `unavailable`.
    public func send(_ action: HomelabQueue.Action, _ job: HomelabQueue.Job, in queue: HomelabQueue, now: Date = .now) async throws(Problem) {
        guard queue.actions(for: job, now: now).contains(action) else { throw .unavailable }
        var request = URLRequest(url: address)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Sjel")
        request.httpBody = try? JSONEncoder().encode(["id": job.id, "expected": job.state, "action": action.rawValue])
        struct Answer: Decodable { let ok: Bool?; let error: String? }
        guard let (data, response) = try? await transport(request), let status = (response as? HTTPURLResponse)?.statusCode else { throw .offline }
        if status == 403 { throw .noAccess }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw .offline }
        if status == 200, answer.ok == true { return }
        throw answer.error.flatMap(Problem.init) ?? .failed
    }
}
