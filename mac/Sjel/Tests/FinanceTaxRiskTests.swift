import Foundation
import SwiftUI
import Testing
@testable import Sjel

/// Invented figures only. No ledger, no uv run.
@MainActor struct FinanceTaxRiskTests {
    static let taxJSON = Data("""
    {"year": 2026, "as_of": "2026-12-22", "complete": false,
     "allowance_eur": "1000.00", "ordered_eur": "500.00", "used_eur": "410.83", "unassigned_eur": "500.00",
     "institutions": [
       {"name": "Bank A", "interest_eur": "118.82", "dividends_eur": "12.00", "tax_booked_eur": "-7.40", "income_to": "2026-12-01",
        "order_eur": "500.00", "used_eur": "410.83", "left_eur": "89.17", "stock_loss_eur": "0.00", "other_loss_eur": "88.10", "status_as_of": "2026-12-22",
        "months": [{"month": "2026-02", "interest_eur": "60.00", "dividends_eur": "12.00"}, {"month": "2026-01", "interest_eur": "58.82", "dividends_eur": "0.00"}]},
       {"name": "Bank C", "interest_eur": "4.10", "dividends_eur": "0.00", "tax_booked_eur": "3.25", "income_to": "2026-11-30",
        "order_eur": "0.00", "used_eur": "0.00", "left_eur": "0.00", "stock_loss_eur": "15.00", "other_loss_eur": "0.00", "status_as_of": "2026-12-20",
        "months": [{"month": "2026-03", "interest_eur": "4.10", "dividends_eur": "0.00"}]},
       {"name": "Bank B", "interest_eur": null, "dividends_eur": null, "tax_booked_eur": null, "income_to": null,
        "order_eur": null, "used_eur": null, "left_eur": null, "stock_loss_eur": null, "other_loss_eur": null, "status_as_of": null, "months": []}],
     "gaps": [{"institution": "Bank B", "text": "Bank B: Exemption order not checked."}, {"institution": null, "text": "The policy names no allowance."}]}
    """.utf8)

    static let riskJSON = Data("""
    {"as_of": "2026-12-22", "complete": false, "securities_eur": "10000.00", "net_worth_eur": "18250.00", "effective_holdings": "6.9",
     "companies": [
       {"name": "Acme", "value_eur": "4500.00", "share_pct": "45.0", "exposure_eur": "5200.00", "exposure_pct": "52.0", "fund": false},
       {"name": "Sample Index Fund", "value_eur": "3000.00", "share_pct": "30.0", "exposure_eur": "3000.00", "exposure_pct": "30.0", "fund": true},
       {"name": "Beta Works", "value_eur": "1000.00", "share_pct": null, "exposure_eur": "1000.00", "exposure_pct": null, "fund": false},
       {"name": "Gamma Tools", "value_eur": "700.00", "share_pct": "7.0", "exposure_eur": "700.00", "exposure_pct": "7.0", "fund": false},
       {"name": "Delta Rail", "value_eur": "500.00", "share_pct": "5.0", "exposure_eur": "500.00", "exposure_pct": "5.0", "fund": false},
       {"name": "Epsilon Sixth", "value_eur": "300.00", "share_pct": "3.0", "exposure_eur": "300.00", "exposure_pct": "3.0", "fund": false}],
     "derivatives": [
       {"name": "Acme Turbo", "isin": "XX0000000002", "company": "Acme", "value_eur": "500.00", "exposure_eur": "1200.00", "leverage": "2.4", "knock_out_fall_pct": "41.7", "stale": true}],
     "crashes": [
       {"fall_pct": "20.0", "securities_after_eur": "7860.00", "loss_eur": "2140.00", "loss_pct": "21.4", "net_worth_after_eur": "16110.00", "knocked_out": []},
       {"fall_pct": "40.0", "securities_after_eur": "5720.00", "loss_eur": "4280.00", "loss_pct": "42.8", "net_worth_after_eur": "13970.00", "knocked_out": []},
       {"fall_pct": "60.0", "securities_after_eur": "3800.00", "loss_eur": "6200.00", "loss_pct": null, "net_worth_after_eur": "12050.00", "knocked_out": ["Acme Turbo"]}],
     "single_falls": [
       {"name": "Acme", "fall_pct": "50.0", "loss_eur": "2500.00", "loss_pct": "13.7", "knocked_out": ["Acme Turbo"]},
       {"name": "Beta Works", "fall_pct": "50.0", "loss_eur": "500.00", "loss_pct": null, "knocked_out": []}],
     "gaps": [{"text": "Depot B: no data."}]}
    """.utf8)

    private static func overAssigned() throws -> TaxYear {
        try TaxYear.decode(Data(String(decoding: taxJSON, as: UTF8.self)
            .replacing(#""unassigned_eur": "500.00""#, with: #""unassigned_eur": "-200.50""#).utf8))
    }

    @Test static func decodesTheTaxYearWithItsNulls() throws {
        let tax = try TaxYear.decode(taxJSON)
        #expect(tax.year == 2026 && tax.asOf == "2026-12-22" && !tax.complete)
        #expect([tax.allowanceEur, tax.orderedEur, tax.usedEur, tax.unassignedEur] == ["1000.00", "500.00", "410.83", "500.00"])
        let a = tax.institutions[0], c = tax.institutions[1], b = tax.institutions[2]
        #expect([a.interestEur, a.dividendsEur, a.taxBookedEur, a.incomeTo] == ["118.82", "12.00", "-7.40", "2026-12-01"])
        #expect([a.orderEur, a.usedEur, a.leftEur] == ["500.00", "410.83", "89.17"])
        #expect([a.stockLossEur, a.otherLossEur, a.statusAsOf] == ["0.00", "88.10", "2026-12-22"])
        #expect([b.interestEur, b.dividendsEur, b.taxBookedEur, b.incomeTo, b.orderEur, b.usedEur, b.leftEur,
                 b.stockLossEur, b.otherLossEur, b.statusAsOf].allSatisfy { $0 == nil } && b.months.isEmpty)
        #expect(tax.months == ["2026-01", "2026-02", "2026-03"])
        #expect(tax.gaps.map(\.institution) == ["Bank B", nil])
        #expect(tax.listedGaps.count == 2)
        #expect(try overAssigned().listedGaps.map(\.institution) == ["Bank B"], "the card has its own warning")
        #expect(try #require(a.usedFraction) > 0.82 && a.usedFraction! < 0.83)
        #expect(c.usedFraction == nil, "an order of zero has no bar")
        #expect(b.usedFraction == nil)
        #expect(a.taxBooked == "\(euros("7.40")) paid" && c.taxBooked == "\(euros("3.25")) refund" && b.taxBooked == "Unknown")

        #expect(a.orderUse == "\(euros("410.83")) used of \(euros("500.00"))")
        #expect(c.orderUse == "No exemption order" && b.orderUse == "Exemption order unknown")

        let unknown = try TaxYear.decode(Data(#"""
        {"year": 2026, "as_of": "2026-12-22", "complete": false, "allowance_eur": null, "ordered_eur": "0.00", "used_eur": "0.00",
         "unassigned_eur": null, "institutions": [], "gaps": []}
        """#.utf8))
        #expect(unknown.allowanceEur == nil && unknown.unassignedEur == nil && unknown.overAssigned == nil)
    }

    @Test static func namesOrdersAboveTheAllowance() throws {
        #expect(try TaxYear.decode(taxJSON).overAssigned == nil)
        #expect(try overAssigned().overAssigned == Decimal(string: "200.50"))
    }

    @Test static func decodesTheRiskWithItsNulls() throws {
        let risk = try PortfolioRisk.decode(riskJSON)
        #expect(risk.asOf == "2026-12-22" && !risk.complete && risk.effectiveHoldings == "6.9")
        #expect([risk.securitiesEur, risk.netWorthEur] == ["10000.00", "18250.00"])
        #expect(risk.companies.map(\.fund) == [false, true, false, false, false, false])
        #expect(risk.companies[2].sharePct == nil && risk.companies[2].exposurePct == nil)
        let turbo = try #require(risk.derivatives.first)
        #expect([turbo.isin, turbo.company, turbo.leverage, turbo.knockOutFallPct] == ["XX0000000002", "Acme", "2.4", "41.7"] && turbo.stale)
        #expect(risk.crashes.map(\.lossPct) == ["21.4", "42.8", nil] && risk.crashes[2].knockedOut == ["Acme Turbo"])
        #expect(risk.crashes[0].securitiesAfterEur == "7860.00" && risk.crashes[0].netWorthAfterEur == "16110.00")
        #expect(risk.singleFalls.map(\.lossPct) == ["13.7", nil] && risk.singleFalls[0].knockedOut == ["Acme Turbo"])
        #expect(risk.gaps.map(\.text) == ["Depot B: no data."])
        #expect(PortfolioRisk.short("20.0") == "20%" && PortfolioRisk.short("41.7") == "41.7%")

        let empty = try PortfolioRisk.decode(Data(#"""
        {"as_of": "2026-12-22", "complete": true, "securities_eur": "0.00", "net_worth_eur": "0.00", "effective_holdings": null,
         "companies": [], "derivatives": [], "crashes": [], "single_falls": [], "gaps": []}
        """#.utf8))
        #expect(empty.effectiveHoldings == nil && empty.companies.isEmpty)
    }

    @Test static func eachFeedFailsAloneAndKeepsItsLastValue() async throws {
        let worth = try NetWorth.decode(FinanceNetWorthTests.netWorthJSON), plan = try SalePlan.decode(FinanceNetWorthTests.planJSON)
        let overview = try FinanceOverview.decode(FinanceOverviewTests.full)
        let tax = try TaxYear.decode(taxJSON), risk = try PortfolioRisk.decode(riskJSON)
        let taxes = FinanceNetWorthTests.Queue<TaxYear>([.success(tax), .failure(.failed("no tax")), .success(tax)])
        let risks = FinanceNetWorthTests.Queue<PortfolioRisk>([.failure(.failed("no risk")), .success(risk), .failure(.toolMissing)])
        let store = FinanceStore(overview: .init { .success(overview) }, netWorth: .init { .success(worth) },
                                 taxYear: .init { await taxes.next() }, risk: .init { await risks.next() }, plan: .init { .failure(.toolMissing) }, guide: .init { .failure(.toolMissing) }, flows: .init { .failure(.toolMissing) }, loadPlan: { _ in .success(plan) })
        // The page opens.
        await store.refreshIfOld()
        #expect(store.taxYear.value == tax && store.taxYear.error == nil)
        #expect(store.risk.value == nil && store.risk.error == .failed("no risk"))
        #expect(store.netWorth.value == worth && store.salePlan?.value == plan && store.overview.value == overview)

        await store.refresh()
        #expect(store.taxYear.value == tax && store.taxYear.error == .failed("no tax"))
        #expect(store.risk.value == risk && store.risk.error == nil)

        await store.refresh()
        #expect(store.taxYear.error == nil)
        #expect(store.risk.value == risk && store.risk.error == .toolMissing)
        #expect(!store.isLoading)
    }

    /// The states that the page fixture does not show: open months, orders above the allowance, and no data.
    @Test static func drawsTheOtherStates() throws {
        let none = try PortfolioRisk.decode(Data(#"""
        {"as_of": "2026-12-22", "complete": true, "securities_eur": "0.00", "net_worth_eur": "0.00", "effective_holdings": null,
         "companies": [], "derivatives": [], "crashes": [], "single_falls": [], "gaps": []}
        """#.utf8))
        let over = try overAssigned()
        for scheme in [ColorScheme.light, .dark] {
            for (layout, width) in [("default", CGFloat(890)), ("narrow", 560)] {
                let label = "finance-states-\(layout)-\(scheme == .dark ? "dark" : "light")"
                let view = VStack(alignment: .leading, spacing: 16) {
                    FinanceCardFrame("Exemption orders") { FinanceOrdersSection(tax: over) }
                    FinanceCardFrame("Interest") { FinanceInterestSection(tax: over, showsMonths: true) }
                    FinanceCardFrame("Companies") { FinanceExposureSection(risk: none) }
                }
                .padding(24)
                let image = try #require(TodaySnapshotTests.render(view, width: width, scheme: scheme))
                #expect(TodaySnapshotTests.colors(in: image) > 20, "\(label) is blank")
                #expect(image.size.width == width, "\(label) is wider than its window")
                try TodaySnapshotTests.save(image, as: label)
            }
        }
    }
}
