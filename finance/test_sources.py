"""Synthetic checks for `finance sources`."""

import tempfile
import unittest
from datetime import date
from decimal import Decimal
from pathlib import Path

from ledger_store import LedgerRow, apply_ledger_import
from sources import FETCH, sources

TODAY = date(2026, 6, 30)
CONFIG = """closed_ledger_accounts = ["assets:bank:closed"]

[[accounts]]
id = "giro"
name = "Giro"
kind = "cash"
ledger = "assets:bank:ing"

[[accounts]]
id = "loan"
name = "Loan"
kind = "debt"
value_eur = -100
as_of = 2026-01-31

[[accounts]]
id = "depot"
name = "Depot"
kind = "securities"
scalable = "latest"

[[accounts]]
id = "old"
name = "Old depot"
kind = "securities"
missing = "No statement yet"
"""


def row(day, account):
    return LedgerRow(date.fromisoformat(day), "Example", account, Decimal("1.00"), "EUR", "income:other", f"{day}-{account}")  # fmt: skip


class Sources(unittest.TestCase):
    def test_lists_the_age_and_the_next_step(self):
        with tempfile.TemporaryDirectory() as tmp:
            ledger = Path(tmp).resolve() / "Ledger"
            apply_ledger_import(
                ledger,
                [
                    row("2026-06-20", "assets:bank:ing"),
                    row("2026-03-01", "assets:bank:other"),
                    row("2026-01-01", "assets:bank:closed"),
                ],
            )
            path = ledger / "accounts.toml"
            path.write_text(CONFIG)
            rows = sources(path, ledger, TODAY)["sources"]
        self.assertEqual(
            [(r["name"], r["state"], r["days_old"]) for r in rows],
            [
                ("Depot", "missing", None),
                ("Old depot", "missing", None),
                ("Loan", "stale", 150),
                ("assets:bank:other", "stale", 121),
                ("Giro", "current", 10),
            ],
        )
        steps = {r["name"]: r["next"] for r in rows}
        self.assertEqual(steps["Depot"]["command"], FETCH)
        self.assertEqual(steps["Old depot"]["text"], "No statement yet")
        self.assertEqual(steps["Loan"]["action"], "edit")
        self.assertIn("--account assets:bank:other", steps["assets:bank:other"]["command"])  # fmt: skip
        self.assertIsNone(steps["Giro"])
