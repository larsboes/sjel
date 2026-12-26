import Foundation

/// `finance risk --json`: concentration, leverage and falls of the securities. Amounts and percentages stay strings. Nil means unknown.
struct PortfolioRisk: Decodable, Equatable, Sendable {
    struct Company: Decodable, Equatable, Sendable {
        let name: String
        let valueEur: String
        let sharePct: String?
        let exposureEur: String
        /// The share of securities, so leverage can take the sum above 100.
        let exposurePct: String?
        let fund: Bool
    }

    struct Derivative: Decodable, Equatable, Sendable {
        let name: String
        let isin: String
        let company: String
        let valueEur: String
        let exposureEur: String
        let leverage: String
        /// The fall of the share at which the certificate is knocked out.
        let knockOutFallPct: String
        let stale: Bool
    }

    /// Everything falls at once.
    struct Crash: Decodable, Equatable, Sendable {
        let fallPct: String
        let securitiesAfterEur: String
        /// Positive.
        let lossEur: String
        /// The share of securities.
        let lossPct: String?
        let netWorthAfterEur: String
        let knockedOut: [String]
    }

    struct SingleFall: Decodable, Equatable, Sendable {
        let name: String
        let fallPct: String
        /// Positive.
        let lossEur: String
        /// The share of net worth.
        let lossPct: String?
        let knockedOut: [String]
    }

    struct Gap: Decodable, Equatable, Sendable { let text: String }

    let asOf: String
    let complete: Bool
    let securitiesEur: String
    let netWorthEur: String
    let effectiveHoldings: String?
    /// Largest exposure first.
    let companies: [Company]
    let derivatives: [Derivative]
    let crashes: [Crash]
    let singleFalls: [SingleFall]
    let gaps: [Gap]

    static func decode(_ data: Data) throws -> PortfolioRisk { try FinanceCLI.decoder.decode(PortfolioRisk.self, from: data) }

    /// The largest market value. A fund holds many companies, so it does not count.
    var largestCompany: Company? {
        companies.filter { !$0.fund }.max { (Decimal(string: $0.exposureEur) ?? 0) < (Decimal(string: $1.exposureEur) ?? 0) }
    }

    /// The certificates that become worthless, as a sentence. Empty when there are none.
    static func knockedOut(_ names: [String]) -> String { names.isEmpty ? "" : "Knocked out: \(names.joined(separator: ", "))." }

    /// "20.0" as "20%", "41.7" as "41.7%".
    static func short(_ pct: String) -> String { "\(pct.hasSuffix(".0") ? String(pct.dropLast(2)) : pct)%" }
}
