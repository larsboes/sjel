"""Synthetic checks for `finance flows`."""

import unittest
from datetime import date
from decimal import Decimal

from flows import flows
from ledger_store import LedgerRow
from overview import build_overview

TODAY = date(2026, 12, 22)


def row(day, category, amount):
    values = {
        "txn_date": date.fromisoformat(day),
        "description": "x",
        "account": "assets:bank:giro",
        "amount": Decimal(amount),
        "currency": "EUR",
        "category": category,
        "source_id": f"{day}{category}{amount}",
    }
    return LedgerRow(
        **{k: v for k, v in values.items() if k in LedgerRow.__annotations__}
    )


def period(rows, name="month"):
    return next(p for p in flows(rows, TODAY)["periods"] if p["id"] == name)


def amounts(entries):
    return {entry["name"]: entry["eur"] for entry in entries}


class FlowsTests(unittest.TestCase):
    rows = [
        row("2026-11-01", "income:salary", "2000"),
        row("2026-11-02", "expenses:food:groceries", "-300"),
        row("2026-11-03", "expenses:food:dining-out", "-100"),
        row("2026-11-04", "expenses:refunds:paypal", "50"),
        row("2026-11-05", "transfers:investment", "-400"),
        row("2026-11-06", "transfers:bank", "-900"),
        row("2026-11-07", "equity:opening-balances", "-5000"),
        row("2026-12-01", "expenses:food:groceries", "-999"),
    ]

    def test_both_sides_balance_and_match_the_overview(self):
        report = period(self.rows)
        self.assertEqual(
            amounts(report["incoming"]), {"Salary": "2000.00", "Refunds": "50.00"}
        )
        self.assertEqual(
            amounts(report["outgoing"]),
            {"Kept": "1250.00", "Invested": "400.00", "Food": "400.00"},
        )
        self.assertEqual(report["total_eur"], "2050.00")
        net = build_overview(self.rows, as_of=TODAY, months=1)["cash_flow"]["totals"][
            "net"
        ]
        self.assertEqual(net, "1650.00")  # kept plus invested
        food = report["outgoing"][-1]["parts"]
        self.assertEqual(amounts(food), {"Groceries": "300.00", "Dining out": "100.00"})

    def test_spending_more_than_income_comes_from_savings(self):
        report = period([row("2026-11-01", "income:salary", "100"), row("2026-11-02", "expenses:uncategorized", "-250")])  # fmt: skip
        self.assertEqual(
            amounts(report["incoming"]), {"Salary": "100.00", "From savings": "150.00"}
        )
        self.assertEqual(report["uncategorized_pct"], "100.0")
        self.assertEqual(report["outgoing"][0]["parts"], [])

    def test_a_long_tail_becomes_other_and_the_total_stays(self):
        rows = [
            row("2026-11-01", f"expenses:kind{n:02}", str(-n)) for n in range(1, 15)
        ]
        report = period(rows)
        spending = [
            entry for entry in report["outgoing"] if entry["kind"] == "spending"
        ]
        self.assertEqual((len(spending), spending[-1]["name"]), (9, "Other"))
        self.assertEqual(
            sum(Decimal(entry["eur"]) for entry in spending), sum(range(1, 15))
        )

    def test_no_rows_and_foreign_rows(self):
        self.assertEqual(period([])["incoming"], [])
        foreign = self.rows[0].__class__(**{**self.rows[0].__dict__, "currency": "USD"})
        with self.assertRaisesRegex(ValueError, "non-EUR"):
            flows([foreign], TODAY)


if __name__ == "__main__":
    unittest.main()
