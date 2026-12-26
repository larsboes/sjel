import Foundation

/// One ranked row of `decisions.json` `action_items`: the scan's verdict-aware, noise-filtered queue.
struct SecurityDigestItem: Decodable, Equatable, Sendable {
    let id: String?
    /// The scan's reason, for example `verdict-expired` from `check_verdicts` in `security/triage.py`.
    var kind: String?
    var stableID: String { id ?? "\(target)|\(title)" }
    let target: String
    let title: String
    let why: String
    let actionCommand: String
    let score: Int
    let hardGate: Bool
    let autoFixable: Bool
    /// What the scan lets the owner answer at once, such as Confirm. Nil when the item needs a verdict.
    var answers: [Answer]?
    /// What the answer is about. `remediate.py answer` refuses other evidence.
    var evidence: String?

    struct Answer: Decodable, Equatable, Sendable, Identifiable { let id, label, effect: String }
}

/// The decision part of `decisions.json`, the snapshot `security/report.py` publishes.
/// Both Needs You and the local assistant read the same verdict-aware queue.
struct SecurityDigestSummary: Decodable, Equatable, Sendable {
    private struct Candidate: Decodable, Equatable, Sendable {}
    private struct LeftOut: Decodable { let target, reason: String }

    static let fileName = "decisions.json"
    /// `SCHEMA` in `security/report.py`. Any other version, or none, is rejected.
    static let supportedSchema = 2

    let schemaVersion: Int
    let generation: String?
    let scopeTimes: [String: TimeInterval]
    let scanErrors: Int
    let status: String
    let headline: String
    let shouldNotify: Bool
    let actionableCount: Int
    let autoHardenCount: Int
    let suppressedTotal: Int
    let untriagedPublicRepoSecrets: Int
    let items: [SecurityDigestItem]
    /// Why a target has no item, by target name. Empty for a file from before the scan wrote reasons.
    let leftOutReasons: [String: String]

    /// The item with this id. Nil when several items share it, because an action could reach the wrong one.
    func item(id: String) -> SecurityDigestItem? {
        let matches = items.filter { $0.stableID == id }
        return matches.count == 1 ? matches[0] : nil
    }

    var isComplete: Bool {
        guard actionableCount == items.count else { return false }
        switch status {
        case "clean": return true
        case "attention", "urgent": return actionableCount > 0
        default: return false
        }
    }

    // Daily scans can miss one run while the laptop sleeps.
    static let maximumScopeAge: TimeInterval = 48 * 3600

    /// `scope_times` keys from `security/report.py` and the words the UI uses for them.
    static let scopes = [("repos", "projects"), ("apps", "apps"), ("installed", "packages"), ("posture", "Mac settings")]

    /// The scope checked longest ago, with nil for a scope that has no time yet.
    /// A targeted rescan updates the overall `scanned` time but no scope time.
    var oldestScope: (label: String, date: Date?)? {
        let dated = Self.scopes.map { key, label in (label: label, date: scopeTimes[key].map(Date.init(timeIntervalSince1970:))) }
        return dated.first { $0.date == nil } ?? dated.min { $0.date! < $1.date! }
    }

    func coverageIssue(now: Date = .now) -> String? {
        guard isComplete else { return "The decision list is incomplete." }
        guard items.allSatisfy({ $0.id?.isEmpty == false }), Set(items.map(\.stableID)).count == items.count else { return "The decision identifiers are incomplete." }
        guard generation?.isEmpty == false, scanErrors == 0 else { return "The scanner reported gaps." }
        let stale = Self.scopes.compactMap { key, label -> String? in
            guard let stamp = scopeTimes[key], (0...Self.maximumScopeAge).contains(now.timeIntervalSince1970 - stamp) else { return label }
            return nil
        }
        return stale.isEmpty ? nil : "Missing or older than two days: " + stale.joined(separator: ", ") + "."
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, scopeTimes, generation, scanErrors
        case status, headline, shouldNotify, actionableCount, autoHardenCandidates
        case suppressedTotal, untriagedPublicRepoSecrets, actionItems, leftOut
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try data.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == Self.supportedSchema else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: data, debugDescription: "Unsupported decision snapshot version.")
        }
        generation = try data.decodeIfPresent(String.self, forKey: .generation)
        scopeTimes = try data.decodeIfPresent([String: TimeInterval].self, forKey: .scopeTimes) ?? [:]
        scanErrors = try data.decode(Int.self, forKey: .scanErrors)
        actionableCount = try data.decode(Int.self, forKey: .actionableCount)
        status = try data.decodeIfPresent(String.self, forKey: .status) ?? "unknown"
        headline = try data.decodeIfPresent(String.self, forKey: .headline) ?? ""
        shouldNotify = try data.decodeIfPresent(Bool.self, forKey: .shouldNotify) ?? false
        autoHardenCount = try data.decodeIfPresent([Candidate].self, forKey: .autoHardenCandidates)?.count ?? 0
        suppressedTotal = try data.decodeIfPresent(Int.self, forKey: .suppressedTotal) ?? 0
        untriagedPublicRepoSecrets = try data.decodeIfPresent(Int.self, forKey: .untriagedPublicRepoSecrets) ?? 0
        items = try data.decode([SecurityDigestItem].self, forKey: .actionItems)
        let leftOut = try data.decodeIfPresent([LeftOut].self, forKey: .leftOut) ?? []
        leftOutReasons = Dictionary(leftOut.map { ($0.target, $0.reason) }, uniquingKeysWith: { first, _ in first })
    }

    static func decode(_ data: Data) -> Self? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let digest = try? decoder.decode(Self.self, from: data), digest.actionableCount >= 0 else { return nil }
        return digest
    }
}
