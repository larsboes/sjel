"""Synthetic checks for read-only comparisons. No live accounts or prices."""

import json
from dataclasses import replace
from datetime import date
from decimal import Decimal as D

from holdings import consolidate_holdings, Holding
from ledger_store import apply_ledger_import
from planning import compute_contribution_plan
from summary import summarize_vault_ledger
from cash_checks import recurring_charges, unmatched_transfers
from test_finance import AMEX_CSV, ING_CSV
from test_integrity import BANK, CARD, RENT, SALARY, TemporaryLedger, cli


DAILY = """date,close_eur,inflow_eur,outflow_eur,benchmark_index
2026-03-01,1000,0,0,100
2026-03-02,1320,200,0,105
2026-03-03,1088,0,100,95
2026-03-04,1196.80,0,0,104
"""

POLICY = """cash_reserve = 4200
monthly_living_expenses = 700
target_reserve_months = 6
upcoming_expenses = 0
monthly_contribution = 200
order_fee_eur = 1
savings_plan_fee_eur = 0
[targets]
equity = 80
bond = 20
[savings_plan]
equity = 100
bond = 50
"""


class Returns(TemporaryLedger):
    def run_series(self, content):
        path = self.root / "values.csv"
        path.write_text(content)
        return cli("performance", path)

    def test_return_matches_both_upstream_calculations(self):
        rc, data = self.run_series(DAILY)
        self.assertEqual(rc, 0)
        self.assertEqual(data["return_pct"], "8.90")
        self.assertEqual(data["difference_pp"], "4.90")
        self.assertEqual(data["max_drawdown_pct"], "-10.00")
        self.assertEqual(data["benchmark_max_drawdown_pct"], "-9.52")
        self.assertEqual(data["net_contributions_eur"], "100.00")
        self.assertEqual(data["gain_eur"], "96.80")

    def test_simultaneous_flows_are_not_netted_before_return(self):
        body = "\n".join(DAILY.splitlines()[:3]).replace("1320,200,0", "1220,200,100")
        self.assertEqual(self.run_series(body)[1]["return_pct"], "10.00")

    def test_missing_and_unusable_valuations(self):
        for old, new in [
            ("03-03", "03-04"),
            ("03-04", "03-05"),
            ("1320", "0"),
            ("200", "-10"),
            ("1000,0", "1000,1"),
            ("105", "NaN"),
            ("105", "0"),
            ("1320", ""),
            ("1320", "1.001"),
        ]:
            with self.subTest(old=old, new=new):
                self.assertEqual(self.run_series(DAILY.replace(old, new))[0], 2)
        self.assertEqual(self.run_series("\n".join(DAILY.splitlines()[:2]))[0], 2)

    def test_real_paths_and_stress(self):
        path = self.root / "goals.toml"
        config = """initial_eur = 1000
goal_today_eur = 2000
years = 2
inflation_pct = 10
[scenarios.saving]
annual_return_pct = 0
monthly_eur = [100, 0]
[scenarios.shock]
annual_return_pct = [-50, 100]
monthly_eur = 0
"""
        path.write_text(config)
        rc, data = cli("project", path)
        self.assertEqual(rc, 0)
        self.assertEqual(data["saving"]["years"][0]["gap_eur"], "0.00")
        self.assertEqual(data["saving"]["years"][1]["today_eur"], "1818.18")
        self.assertEqual(data["shock"]["years"][0]["nominal_eur"], "500.00")
        self.assertEqual(data["shock"]["years"][1]["nominal_eur"], "1000.00")
        for invalid in ("[-100, 0]", "[0]", "nan", "true"):
            path.write_text(config.replace("[-50, 100]", invalid))
            self.assertEqual(cli("project", path)[0], 2)


class CashChecks(TemporaryLedger):
    def test_intermediate_running_balances_and_same_day_order(self):
        for bad in ("3.265,94;EUR", "3.264,94;USD", ";EUR"):
            self.assertEqual(
                self.run_import(ING_CSV.replace("3.264,94;EUR", bad), "--apply")[0], 2
            )
            self.assertFalse(self.ledger.exists())
        lines = ING_CSV.replace("01.08.2026", "03.08.2026").splitlines()
        for order in (lines[-2:], lines[-2:][::-1]):
            rc, report = self.run_import(
                "\n".join(lines[:-2] + order),
                "--opening-balance",
                "164.94",
                "--closing-balance",
                "2500",
            )
            self.assertEqual(rc, 0)
            self.assertTrue(report["balance_check"]["running_balance_matched"])
            self.assertEqual(report["latest_running_balance"], "2500.00")

    def test_paired_statement_cycle_and_replay_in_both_orders(self):
        rules = self.root / "rules.toml"
        rules.write_text("""[[rules]]
name="pay"
match="ACME"
account="income:salary"
[[rules]]
name="food"
match="REWE"
account="expenses:food"
""")
        controls = self.root / "statements.csv"
        controls.write_text(
            "month,account,opening,closing,count\n"
            f"2026-08,{BANK},164.94,2500,2\n2026-08,{CARD},-764.94,-34.15,3\n"
        )
        sources = [(ING_CSV, "164.94", "2500"), (AMEX_CSV, "-764.94", "-34.15")]
        for order in (sources, sources[::-1]):
            self.ledger = self.root / order[0][1]
            for replay in (False, True):
                for body, opening, closing in order:
                    rc, report = self.run_import(
                        body,
                        "--apply",
                        "--opening-balance",
                        opening,
                        "--closing-balance",
                        closing,
                        "--rules",
                        rules,
                        "--period-start",
                        "2026-08-01",
                        "--period-end",
                        "2026-08-31",
                    )
                    self.assertEqual(rc, 0)
                    self.assertTrue(report["balance_check"]["matched"])
                    self.assertEqual(
                        report["new_count"], 0 if replay else report["total_rows"]
                    )
            rc, report = cli(
                "summary", "--ledger-dir", self.ledger, "--statements", controls
            )
            self.assertEqual(rc, 0)
            self.assertTrue(report["decision_ready"])
            self.assertEqual(report["totals"]["transfers"], "0.00")
            self.assertEqual(report["totals"]["income"], "3100.00")
            self.assertEqual(report["totals"]["living"], "34.15")

    def test_month_end_charge_increase_and_stale_series(self):
        rows = [
            replace(RENT, txn_date=date(2026, m, d), source_id=str(m))
            for m, d in [(1, 31), (2, 28), (3, 31)]
        ]
        rows[2] = replace(rows[2], amount=D(-730))
        for category in ("income:salary", "transfers:investment", "transfers:bank"):
            self.assertFalse(
                recurring_charges(
                    [replace(r, category=category) for r in rows], date(2026, 4, 1)
                )
            )
        result = summarize_vault_ledger(rows)["recurring_candidates"]
        self.assertEqual(result[0]["next_date"], "2026-04-30")
        self.assertEqual(result[0]["change_eur"], "30.00")
        self.assertFalse(recurring_charges(rows, date(2026, 5, 1)))
        self.assertFalse(recurring_charges(rows + [rows[-1]], date(2026, 4, 1)))

    def test_transfers_need_evidence_and_unique_counterpart(self):
        debit = replace(RENT, category=CARD)
        credit = replace(
            SALARY, account=CARD, amount=D(700), category="transfers:card-repayment"
        )
        self.assertEqual(unmatched_transfers([debit, credit], 5), [])
        for other in (
            replace(credit, account=BANK),
            replace(credit, txn_date=date(2026, 2, 1)),
            replace(credit, amount=D(600)),
            replace(credit, account="assets:other"),
        ):
            self.assertEqual(len(unmatched_transfers([debit, other], 5)), 2)
        self.assertEqual(
            len(
                unmatched_transfers(
                    [debit, credit, replace(debit, source_id="other")], 5
                )
            ),
            3,
        )

    def test_checked_budget_blocks_missing_proof_unpaired_transfers_and_overspending(
        self,
    ):
        apply_ledger_import(self.ledger, [SALARY, RENT])
        policy = self.root / "policy.toml"
        policy.write_text(POLICY)
        holdings = self.root / "holdings.json"
        holdings.write_text(
            '[{"broker":"A","isin":"TEST","asset_class":"equity","shares":2,"market_value":500}]'
        )
        controls = self.root / "holdings.csv"
        controls.write_text(
            "as_of,broker,isin,shares,market_value,currency\n2026-01-31,A,TEST,2,500,EUR\n"
        )
        statements = self.root / "checks.csv"
        header = "month,account,opening,closing,count\n"
        statements.write_text(header + f"2026-01,{BANK},0,300,2\n")
        args = [
            "allocate",
            "--illustrate",
            "--policy",
            policy,
            "--holdings",
            holdings,
            "--ledger-dir",
            self.ledger,
            "--statements",
            statements,
            "--from",
            "2026-01-01",
            "--to",
            "2026-01-31",
        ]
        self.assertEqual(cli(*args)[0], 2)
        args.extend(["--check-positions", controls])
        rc, data = cli(*args)
        self.assertEqual(rc, 0)
        self.assertEqual(data["budget_check"]["investable_surplus"], "300.00")
        self.assertEqual(data["scenarios"]["savings_plan"]["unspent"], "50.00")
        self.assertEqual(data["scenarios"]["savings_plan"]["fees"], "0.00")
        self.assertEqual(data["scenarios"]["pro_rata"]["fees"], "2.00")
        for name in ("savings_plan", "pro_rata", "buy_only_rebalance"):
            scenario = data["scenarios"][name]
            self.assertEqual(
                sum(map(D, scenario["orders"].values()))
                + D(scenario["fees"])
                + D(scenario["unspent"]),
                200,
            )
        for extra in [
            ("--contribution", "301"),
            ("--to", "2026-02-28"),
            ("--from", "2026-01-02"),
            ("--cash-reserve", "4000"),
        ]:
            self.assertEqual(cli(*args, *extra)[0], 2)
        policy.write_text(POLICY.replace("700", "850").replace("4200", "5100"))
        self.assertEqual(cli(*args)[0], 2)
        policy.write_text(POLICY)
        apply_ledger_import(
            self.ledger, [replace(RENT, amount=D(-10), category=CARD, source_id="card")]
        )
        statements.write_text(header + f"2026-01,{BANK},0,290,3\n")
        self.assertEqual(cli(*args)[0], 2)

    def test_minimum_applies_after_fees(self):
        policy = dict(
            cash_reserve=4200,
            monthly_living_expenses=700,
            target_reserve_months=6,
            upcoming_expenses=0,
            monthly_contribution=25,
            order_fee_eur=1,
            targets={"equity": 100},
        )
        result = compute_contribution_plan(policy, {"equity": D(100)})["scenarios"][
            "pro_rata"
        ]
        self.assertEqual((result["fees"], result["unspent"]), ("0.00", "25.00"))
        for schedule in (
            {"equity": 25},
            {"equity": -10},
            {"unknown": 20},
            {"equity": 50},
        ):
            with self.assertRaises(ValueError):
                compute_contribution_plan(
                    dict(policy, savings_plan=schedule), {"equity": D(100)}
                )


class BrokerExports(TemporaryLedger):
    def test_scalable_cli_holdings_and_currency(self):
        path = self.root / "positions.json"
        item = dict(
            kind="security",
            isin="TEST",
            quantity="1.25",
            valuation="155",
            valuation_currency="EUR",
        )
        data = dict(
            portfolio_id="sample",
            count=1,
            security_count=1,
            crypto_items=[],
            crypto_count=0,
        )
        for update in (
            {},
            {"valuation_currency": "USD"},
            {"valuation_currency": None},
            {"pending_quantity": 1},
            {"quantity": None},
            {"quote_is_outdated": True},
        ):
            body = dict(data, items=[item | update])
            path.write_text(
                json.dumps(dict(ok=True, command="broker.holdings", data=body))
            )
            rc, report = cli("portfolio", path)
            if not update:
                self.assertEqual(report["positions"][0]["brokers"], ["sample"])
                self.assertEqual(report["total_market_value"], "155.00")
            else:
                self.assertEqual(rc, 2)

    def test_scalable_unit_cost_becomes_the_cost_basis(self):
        path = self.root / "positions.json"
        item = dict(isin="TEST", quantity="4", valuation="155", fifo_price="6.255")
        for update, cost in (
            ({}, "25.02"),
            ({"cost_basis": "30"}, "30.00"),
            ({"quote_currency": "USD"}, None),
            ({"fifo_price": None}, None),
        ):
            path.write_text(json.dumps([item | update]))
            rc, report = cli("portfolio", path)
            self.assertEqual(rc, 0)
            self.assertEqual(report["performance_known"], cost is not None)
            if cost:
                self.assertEqual(report["total_cost_basis"], cost)

    def test_scalable_activity_counts_both_streams_and_refuses_partial_pages(self):
        paths = [self.root / name for name in ("one.json", "two.json")]
        empty = dict(cursor=None, total=0, count=0, items=[])
        trade = dict(
            status="FILLED",
            id="example",
            summary_type="BrokerSecurityTransactionSummary",
        )
        first = dict(
            portfolio_id="sample",
            account_id="holder",
            cursor="next",
            count=1,
            items=[trade],
            total=2,
            crypto=dict(empty, items=[dict(trade, id="coin")], total=1, count=1),
        )
        second = dict(
            first,
            cursor=None,
            items=[dict(trade, id="other")],
            crypto=dict(empty, total=1),
        )
        paths[0].write_text(
            json.dumps(dict(ok=True, command="broker.transactions", data=first))
        )
        self.assertEqual(cli("scalable-review", paths[0])[0], 2)
        paths[1].write_text(json.dumps(second))
        rc, data = cli("scalable-review", *paths)
        self.assertEqual(rc, 0)
        self.assertEqual((data["broker"], data["crypto"]), (2, 1))
        for change in (
            {"total": 4},
            {"crypto": None},
            {"account_id": "other"},
            {"items": [trade]},
            {"crypto": dict(empty, cursor="next")},
            {"count": 0},
        ):
            paths[1].write_text(json.dumps(second | change))
            self.assertEqual(cli("scalable-review", *paths)[0], 2)

    def test_partial_fees_never_become_a_whole_portfolio_ratio(self):
        snapshot = self.root / "portfolio.json"
        snapshot.write_text(
            '[{"isin":"A","market_value":1000},{"isin":"B","market_value":3000}]'
        )
        info = self.root / "data.json"
        args = ("portfolio", snapshot, "--fund-data", info)
        for rates, expected in [({"A": 0.4}, None), ({"A": 0.4, "B": 0.2}, "0.2500")]:
            info.write_text(
                json.dumps({"country_pct": {"A": {"DE": 40}}, "annual_fee_pct": rates})
            )
            rc, report = cli(*args)
            self.assertEqual(rc, 0)
            data = report["fund_data"]
            self.assertEqual(data["country_pct"]["coverage_pct"], "10.00")
            self.assertEqual(data["fees"]["weighted_pct"], expected)
        for bad in (
            {"sector_pct": {"A": {"Tech": 101}}},
            {"annual_fee_pct": {"B": -1}},
        ):
            info.write_text(json.dumps(bad))
            self.assertEqual(cli(*args)[0], 2)

    def test_overlap_only_counts_mapped_exposure(self):
        holdings = [Holding(k, k, D(1), D(100), None) for k in ("A", "B", "C")]
        data = consolidate_holdings(
            holdings, etf_lookthrough={"A": {"Firm": 50}, "B": {"Firm": 25}}
        )
        self.assertEqual(data["overlap"][0]["instruments"], ["A", "B"])
        self.assertEqual(data["lookthrough_coverage_pct"], "25.00")


class TaxOrders(TemporaryLedger):
    def test_usage_and_unassigned_allowance_are_different(self):
        path = self.root / "orders.csv"
        header = "as_of,institution,order_eur,used_eur,stock_loss_eur,other_loss_eur\n"
        first = "2026-03-31,A,500,200,30,0\n"
        second = "2026-03-31,B,400,300,0,20\n"
        args = ("tax-review", path, "--allowance-eur", "1000")
        path.write_text(header + first + second)
        rc, data = cli(*args)
        self.assertEqual(rc, 0)
        self.assertEqual(data["unused_orders_eur"], "400.00")
        self.assertEqual(data["unassigned_eur"], "100.00")
        self.assertEqual(data["institutions"]["a"]["stock_loss_eur"], "30.00")
        for bad in (
            first.lower(),
            second.replace("03-31", "04-30"),
            second.replace("400", "501"),
            second.replace("300", "500"),
            second.replace(",20", ","),
            second.replace(",20", ",-1"),
        ):
            path.write_text(header + first + bad)
            self.assertEqual(cli(*args)[0], 2)
