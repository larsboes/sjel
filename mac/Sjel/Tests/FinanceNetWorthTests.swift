import Foundation
import Testing
@testable import Sjel

/// Invented figures only. No ledger, no uv run.
@MainActor struct FinanceNetWorthTests {
    static let netWorthJSON = Data("""
    {"as_of": "2026-12-22", "complete": false,
     "total_eur": "18250.00", "assets_eur": "19000.00", "debts_eur": "-750.00", "sale_plan": "/sample/plan.toml",
     "by_kind": [{"kind": "cash", "total_eur": "3000.00", "share_pct": "15.8"}, {"kind": "savings", "total_eur": "6000.00", "share_pct": "31.6"},
                 {"kind": "securities", "total_eur": "10000.00", "share_pct": "52.6"}, {"kind": "debt", "total_eur": "-750.00", "share_pct": null}],
     "accounts": [
       {"id": "giro", "name": "Giro", "kind": "cash", "value_eur": "3000.00", "as_of": "2026-08-03", "days_old": 141, "source": "ledger", "stale": true},
       {"id": "reserve", "name": "Reserve", "kind": "savings", "value_eur": "6000.00", "as_of": "2026-12-22", "days_old": 0, "source": "manual", "stale": false},
       {"id": "depot-a", "name": "Depot A", "kind": "securities", "value_eur": "10000.00", "as_of": "2026-12-21", "days_old": 1, "source": "snapshot", "stale": false},
       {"id": "card", "name": "Card", "kind": "debt", "value_eur": "-750.00", "as_of": "2026-12-20", "days_old": 2, "source": "ledger", "stale": false},
       {"id": "depot-b", "name": "Depot B", "kind": "securities", "value_eur": null, "as_of": null, "days_old": null, "source": "snapshot", "stale": false}],
     "gaps": [{"account": "giro", "reason": "stale", "text": "Giro: last data 141 days old."}, {"account": "depot-b", "reason": "missing", "text": "Depot B: no data."}],
     "companies": [{"name": "Acme", "value_eur": "7000.00", "share_pct": "70.0", "gain_eur": "1200.00", "positions": 2},
                   {"name": "Sample Index Fund", "value_eur": "3000.00", "share_pct": null, "gain_eur": null, "positions": 1}],
     "positions": [
       {"name": "Acme", "isin": "XX0000000001", "account": "depot-a", "company": "Acme", "value_eur": "6500.00", "gain_eur": "1500.00", "share_pct": "65.0"},
       {"name": "Acme Turbo", "isin": "XX0000000002", "account": "depot-a", "company": "Acme", "value_eur": "500.00", "gain_eur": "-300.00", "share_pct": "5.0"},
       {"name": "Sample Index Fund", "isin": "XX0000000003", "account": "depot-a", "company": "Sample Index Fund", "value_eur": null, "gain_eur": null, "share_pct": null}]}
    """.utf8)

    static let planJSON = Data(#"""
    {"sell \"all\" now": {"proceeds": "10000.00", "withheld": "320.00", "after_return": "210.00", "transfer_first": [], "not_sold": [],
       "years": [{"institution": "bank-a", "year": 2026, "base": "1200.00", "used": "0.00", "tax": "320.00", "stock_loss": "0.00", "other_loss": "0.00"}]},
     "after_transfer": {"proceeds": "7000.00", "withheld": "0.00", "after_return": "0.00", "transfer_first": ["acme"], "not_sold": ["fund"],
       "years": [{"institution": "bank-a", "year": 2027, "base": "0.00", "used": "0.00", "tax": "0.00", "stock_loss": "40.00", "other_loss": "5.00"},
                 {"institution": "bank-a", "year": 2026, "base": "0.00", "used": "0.00", "tax": "0.00", "stock_loss": "90.00", "other_loss": "5.00"},
                 {"institution": "bank-b", "year": 2026, "base": "800.00", "used": "800.00", "tax": "0.00", "stock_loss": "2.50", "other_loss": "0.00"}]}}
    """#.utf8)

    @Test static func decodesTheContractWithItsNulls() throws {
        let worth = try NetWorth.decode(netWorthJSON)
        #expect(worth.asOf == "2026-12-22" && !worth.complete && worth.salePlan == "/sample/plan.toml")
        #expect([worth.totalEur, worth.assetsEur, worth.debtsEur] == ["18250.00", "19000.00", "-750.00"])
        #expect(worth.byKind.map(\.sharePct) == ["15.8", "31.6", "52.6", nil])
        #expect(worth.accounts.map(\.state) == [.stale, .current, .current, .current, .missing])
        let missing = try #require(worth.accounts.last)
        #expect(missing.valueEur == nil && missing.asOf == nil && missing.daysOld == nil)
        #expect(worth.gaps.map(\.reason) == ["stale", "missing"])
        #expect(worth.companies.last?.sharePct == nil && worth.companies.last?.gainEur == nil)
        #expect(worth.positions(of: worth.companies[0]).map(\.isin) == ["XX0000000001", "XX0000000002"])
        let fund = try #require(worth.positions.last)
        #expect(fund.valueEur == nil && fund.gainEur == nil && fund.sharePct == nil)

        let empty = try NetWorth.decode(Data(#"""
        {"as_of": "2026-12-22", "complete": true, "total_eur": "0.00", "assets_eur": "0.00", "debts_eur": "0.00", "sale_plan": null,
         "by_kind": [], "accounts": [], "gaps": [], "companies": [], "positions": []}
        """#.utf8))
        #expect(empty.complete && empty.salePlan == nil && empty.accounts.isEmpty)
    }

    @Test static func companiesWithOneNameKeepTheirOwnPositions() throws {
        let worth = try NetWorth.decode(Data(#"""
        {"as_of": "2026-12-22", "complete": true, "total_eur": "3.00", "assets_eur": "3.00", "debts_eur": "0.00", "sale_plan": null,
         "by_kind": [], "accounts": [], "gaps": [],
         "companies": [{"name": "Twin", "value_eur": "2.00", "share_pct": "66.7", "gain_eur": null, "positions": 1},
                       {"name": "Twin", "value_eur": "1.00", "share_pct": "33.3", "gain_eur": null, "positions": 1}],
         "positions": [{"name": "Twin", "isin": "XX1", "account": "a", "company": "Twin", "value_eur": "2.00", "gain_eur": null, "share_pct": "66.7"},
                       {"name": "Twin", "isin": "XX2", "account": "a", "company": "Twin", "value_eur": "1.00", "gain_eur": null, "share_pct": "33.3"}]}
        """#.utf8))
        #expect(worth.companies.map { worth.positions(of: $0).map(\.isin) } == [["XX1"], ["XX2"]])
    }

    @Test static func salePlanKeepsTheFileOrder() throws {
        let plan = try SalePlan.decode(planJSON)
        #expect(plan.scenarios.map(\.name) == ["sell \"all\" now", "after_transfer"])
        #expect(plan.scenarios[0].result.years.first?.year == 2026)
        #expect(plan.scenarios[1].result.transferFirst == ["acme"] && plan.scenarios[1].result.notSold == ["fund"])
        // The last year of each bank: 40.00 at bank-a and 2.50 at bank-b.
        #expect(plan.scenarios[1].result.shareLossesLeft == Decimal(string: "42.50"))
    }

    @Test static func oneFailureLeavesTheOtherSections() async throws {
        let worth = try NetWorth.decode(netWorthJSON), plan = try SalePlan.decode(planJSON)
        let overview = try FinanceOverview.decode(FinanceOverviewTests.full)

        let noWorth = FinanceStore(overview: .init { .success(overview) }, netWorth: .init { .failure(.failed("no networth")) },
                                   taxYear: .init { .failure(.toolMissing) }, risk: .init { .failure(.toolMissing) }, plan: .init { .failure(.toolMissing) }, guide: .init { .failure(.toolMissing) }, flows: .init { .failure(.toolMissing) }, loadPlan: { _ in .success(plan) })
        await noWorth.refresh()
        #expect(noWorth.netWorth.error == .failed("no networth") && noWorth.salePlan == nil)
        #expect(noWorth.overview.value == overview && noWorth.overview.error == nil)

        let onlyWorth = FinanceStore(overview: .init { .failure(.toolMissing) }, netWorth: .init { .success(worth) },
                                     taxYear: .init { .failure(.toolMissing) }, risk: .init { .failure(.toolMissing) }, plan: .init { .failure(.toolMissing) }, guide: .init { .failure(.toolMissing) }, flows: .init { .failure(.toolMissing) }, loadPlan: { _ in .failure(.failed("bad plan")) })
        await onlyWorth.refresh()
        #expect(onlyWorth.netWorth.value == worth && onlyWorth.netWorth.error == nil)
        #expect(onlyWorth.salePlan?.error == .failed("bad plan") && onlyWorth.overview.error == .toolMissing)
    }

    @Test static func keepsTheLastGoodResults() async throws {
        let worth = try NetWorth.decode(netWorthJSON), plan = try SalePlan.decode(planJSON)
        let moved = try NetWorth.decode(Data(String(decoding: netWorthJSON, as: UTF8.self)
            .replacing("/sample/plan.toml", with: "/sample/other.toml").utf8))
        let worths = Queue<NetWorth>([.success(worth), .failure(.toolMissing), .success(moved)])
        let plans = Queue<SalePlan>([.success(plan), .failure(.toolMissing), .failure(.toolMissing)])
        let paths = Paths()
        let store = FinanceStore(overview: .init { .failure(.toolMissing) }, netWorth: .init { await worths.next() },
                                 taxYear: .init { .failure(.toolMissing) }, risk: .init { .failure(.toolMissing) }, plan: .init { .failure(.toolMissing) },
                                 guide: .init { .failure(.toolMissing) }, flows: .init { .failure(.toolMissing) }, loadPlan: { path in await paths.add(path); return await plans.next() })
        await store.refreshNetWorth()
        await store.refreshNetWorth()
        #expect(store.netWorth.value == worth && store.netWorth.error == .toolMissing)
        #expect(store.salePlan?.value == plan && store.salePlan?.error == .toolMissing)

        await store.refreshNetWorth()
        #expect(store.salePlan?.value == nil, "another plan file never shows the old figures")
        #expect(await paths.all == ["/sample/plan.toml", "/sample/plan.toml", "/sample/other.toml"])
    }

    actor Queue<Value: Sendable> {
        private var results: [Result<Value, FinanceCLIError>]
        init(_ results: [Result<Value, FinanceCLIError>]) { self.results = results }
        func next() -> Result<Value, FinanceCLIError> { results.removeFirst() }
    }

    private actor Paths {
        private(set) var all: [String] = []
        func add(_ path: String) { all.append(path) }
    }
}
