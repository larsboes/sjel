import Foundation

/// `finance guide --json`: the owner's rules, live prices and planned price steps. Nil means unknown.
struct FinanceGuide: Decodable, Equatable, Sendable {
    struct Rule: Decodable, Equatable, Sendable {
        let account: String
        let targetEur: String
        let haveEur: String?
        let missingEur: String?
    }

    struct Money: Decodable, Equatable, Sendable {
        let reserve: Rule?
        let keep: Rule?
        let liquidEur: String
        /// Card debt and pending charges.
        let billsEur: String
        let billsExceedKeep: Bool
        let freeEur: String?
    }

    struct OverLimit: Decodable, Equatable, Sendable {
        let company: String
        let exposurePct: String?
    }

    struct Average: Decodable, Equatable, Sendable {
        let weeks: Int
        let eur: String
    }

    struct Candle: Decodable, Equatable, Sendable {
        let start: String
        let lowEur: String
        let highEur: String
        let closeEur: String
        let averageEur: String?
    }

    struct Chart: Decodable, Equatable, Sendable {
        let name: String
        let priceEur: String?
        let priceAt: String?
        let highEur: String?
        let lowEur: String?
        let belowHighPct: String?
        let averages: [Average]
        let averageWeeks: Int
        let knockOutEur: String?
        let weeks: [Candle]
        /// Since shortly before the first trade.
        let months: [Candle]
    }

    struct Trade: Decodable, Equatable, Sendable {
        let date: String
        let side: String
        let quantity: String
        let priceEur: String
    }

    struct Step: Decodable, Equatable, Sendable {
        enum When: String, Decodable, Sendable { case above, below }
        enum State: String, Decodable, Sendable { case proposed, decided, done }

        let when: When
        let priceEur: String
        let awayPct: String?
        let quantity: String?
        let unitEur: String?
        let proceedsEur: String?
        let gainEur: String?
        let state: State
        /// Nil when done or without a price.
        let reached: Bool?
        let note: String?

        var action: String { quantity.map { "Sell \($0)" } ?? note ?? "Decide" }
        var condition: String { "\(when == .above ? "At" : "Week closes below") \(euros(priceEur))" }
    }

    struct Position: Decodable, Equatable, Sendable, Identifiable {
        let name: String
        let company: String
        let isin: String
        let certificate: Bool
        let quantity: String
        let unitEur: String?
        let valueEur: String?
        let costEur: String?
        let gainEur: String?
        let exposurePct: String?
        let overLimitEur: String?
        let afterStepsPct: String?
        let chart: Chart
        let trades: [Trade]
        let steps: [Step]

        var id: String { isin }
    }

    struct Gap: Decodable, Equatable, Sendable { let text: String }

    let asOf: String
    let limitPct: String?
    let money: Money?
    let overLimit: [OverLimit]?
    let positions: [Position]
    let gaps: [Gap]

    static func decode(_ data: Data) throws -> FinanceGuide { try FinanceCLI.decoder.decode(FinanceGuide.self, from: data) }

    /// Steps whose price is reached and that are not done.
    var reachedSteps: [String] {
        positions.flatMap { position in position.steps.filter { $0.reached == true }.map { "\(position.name): \($0.condition). \($0.action)?" } }
    }
}
