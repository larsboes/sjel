"""Offline regressions for imports, statement checks and contribution scenarios."""

import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stdout, redirect_stderr
from dataclasses import replace
from datetime import date, timedelta
from decimal import Decimal as D
from pathlib import Path
from unittest.mock import patch

import finance as f
from holdings import consolidate_holdings, Holding
from importers import BankRow, parse_amex_csv
from ledger_import import reconcile_rows_against_ledger
from ledger_store import apply_ledger_import, LedgerRow, load_vault_ledger
from planning import compute_contribution_plan
from rules import RulesConfig
from summary import summarize_vault_ledger
import ledger_import
import ledger_store
from coverage_report import dashboard, update_note, START, END
from test_finance import AMEX_CSV, ING_CSV

DAY = date(2026, 1, 2)
CARD = "liabilities:card:amex"
BANK = "assets:bank:ing"
CHARGE = BankRow(
    2,
    DAY,
    "Cafe",
    "Cafe",
    D("-10"),
    "EUR",
    "sample-a",
    "card-charge",
    source_format="amex",
)
SALARY = LedgerRow(DAY, "Pay", BANK, D(1000), "EUR", "income:salary", "one")
RENT = LedgerRow(DAY, "Rent", BANK, D(-700), "EUR", "expenses:housing", "two")
TR = """datetime,date,account_type,category,type,asset_class,name,symbol,shares,price,amount,fee,tax,currency,original_amount,original_currency,fx_rate,description,transaction_id,counterparty_name,counterparty_iban,payment_reference,mcc_code
2026-03-01T10:00:00Z,2026-03-01,DEFAULT,TRADING,BUY,ETF,World,EXAMPLE,1,100,-100.000000,-1,,EUR,,,,,sample-buy,,,,
2026-03-02T10:00:00Z,2026-03-02,DEFAULT,CASH,DIVIDEND,,World,EXAMPLE,,,10,,-2,EUR,,,,,sample-div,,,,
2026-03-03T10:00:00Z,2026-03-03,DEFAULT,CASH,CARD_ORDERING_FEE,,,,,,0.000000,-5,,EUR,,,,Example,sample-fee,,,,
"""


def reconcile(rows, existing=(), **kwargs):
    return reconcile_rows_against_ledger(rows, CARD, existing, RulesConfig(), **kwargs)


def cli(*args):
    out = io.StringIO()
    with redirect_stdout(out), redirect_stderr(io.StringIO()):
        status = f.main([str(a) for a in args] + ["--json"])
    return status, json.loads(out.getvalue()) if out.getvalue() else None


class TemporaryLedger(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.ledger = self.root / "Ledger"

    def run_import(self, body, *args):
        path = self.root / "export.csv"
        path.write_text(body, encoding="utf-8")
        return cli("ledger-import", path, "--ledger-dir", self.ledger, *args)


class ImportIntegrity(TemporaryLedger):
    def test_strong_ids_win_even_when_reordered(self):
        first = reconcile([CHARGE])[0].ledger_row
        other = replace(CHARGE, external_id="sample-b", description="Pharmacy")
        tomorrow = replace(
            CHARGE, external_id="sample-c", txn_date=DAY + timedelta(days=1)
        )
        for batch in ([CHARGE, other, tomorrow], [other, tomorrow, CHARGE]):
            result = reconcile(batch, [first])
            self.assertEqual(
                [x.row.external_id for x in result if x.status == "new"],
                ["sample-b", "sample-c"],
            )

    def test_repeated_or_conflicting_id_fails(self):
        with self.assertRaises(ValueError):
            reconcile([CHARGE, CHARGE])
        with self.assertRaises(ValueError):
            reconcile(
                [replace(CHARGE, amount=D(-11))], [reconcile([CHARGE])[0].ledger_row]
            )

    def test_legacy_is_a_candidate_not_an_automatic_duplicate(self):
        old = replace(reconcile([CHARGE])[0].ledger_row, source_id="legacy")
        other = replace(CHARGE, external_id="sample-b")
        first, second = reconcile([CHARGE, other], [old])
        self.assertEqual([first.status, second.status], ["review", "review"])
        choices = {item.ledger_row.source_id: "legacy" for item in (first, second)}
        with self.assertRaises(ValueError):
            reconcile([CHARGE, other], [old], decisions=choices)
        choices[second.ledger_row.source_id] = "new"
        result = reconcile([CHARGE, other], [old], decisions=choices)
        self.assertEqual([x.status for x in result], ["duplicate_exact", "new"])

    def test_unrelated_opposite_amount_is_not_a_transfer(self):
        dividend = replace(
            SALARY,
            account="assets:broker:cash",
            category="income:investments:dividends",
            amount=D(10),
        )
        result = reconcile([CHARGE], [dividend])[0]
        self.assertIsNone(result.transfer_match)
        self.assertEqual(result.ledger_row.category, "expenses:uncategorized")

    def test_refund_reduces_spending_and_repayment_is_not_income(self):
        rows = [i.ledger_row for i in reconcile(parse_amex_csv(AMEX_CSV))]
        report = summarize_vault_ledger(rows)
        self.assertEqual(report["totals"]["living"], "34.15")
        self.assertEqual(report["totals"]["income"], "0.00")
        self.assertEqual(report["totals"]["transfers"], "764.94")

    def test_bad_balances_never_write(self):
        for args in (
            ["--opening-balance", "0"],
            ["--closing-balance", "0"],
            ["--opening-balance", "1", "--closing-balance", "2"],
        ):
            rc, _ = self.run_import(ING_CSV, "--apply", *args)
            self.assertNotEqual(rc, 0)
            self.assertFalse(self.ledger.exists())

    def test_vault_requires_balances_and_replay_is_a_noop(self):
        with patch.object(
            ledger_import, "default_ledger_dir", return_value=self.ledger
        ):
            self.assertNotEqual(self.run_import(ING_CSV, "--apply")[0], 0)
            args = [
                "--apply",
                "--opening-balance",
                "164.94",
                "--closing-balance",
                "2500",
                "--period-start",
                "2026-08-01",
                "--period-end",
                "2026-08-31",
            ]
            self.assertEqual(self.run_import(ING_CSV, *args)[1]["new_count"], 2)
            self.assertEqual(self.run_import(ING_CSV, *args)[1]["new_count"], 0)

    def test_cli_review_blocks_whole_batch_then_replays(self):
        rows = parse_amex_csv(AMEX_CSV)
        old = replace(reconcile(rows)[0].ledger_row, source_id="legacy")
        apply_ledger_import(self.ledger, [old])
        args = ["--apply", "--opening-balance", "0", "--closing-balance", "730.79"]
        rc, data = self.run_import(AMEX_CSV, *args)
        self.assertNotEqual(rc, 0)
        self.assertFalse(data["applied"])
        self.assertEqual(len(load_vault_ledger(self.ledger)), 1)
        review = self.root / "review.json"
        review.write_text(json.dumps(data["suggested_review"]))
        for expected in [2, 0]:
            rc, data = self.run_import(AMEX_CSV, *args, "--review", review)
            self.assertEqual(rc, 0)
            self.assertEqual(data["new_count"], expected)
        self.assertEqual(len(load_vault_ledger(self.ledger)), 3)

    def test_projected_statement_rejects_ledger_only_rows(self):
        old = replace(RENT, txn_date=date(2026, 8, 2))
        apply_ledger_import(self.ledger, [old])
        args = [
            "--apply",
            "--opening-balance",
            "164.94",
            "--closing-balance",
            "2500",
            "--period-start",
            "2026-08-01",
            "--period-end",
            "2026-08-31",
        ]
        rc, data = self.run_import(ING_CSV, *args)
        self.assertNotEqual(rc, 0)
        self.assertTrue(data["balance_check"]["matched"])
        self.assertEqual(load_vault_ledger(self.ledger), [old])

    def test_native_transaction_id_and_net_cash(self):
        rc, data = self.run_import(TR)
        self.assertEqual(rc, 0)
        self.assertEqual(data["detected_source"], "trade-republic")
        self.assertEqual(data["net"], "-98.00")
        buy, dividend, fee = data["transactions"]
        self.assertEqual(buy["external_id"], "sample-buy")
        self.assertIn("EXAMPLE", buy["description"])
        self.assertEqual(buy["category"], "transfers:investment")
        self.assertEqual(dividend["amount"], "8.00")
        self.assertEqual(fee["category"], "expenses:banking:fees")

    def test_invalid_export_does_not_skip_rows(self):
        for bad in (
            TR.replace("TRADING", "CORPORATE_ACTION"),
            TR.replace("sample-buy", ""),
            ING_CSV.replace("-764,94", ""),
            AMEX_CSV.replace("54,14", ""),
            TR.replace(",EUR,", ",USD,", 1),
        ):
            self.assertNotEqual(self.run_import(bad, "--apply")[0], 0)
        self.assertFalse(self.ledger.exists())

    def test_reject_stale_snapshot_and_bad_ledger(self):
        apply_ledger_import(self.ledger, [SALARY])
        with self.assertRaises(ValueError):
            apply_ledger_import(self.ledger, [RENT], existing=[])
        path = self.ledger / "2026.csv"
        bad = path.read_bytes() + b"bad,row\n"
        path.write_bytes(bad)
        with self.assertRaises(ValueError):
            apply_ledger_import(self.ledger, [RENT])
        self.assertEqual(path.read_bytes(), bad)

    def test_rollback_failed_second_year(self):
        apply_ledger_import(self.ledger, [SALARY])
        old = (self.ledger / "2026.csv").read_bytes()
        original = os.replace

        def fail_second(src, dest):
            if dest.name == "2027.csv":
                raise OSError("simulated failure")
            original(src, dest)

        with (
            patch.object(ledger_store.os, "replace", side_effect=fail_second),
            self.assertRaises(OSError),
        ):
            apply_ledger_import(
                self.ledger,
                [RENT, replace(RENT, txn_date=date(2027, 1, 1), source_id="third")],
            )
        self.assertEqual((self.ledger / "2026.csv").read_bytes(), old)
        self.assertEqual(len(list(self.ledger.iterdir())), 1)


class Coverage(TemporaryLedger):
    def test_internal_gap_or_missing_salary_blocks_estimates(self):
        for other in (
            replace(RENT, txn_date=date(2026, 2, 1)),
            replace(SALARY, txn_date=date(2026, 3, 1), source_id="second"),
        ):
            rep = summarize_vault_ledger([SALARY, other], cash_reserve=D(100))
            self.assertIsNone(rep["totals"]["savings_rate_pct"])
            self.assertIsNone(rep["monthly_average"]["investable_surplus"])
            self.assertIsNone(rep["liquidity"])
            self.assertFalse(rep["decision_ready"])

    def test_monthly_proof_and_dashboard_update(self):
        apply_ledger_import(self.ledger, [SALARY, RENT])
        note = self.ledger / "Ledger.md"
        note.write_text(f"intro\n{START}\nold\n{END}\nend\n")
        proof = self.root / "statement.csv"
        header = "month,account,opening,closing,count\n"
        for closing, count, ok in [(300, 2, True), (301, 2, False), (300, 1, False)]:
            proof.write_text(header + f"2026-01,{BANK},0,{closing},{count}\n")
            rc, rep = cli(
                "summary",
                "--ledger-dir",
                self.ledger,
                "--dashboard",
                "--apply",
                "--statements",
                proof,
            )
            self.assertEqual(rc, 0)
            self.assertEqual(rep["decision_ready"], ok)
            self.assertEqual("Recorded cash flow" in note.read_text(), ok)
            before = note.read_bytes()
            update_note(self.ledger, dashboard(rep))
            self.assertEqual(note.read_bytes(), before)
            self.assertTrue(note.read_text().startswith("intro\n"))
            self.assertTrue(note.read_text().endswith("end\n"))

    def test_missing_account_and_statement_discontinuity(self):
        feb = replace(SALARY, txn_date=date(2026, 2, 1), source_id="next")
        proof = self.root / "proof.csv"
        proof.write_text(
            "month,account,opening,closing,count\n"
            f"2026-01,{BANK},0,1000,1\n2026-02,{BANK},990,1990,1\n"
            f"2026-01,{CARD},0,0,0\n"
        )
        data = summarize_vault_ledger([SALARY, feb], statements=proof)
        self.assertFalse(data["decision_ready"])
        month = data["coverage"]["months"][1]
        self.assertEqual(month["missing"], [CARD])
        self.assertEqual(month["mismatch"], [BANK])

    def test_empty_and_unmarked_dashboard(self):
        self.assertIn("No transactions", dashboard(summarize_vault_ledger([])))
        self.ledger.mkdir()
        note = self.ledger / "Ledger.md"
        note.write_text("owner text")
        with self.assertRaises(ValueError):
            update_note(self.ledger, "generated")
        self.assertEqual(note.read_text(), "owner text")

    def test_opening_balance_does_not_reduce_spending(self):
        opening = replace(SALARY, category="equity:opening-balances")
        self.assertEqual(
            summarize_vault_ledger([opening, RENT])["totals"]["living"], "700.00"
        )


class Planning(TemporaryLedger):
    policy = dict(
        targets={"equity": 80, "bonds": 20},
        monthly_living_expenses=1000,
        cash_reserve=6000,
        target_reserve_months=6,
        upcoming_expenses=0,
        monthly_contribution=10,
        min_order_eur=25,
    )

    def test_reject_unmapped_or_invalid_inputs(self):
        with self.assertRaises(ValueError):
            compute_contribution_plan(
                self.policy, {"equity": D(1000), "unclassified": D(9000)}
            )
        for bad in (
            {"targets": {"equity": -10, "bonds": 110}},
            {"cash_reserve": -1},
            {"monthly_contribution": "NaN"},
            {"currency": "USD"},
            {"targets": {"equity": 80}},
        ):
            with self.assertRaises(ValueError):
                compute_contribution_plan(self.policy | bad, {"equity": D(1)})

    def test_minimum_and_rounding_conserve_cash(self):
        for budget in ["0", "10", "25", "34.53", "200.01", "4500.03"]:
            plan = compute_contribution_plan(
                self.policy | {"monthly_contribution": budget}, {"equity": D(1000)}
            )
            for scenario in ("pro_rata", "buy_only_rebalance"):
                result = plan["scenarios"][scenario]
                amounts = [D(n) for n in result["orders"].values()]
                self.assertTrue(all(n >= 25 for n in amounts))
                self.assertEqual(sum(amounts) + D(result["unspent"]), D(budget))
                if D(budget) < 25:
                    self.assertFalse(amounts)

    def test_mixed_currency_rejected(self):
        position = Holding("A", "A", D(1), D(100), None)
        with self.assertRaises(ValueError):
            consolidate_holdings(
                [position, replace(position, currency="USD", broker="other")]
            )

    def test_statement_checks_positions_before_consolidation(self):
        path = self.root / "sample.csv"
        path.write_text(
            "ISIN;Stück;Marktwert;Währung;Depot\nEXAMPLE;0,125;100,00;EUR;Broker\n"
        )
        statement = self.root / "check.csv"
        header = "as_of,broker,isin,shares,market_value,currency\n"
        position = "2026-03-31,Broker,EXAMPLE,0.125,100,EUR\n"
        statement.write_text(header + position)
        args = ["portfolio", path, "--check-positions", statement]
        rc, data = cli(*args)
        self.assertEqual(rc, 0)
        self.assertEqual(
            data["position_check"], {"as_of": "2026-03-31", "matched": True}
        )
        for row in (
            position.replace("0.125", "125"),
            position.replace("100", "99"),
            position + position,
        ):
            statement.write_text(header + row)
            self.assertNotEqual(cli(*args)[0], 0)

    def test_incomplete_snapshots_fail_closed(self):
        path = self.root / "sample.json"
        asset = {"isin": "TEST", "market_value": 20}
        for data in (
            {"items": [asset], "crypto_items": [asset]},
            {"items": [asset], "cursor": "next"},
            [asset, {"isin": "X"}],
            [asset, asset],
            [dict(asset, currency="USD")],
            [],
        ):
            path.write_text(json.dumps(data))
            self.assertNotEqual(cli("portfolio", path)[0], 0)
