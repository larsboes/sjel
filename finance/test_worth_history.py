"""Synthetic checks for `finance worth-history`."""

import json
import tempfile
import unittest
from datetime import date
from decimal import Decimal
from pathlib import Path

from ledger_store import LedgerRow, apply_ledger_import
from worth_history import worth_history

TODAY = date(2026, 6, 30)
GIRO = '[[accounts]]\nid = "giro"\nname = "Giro"\nkind = "cash"\nledger = "assets:bank:giro"\n'
SCALABLE = '[[accounts]]\nid = "depot"\nname = "Depot"\nkind = "securities"\nscalable = "latest"\n'
LOAN = '[[accounts]]\nid = "loan"\nname = "Loan"\nkind = "debt"\nvalue_eur = -100\nas_of = 2026-06-01\n'
GONE = '[[accounts]]\nid = "gone"\nname = "Gone"\nkind = "securities"\nmissing = "No statement yet"\n'


def row(day, amount, category="income:salary"):
    return LedgerRow(date.fromisoformat(day), "Example", "assets:bank:giro", Decimal(amount), "EUR", category, day)  # fmt: skip


class WorthHistory(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.ledger = self.root / "Ledger"
        self.ledger.mkdir()

    def snapshot(self, day, value):
        folder = self.root / day[:4] / "Statements/Scalable" / f"{day}T080000"
        folder.mkdir(parents=True)
        holding = {"isin": "XX0000000001", "name": "Fund", "shares": 1, "market_value": value, "currency": "EUR"}  # fmt: skip
        (folder / "holdings.json").write_text(json.dumps([holding]))

    def report(self, accounts, *rows, months=36):
        apply_ledger_import(self.ledger, rows)
        path = self.ledger / "accounts.toml"
        path.write_text(accounts)
        return worth_history(path, self.ledger, TODAY, months)

    @staticmethod
    def points(report, name):
        points = next(s["points"] for s in report["series"] if s["id"] == name)
        return [(p["date"], p["value_eur"], p["carried"]) for p in points]

    def test_the_total_starts_when_every_account_has_a_value(self):
        self.snapshot("2026-05-20", 1000)
        self.snapshot("2026-06-10", 1200)
        rows = row("2026-03-05", "50.00"), row("2026-06-12", "25.00")
        report = self.report(GIRO + SCALABLE + LOAN, *rows)
        self.assertEqual(
            self.points(report, "liquid"),
            [
                ("2026-03-31", "50.00", False),
                ("2026-04-30", "50.00", False),  # rows on both sides cover it
                ("2026-05-31", "50.00", False),
                ("2026-06-12", "75.00", False),
            ],
        )
        self.assertEqual(
            self.points(report, "total"),
            [("2026-06-12", "1175.00", False)],
        )
        self.assertEqual(
            [day for day, _, _ in self.points(report, "securities")],
            ["2026-05-20", "2026-05-31", "2026-06-10", "2026-06-12"],
        )
        self.assertEqual(report["total_from"], "2026-06-12")
        self.assertEqual(report["last"], "2026-06-12")
        self.assertEqual([s["name"] for s in report["starts"]], ["Depot", "Loan"])
        self.assertEqual(report["ends"], [])

    def test_old_data_is_carried_on_and_marked(self):
        self.snapshot("2026-02-01", 1000)
        self.snapshot("2026-06-20", 1200)
        report = self.report(GIRO + SCALABLE, row("2026-02-05", "50.00"))
        self.assertEqual(
            self.points(report, "securities"),
            [
                ("2026-02-01", "1000.00", False),
                ("2026-02-28", "1000.00", False),
                ("2026-03-31", "1000.00", True),
                ("2026-04-30", "1000.00", True),
                ("2026-05-31", "1000.00", True),
                ("2026-06-20", "1200.00", False),
            ],
        )
        self.assertEqual(self.points(report, "liquid")[-1], ("2026-06-20", "50.00", True))  # fmt: skip
        self.assertEqual(report["ends"], [{"name": "Giro", "to": "2026-02-05"}])

    def test_an_opening_entry_leaves_the_time_before_unknown(self):
        self.snapshot("2026-03-15", 1000)
        opened = self.report(GIRO + SCALABLE, row("2026-04-05", "50.00", "equity:opening"))  # fmt: skip
        self.assertEqual(self.points(opened, "liquid")[0][0], "2026-04-05")

    def test_a_new_account_is_zero_before_its_first_row(self):
        self.snapshot("2026-03-15", 1000)
        fresh = self.report(GIRO + SCALABLE, row("2026-04-05", "50.00"))
        self.assertEqual(self.points(fresh, "total")[0], ("2026-03-31", "1000.00", False))  # fmt: skip

    def test_a_closed_account_keeps_its_last_balance(self):
        top = 'closed_ledger_accounts = ["assets:bank:giro"]\n'
        self.snapshot("2026-06-20", 1000)
        rows = row("2026-01-05", "50.00"), row("2026-02-05", "-50.00")
        report = self.report(top + GIRO + SCALABLE, *rows)
        self.assertEqual(self.points(report, "liquid")[-1], ("2026-06-20", "0.00", False))  # fmt: skip
        self.assertEqual(report["ends"], [])

    def test_an_account_without_data_is_named_and_not_counted(self):
        report = self.report(GIRO + GONE, row("2026-06-05", "50.00"))
        self.assertEqual(self.points(report, "total"), [("2026-06-05", "50.00", False)])
        self.assertEqual(self.points(report, "securities"), [])
        self.assertIn("Gone: no data", report["notes"][0])

    def test_an_unreadable_snapshot_is_named(self):
        self.snapshot("2026-06-01", 1000)
        self.snapshot("2026-06-02", 1000)
        (self.root / "2026/Statements/Scalable/2026-06-01T080000/holdings.json").write_text("{")  # fmt: skip
        report = self.report(SCALABLE)
        self.assertEqual(len(self.points(report, "total")), 1)
        self.assertIn("1 snapshots", report["notes"][0])

    def test_the_window_and_an_empty_ledger(self):
        report = self.report(GIRO, row("2024-01-05", "50.00"), row("2026-06-05", "1.00"), months=2)  # fmt: skip
        self.assertEqual(self.points(report, "total")[0], ("2026-04-30", "50.00", False))  # fmt: skip
        with self.assertRaisesRegex(ValueError, "at least 1"):
            self.report(GIRO, months=0)
