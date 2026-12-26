import Foundation
import SjelKit

/// `finance plan --json`: where the money goes each year and the open decisions. Amounts stay strings, as the CLI writes them. Nil means unknown.
struct FinancePlan: Decodable, Equatable, Sendable {
    struct Node: Decodable, Equatable, Sendable, Identifiable {
        enum State: String, Decodable, Sendable { case active, closing, planned }

        let id: String
        let name: String
        let role: String
        let state: State
        let column: Int
        let valueEur: String?
        /// Account IDs of `networth`. Nil or empty when the plan names none.
        let accounts: [String]?
    }

    struct Link: Decodable, Equatable, Sendable {
        enum State: String, Decodable, Sendable { case active, ending, planned }

        let from: String
        let to: String
        let label: String
        let state: State
        let yearEur: String?
        let count: Int?
    }

    struct Option: Decodable, Equatable, Sendable {
        let name: String
        let recommended: Bool
        let pros: [String]
        let cons: [String]
    }

    struct Decision: Decodable, Equatable, Sendable, Identifiable {
        enum State: String, Decodable, Sendable { case open, later, decided }

        let id: String
        let title: String
        let state: State
        let due: String?
        /// Negative when overdue.
        let daysLeft: Int?
        let choice: String?
        /// The path of a note.
        let note: String?
        let options: [Option]

        var isOverdue: Bool { state == .open && (daysLeft ?? 0) < 0 }

        /// The time left, in words.
        var timeLeft: String {
            guard let daysLeft else { return due.map { "Due \(fullDay($0))" } ?? "No due date" }
            return switch daysLeft {
            case ..<0: "\(sjelCount(-daysLeft, "day")) overdue"
            case 0: "Due today"
            default: "\(sjelCount(daysLeft, "day")) left"
            }
        }
    }

    struct Gap: Decodable, Equatable, Sendable { let text: String }

    let asOf: String
    /// The first day of the year that the link amounts cover.
    let from: String
    let nodes: [Node]
    let links: [Link]
    let decisions: [Decision]
    let gaps: [Gap]

    static func decode(_ data: Data) throws -> FinancePlan { try FinanceCLI.decoder.decode(FinancePlan.self, from: data) }

    /// The next due date first. Decisions without a date come last, in file order.
    var openDecisions: [Decision] {
        decisions.filter { $0.state == .open }.enumerated()
            .sorted { ($0.element.due ?? "9999", $0.offset) < ($1.element.due ?? "9999", $1.offset) }
            .map(\.element)
    }

    func name(_ id: String) -> String { nodes.first { $0.id == id }?.name ?? id }

    /// The accounts behind a node, in the order of `networth`.
    func accounts(of node: Node, in all: [NetWorth.Account]) -> [NetWorth.Account] {
        all.filter { node.accounts?.contains($0.id) == true }
    }
}
