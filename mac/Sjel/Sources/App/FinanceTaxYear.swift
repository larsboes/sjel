import Foundation

/// `finance tax-year --json`: interest, tax and exemption orders of one year. Amounts stay strings, as the CLI writes them. Nil means unknown.
struct TaxYear: Decodable, Equatable, Sendable {
    struct Month: Decodable, Equatable, Sendable {
        let month: String
        let interestEur: String
        let dividendsEur: String
    }

    struct Institution: Decodable, Equatable, Sendable {
        let name: String
        let interestEur: String?
        let dividendsEur: String?
        /// Positive is a refund, negative is tax paid.
        let taxBookedEur: String?
        let incomeTo: String?
        let orderEur: String?
        let usedEur: String?
        let leftEur: String?
        let stockLossEur: String?
        let otherLossEur: String?
        let statusAsOf: String?
        let months: [Month]

        /// The used part of the exemption order, 0...1. Nil when one of the two is unknown or the order is zero.
        var usedFraction: Double? {
            guard let used = usedEur.flatMap({ Double($0) }), let order = orderEur.flatMap({ Double($0) }), order > 0 else { return nil }
            return min(max(used / order, 0), 1)
        }

        /// How much of the exemption order is used, in words.
        var orderUse: String {
            guard let orderEur else { return "Exemption order unknown" }
            if Decimal(string: orderEur) == 0 { return "No exemption order" }
            guard let usedEur else { return "Order of \(euros(orderEur)), used part unknown" }
            return "\(euros(usedEur)) used of \(euros(orderEur))"
        }

        /// The booked tax without its sign, in words.
        var taxBooked: String {
            guard let taxBookedEur, let value = Decimal(string: taxBookedEur) else { return euros(taxBookedEur) }
            let amount = abs(value).formatted(.currency(code: "EUR"))
            return value > 0 ? "\(amount) refund" : value < 0 ? "\(amount) paid" : amount
        }
    }

    struct Gap: Decodable, Equatable, Sendable {
        let institution: String?
        let text: String
    }

    let year: Int
    let asOf: String
    let complete: Bool
    let allowanceEur: String?
    let orderedEur: String
    let usedEur: String
    /// Negative when the orders exceed the allowance.
    let unassignedEur: String?
    let institutions: [Institution]
    let gaps: [Gap]

    static func decode(_ data: Data) throws -> TaxYear { try FinanceCLI.decoder.decode(TaxYear.self, from: data) }

    /// The gaps without the one about orders above the allowance. The card has its own warning for it.
    var listedGaps: [Gap] { overAssigned == nil ? gaps : gaps.filter { $0.institution != nil } }

    /// How far the orders exceed the allowance. Nil when they fit or the allowance is unknown.
    var overAssigned: Decimal? {
        guard let value = unassignedEur.flatMap({ Decimal(string: $0) }), value < 0 else { return nil }
        return -value
    }

    static func overAssignedText(_ amount: Decimal) -> String {
        "Your exemption orders are too high by \(amount.formatted(.currency(code: "EUR")))."
    }

    /// Every month that a bank reports, oldest first.
    var months: [String] { Set(institutions.flatMap { $0.months.map(\.month) }).sorted() }
}
