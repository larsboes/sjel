import Foundation

/// `finance flows --json`: money in and out of a period. Both sides have the same total.
struct FinanceFlows: Decodable, Equatable, Sendable {
    enum Kind: String, Decodable, Sendable { case income, refund, savings, invested, spending }

    struct Part: Decodable, Equatable, Sendable {
        let name: String
        let eur: String
    }

    struct Incoming: Decodable, Equatable, Sendable {
        let name: String
        let kind: Kind
        let eur: String
    }

    struct Outgoing: Decodable, Equatable, Sendable {
        let name: String
        let kind: Kind
        let eur: String
        /// Empty when the group has only one part.
        let parts: [Part]
    }

    struct Period: Decodable, Equatable, Sendable, Identifiable {
        let id: String
        let months: Int
        let from: String
        let to: String
        let totalEur: String
        /// The share of the spending without a category.
        let uncategorizedPct: String?
        let incoming: [Incoming]
        let outgoing: [Outgoing]

        var title: String { months == 1 ? "Last month" : "\(months) months" }
    }

    let asOf: String
    let periods: [Period]

    static func decode(_ data: Data) throws -> FinanceFlows { try FinanceCLI.decoder.decode(FinanceFlows.self, from: data) }
}
