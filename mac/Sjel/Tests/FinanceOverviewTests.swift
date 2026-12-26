import Foundation
import Testing
@testable import Sjel

/// Synthetic `finance overview --json` output only. No ledger, no uv run.
@MainActor enum FinanceOverviewTests {
    static let full = Data("""
    {
      "as_of": "2026-12-18",
      "freshness": [
        {"account": "card", "first": "2026-01-01", "last": "2026-08-20", "days_since": 120, "rows": 4, "uncategorized": 1, "stale": true},
        {"account": "bank", "first": "2026-01-01", "last": "2026-12-10", "days_since": 8, "rows": 9, "uncategorized": 0, "stale": false},
        {"account": "depot", "first": "2026-01-01", "last": "2026-10-01", "days_since": 78, "rows": 2, "uncategorized": 0, "stale": true}
      ],
      "cash_flow": {"months": [
        {"month": "2026-10", "rows": 0, "income": "0.00", "spending": "0.00", "net": "0.00", "savings_rate_pct": null, "salary": false, "statement_checked": false},
        {"month": "2026-11", "rows": 7, "income": "450.00", "spending": "500.00", "net": "-50.00", "savings_rate_pct": null, "salary": true, "statement_checked": true}
      ]},
      "categories": [
        {"category": "groceries", "total": "300.00", "monthly_avg": "150.00", "share_pct": "60.0", "previous_total": "400.00", "change_pct": "-25.0"},
        {"category": "travel", "total": "200.00", "monthly_avg": "100.00", "share_pct": "40.0", "previous_total": "0.00", "change_pct": null}
      ],
      "last_month": {"month": "2026-11", "spending": "500.00", "previous_spending": "400.00", "change_pct": "25.0", "statement_checked": false},
      "uncategorized": {"count": 3, "total": "42.00"},
      "upcoming": [{"account": "bank", "description": "Stream", "next_date": "2026-12-22", "last_eur": "9.99", "cadence": "monthly"}],
      "next_actions": [
        {"kind": "import", "account": "card", "title": "Import card", "command": "./finance/finance ledger-import <export.csv> --account card", "text": "Import card: ./finance/finance ledger-import <export.csv> --account card"},
        {"kind": "categorize", "title": "Categorize 3 rows", "command": "./finance/finance recategorize --rules rules.toml", "text": "x"}
      ]
    }
    """.utf8)

    @Test static func decodesTheCardFields() throws {
        let overview = try FinanceOverview.decode(full)
        #expect(overview.staleAccounts.map(\.account) == ["card", "depot"])
        #expect(overview.oldestStale?.daysSince == 120)
        #expect(overview.nextAction?.title == "Import card")
        #expect(overview.importCommand == "./finance/finance ledger-import <export.csv> --account card")
        #expect(overview.uncategorizedRows == 3)
        #expect(overview.lastMonth?.spending == "500.00" && overview.lastMonth?.statementChecked == false)
        #expect(overview.spendingTrend == .up("25.0"))
        #expect(overview.nextCharge?.description == "Stream")
        #expect(overview.uncategorized?.total == "42.00")
        #expect(overview.months.map(\.rows) == [0, 7] && overview.months.last?.net == "-50.00")
        #expect(overview.categories.map { FinanceTrend(changePct: $0.changePct) } == [.down("25.0"), nil])
    }

    @Test static func emptyLedgerAndFreshLedger() throws {
        let empty = try FinanceOverview.decode(Data(#"{"as_of": "2026-12-18", "freshness": []}"#.utf8))
        #expect(empty.isEmpty && empty.nextAction == nil && empty.lastMonth == nil && empty.uncategorizedRows == 0)

        let fresh = try FinanceOverview.decode(Data("""
        {"freshness": [{"account": "bank", "days_since": 3, "stale": false}],
         "last_month": {"month": "2026-11", "spending": "80.00", "change_pct": "-20.0", "statement_checked": true},
         "uncategorized": {"count": 0, "total": "0.00"}, "upcoming": [], "next_actions": []}
        """.utf8))
        #expect(!fresh.isEmpty && fresh.oldestStale == nil && fresh.importCommand == nil)
        #expect(fresh.spendingTrend == .down("20.0"))
    }

    @Test static func interpretsExitCodesAndBadOutput() {
        func output(_ code: Int32, _ stdout: Data, _ stderr: String = "") -> Subprocess.Output {
            Subprocess.Output(exitCode: code, stdout: stdout, stderr: Data(stderr.utf8))
        }
        func interpret(_ output: Subprocess.Output) -> Result<FinanceOverview, FinanceCLIError> {
            FinanceCLI.interpret(output, command: "overview", decode: FinanceOverview.decode)
        }
        if case .success = interpret(output(0, full)) {} else { Issue.record("expected success") }
        #expect(interpret(output(2, Data(), "Traceback\nValueError: bad ledger")) == .failure(.failed("ValueError: bad ledger")))
        #expect(interpret(output(1, Data())) == .failure(.failed("finance overview exited with 1.")))
        #expect(interpret(output(0, Data("not json".utf8))) == .failure(.invalidOutput(command: "overview")))
    }

    @Test static func storeKeepsTheLastGoodResult() async throws {
        let good = try FinanceOverview.decode(full)
        let results = Results([.success(good), .failure(.toolMissing)])
        let store = FinanceOverviewStore { await results.next() }
        #expect(store.overview == nil && store.error == nil)

        await store.refresh()
        #expect(store.overview == good && store.error == nil)
        await store.refreshIfOld()
        #expect(await results.calls == 1, "a fresh result skips the run")

        await store.refresh()
        #expect(store.overview == good, "a failed refresh keeps the cached overview")
        #expect(store.error == .toolMissing)
    }

    actor Results {
        private var queue: [Result<FinanceOverview, FinanceCLIError>]
        private(set) var calls = 0
        init(_ queue: [Result<FinanceOverview, FinanceCLIError>]) { self.queue = queue }
        func next() -> Result<FinanceOverview, FinanceCLIError> {
            calls += 1
            return queue.removeFirst()
        }
    }
}
