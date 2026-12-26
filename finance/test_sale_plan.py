import contextlib
import copy
import io
import json
import tempfile
import unittest
from decimal import Decimal as D
from pathlib import Path

from finance import main
from sale_plan import compare, fifo_gain, settle_year, withholding_rate

RATE = withholding_rate(D(0))
PLAN = {
    "allowance_eur": 1000,
    "tax_years": [
        {"institution": "A", "year": 2026, "order_eur": 600, "other_loss_eur": 50},
        {"institution": "A", "year": 2027, "order_eur": 600},
        {"institution": "B", "year": 2026, "order_eur": 400, "used_eur": 100},
        {"institution": "B", "year": 2027, "order_eur": 400},
    ],
    "positions": [
        {
            "id": "ACME",
            "institution": "A",
            "pot": "stock",
            "price_eur": 150,
            "lots": [["2024-05-02", 6, 120], ["2022-03-01", 4, 90]],
        },
        {"id": "LOSS", "institution": "A", "pot": "stock", "value_eur": 100, "gain_eur": -900},
        {
            "id": "FUND",
            "institution": "A",
            "pot": "other",
            "exempt_pct": 30,
            "value_eur": 5000,
            "gain_eur": 2000,
        },
    ],
}  # fmt: skip


def run(*sales, **changes):
    plan = copy.deepcopy(PLAN) | changes
    return compare(plan | {"scenarios": {"s": list(sales)}})["s"]


def row(result, institution, year):
    return next(
        r
        for r in result["years"]
        if (r["institution"], r["year"]) == (institution, year)
    )


class SettleYear(unittest.TestCase):
    def test_rate_without_and_with_church_tax(self):
        self.assertEqual(RATE, D("0.26375"))
        self.assertEqual(round(withholding_rate(D(9)), 6), D("0.279951"))

    def test_fifo_sells_the_oldest_lot_first(self):
        lots = [("2024-05-02", D(6), D(120)), ("2022-03-01", D(4), D(90))]
        self.assertEqual(fifo_gain(lots, D(5), D(150)), D(270))
        with self.assertRaisesRegex(ValueError, "exceeds"):
            fifo_gain(lots, D(11), D(150))

    def test_stock_loss_does_not_reduce_other_gains(self):
        result = settle_year(D(-500), D(300), D(0), RATE)
        self.assertEqual((result["base"], result["stock_loss"]), (300, 500))

    def test_other_loss_reduces_stock_gains_before_the_order(self):
        result = settle_year(D(700), D(-100), D(600), RATE)
        self.assertEqual((result["used"], result["tax"]), (600, 0))
        self.assertEqual(result["other_loss"], 0)

    def test_tax_starts_above_the_order(self):
        self.assertEqual(settle_year(D(700), D(0), D(600), RATE)["tax"], D("26.375"))


class Scenarios(unittest.TestCase):
    def test_partial_exemption_and_loss_pot(self):
        result = row(run(["FUND", "all", 2026, "A"]), "A", 2026)
        self.assertEqual(result["base"], 1350)

    def test_loss_carries_into_the_next_year(self):
        result = run(["LOSS", "all", 2026, "A"], ["ACME", "all", 2027, "A"])
        self.assertEqual(row(result, "A", 2027)["base"], 0)
        # 900 loss less 420 gain. The open other loss stays available.
        self.assertEqual(row(result, "A", 2027)["stock_loss"], 480)
        self.assertEqual(row(result, "A", 2027)["other_loss"], 50)

    def test_loss_never_moves_back_a_year(self):
        result = run(["ACME", "all", 2026, "A"], ["LOSS", "all", 2027, "A"])
        self.assertEqual(row(result, "A", 2026)["used"], 370)
        self.assertEqual(row(result, "A", 2027)["stock_loss"], 900)

    def test_income_already_covered_uses_the_order(self):
        result = run(["ACME", "all", 2026, "B"])
        self.assertEqual(row(result, "B", 2026)["base"], 520)
        self.assertEqual(result["transfer_first"], ["ACME"])

    def test_tax_return_applies_the_unused_allowance(self):
        result = run(["ACME", "all", 2026, "B"])
        self.assertEqual(result["withheld"], 120 * RATE)
        self.assertEqual(result["after_return"], 0)

    def test_refusals(self):
        years = PLAN["tax_years"]
        cases = [
            ("needs lots", (["FUND", 1, 2026, "A"],), {}),
            ("exceeds the units", (["ACME", 11, 2026, "A"],), {}),
            ("missing tax year", (["ACME", 1, 2028, "A"],), {}),
            ("unknown position", (["NONE", "all", 2026, "A"],), {}),
            ("once", (["ACME", 1, 2026, "A"], ["ACME", 1, 2027, "A"]), {}),
            ("orders exceed", (), {"allowance_eur": 900}),
            ("usage exceeds", (), {"tax_years": [years[2] | {"used_eur": 401}]}),
            (
                "first year only",
                (),
                {"tax_years": [years[0], years[1] | {"stock_loss_eur": 1}]},
            ),
            ("0, 8 or 9", (), {"church_tax_pct": 5}),
            ("unknown fields", (), {"allowance": 1}),
        ]
        for message, sales, changes in cases:
            with self.subTest(message), self.assertRaisesRegex(ValueError, message):
                run(*sales, **changes)

    def test_command_prints_both_formats(self):
        text = """
allowance_eur = 1000
[[tax_years]]
institution = "A"
year = 2026
order_eur = 100
[[positions]]
id = "ACME"
institution = "A"
pot = "stock"
value_eur = 500.50
gain_eur = 200.50
[scenarios]
now = [["ACME", "all", 2026, "A"]]
"""
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "plan.toml"
            path.write_text(text, encoding="utf-8")
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(main(["sale-plan", str(path)]), 0)
                self.assertEqual(main(["sale-plan", str(path), "--json"]), 0)
        human, _, data = out.getvalue().partition("{")
        self.assertIn("tax withheld 26.51 | after tax return 0.00", human)
        self.assertEqual(json.loads("{" + data)["now"]["withheld"], "26.51")


if __name__ == "__main__":
    unittest.main()
