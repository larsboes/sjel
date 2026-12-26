import Foundation
import SjelKit

/// `finance inbox --json`: what happened to each dropped file.
struct FinanceInbox: Decodable, Equatable, Sendable {
    enum State: String, Decodable, Sendable { case ready, imported, known, needs, filed, file, failed, unknown }
    enum Question: String, Decodable, Sendable { case account, period, balances, matches }

    struct Account: Decodable, Equatable, Sendable, Identifiable {
        let id: String
        let name: String
        /// The balance of a card is negative in the ledger.
        var isDebt: Bool { FinanceInbox.isDebt(id) }
    }

    struct Period: Decodable, Equatable, Sendable {
        let from: String
        let to: String
    }

    struct Match: Decodable, Equatable, Sendable {
        let date: String
        let amountEur: String
        let incoming: String
        let existing: String
    }

    struct File: Decodable, Equatable, Sendable, Identifiable {
        let path: String
        let name: String
        let institution: String?
        let account: String?
        let state: State
        let message: String
        let period: Period?
        let newCount: Int
        let knownCount: Int
        let uncategorizedCount: Int
        let questions: [Question]
        let matches: [Match]
        let fileTo: String?

        var id: String { path }
        var isDone: Bool { state == .imported || state == .filed }

        var outcome: String {
            switch state {
            case .imported: "Imported"
            case .known: "Already in Sjel"
            case .needs: "Needs an answer"
            case .filed: "Filed in the vault"
            case .ready, .file: "Ready"
            case .failed: "Not imported"
            case .unknown: "Not recognized"
            }
        }
    }

    let accounts: [Account]
    let files: [File]
    let changeId: String?

    static func decode(_ data: Data) throws -> FinanceInbox { try FinanceCLI.decoder.decode(FinanceInbox.self, from: data) }
    static func isDebt(_ account: String) -> Bool { account.hasPrefix("liabilities:") }
}

/// The files of one drop with the answers so far. Every run sends all of them, because a statement gives an export its balances.
struct FinanceIntake: Equatable, Sendable {
    struct Answer: Encodable, Equatable, Sendable {
        var account: String?
        var periodStart: String?
        var periodEnd: String?
        var openingEur: String?
        var closingEur: String?
        var acceptMatches: Bool?

        private enum CodingKeys: String, CodingKey {
            case account
            case periodStart = "period_start", periodEnd = "period_end", openingEur = "opening_eur", closingEur = "closing_eur"
            case acceptMatches = "accept_matches"
        }

        func merged(with new: Answer) -> Answer {
            Answer(account: new.account ?? account, periodStart: new.periodStart ?? periodStart, periodEnd: new.periodEnd ?? periodEnd,
                   openingEur: new.openingEur ?? openingEur, closingEur: new.closingEur ?? closingEur, acceptMatches: new.acceptMatches ?? acceptMatches)
        }
    }

    private struct Input: Encodable {
        let files: [String]
        let answers: [String: Answer]
    }

    private(set) var paths: [String] = []
    private(set) var answers: [String: Answer] = [:]
    private(set) var accounts: [FinanceInbox.Account] = []
    private(set) var files: [FinanceInbox.File] = []
    /// Why the last run gave no result at all.
    var error: FinanceCLIError?
    /// The questions that were open for a file, so a wrong answer can be corrected.
    private var asked: [String: [FinanceInbox.Question]] = [:]

    mutating func add(_ new: [String]) {
        for path in new where !paths.contains(path) { paths.append(path) }
    }

    mutating func answer(_ path: String, with answer: Answer) {
        answers[path] = (answers[path] ?? Answer()).merged(with: answer)
    }

    func input() throws -> Data { try JSONEncoder().encode(Input(files: paths, answers: answers)) }

    /// Takes a report in and returns the files that this run imported or filed. A file that was done before keeps its outcome.
    mutating func merge(_ report: FinanceInbox) -> [FinanceInbox.File] {
        let before = Dictionary(files.map { ($0.path, $0) }) { first, _ in first }
        error = nil
        accounts = report.accounts
        files = report.files.map { file in before[file.path].flatMap { $0.isDone ? $0 : nil } ?? file }
        for file in files where file.state == .needs {
            // A match is a proposal of one run, so it does not come back later.
            asked[file.path] = (asked[file.path] ?? []).filter { !file.questions.contains($0) && $0 != .matches } + file.questions
        }
        return files.filter { $0.isDone && before[$0.path]?.isDone != true }
    }

    /// The questions to show for a file: those of the command, or after a failed check those that the owner answered.
    func fields(for file: FinanceInbox.File) -> [FinanceInbox.Question] {
        switch file.state {
        case .needs: file.questions
        case .failed where answers[file.path] != nil: (asked[file.path] ?? []).filter { $0 != .matches }
        default: []
        }
    }

    var isWaiting: Bool { files.contains { !fields(for: $0).isEmpty } }
    /// The new payments of this drop that have no category yet.
    var unsortedCount: Int { files.filter { $0.state == .imported }.reduce(0) { $0 + $1.uncategorizedCount } }

    static func summary(_ done: [FinanceInbox.File]) -> String {
        let imported = done.filter { $0.state == .imported }, filed = done.count - imported.count
        var parts: [String] = []
        if !imported.isEmpty { parts.append("Imported \(sjelCount(imported.reduce(0) { $0 + $1.newCount }, "new payment")) from \(sjelCount(imported.count, "file")).") }
        if filed > 0 { parts.append("Filed \(sjelCount(filed, "document")) in the vault.") }
        return parts.joined(separator: " ")
    }
}
