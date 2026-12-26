"""Synthetic checks for `finance tax-year`."""

import contextlib
import io
import json
import tempfile
import unittest
from datetime import date
from pathlib import Path

from finance import main
from ledger_store import LEDGER_CSV_COLUMNS
from networth import net_worth
from tax_year import tax_year

TODAY = date(2026, 4, 30)
CASH, SAVINGS = "assets:bank:a", "assets:savings:a"
INTEREST, DIVIDENDS, TAX = "income:interest", "income:investments:dividends", "expenses:tax"  # fmt: skip


def account(name, source, institution=None, kind="cash"):
    owner = f'institution = "{institution}"\n' if institution else ""
    return (
        f'[[accounts]]\nid = "{name}"\nname = "The {name}"\nkind = "{kind}"\n'
        f"{owner}{source}\n"
    )


def tax(institution="Bank A", year=2026, **fields):
    values = {"as_of": "2026-04-20", "order_eur": 500, "used_eur": 410.83}
    values |= {"other_loss_eur": 88.10} | fields
    lines = [f"{key} = {value}" for key, value in values.items() if value is not None]
    head = f'[[tax]]\ninstitution = "{institution}"\nyear = {year}\n'
    return head + "\n".join(lines) + "\n"


def missing(institution, reason, year=2026):
    head = f'[[tax]]\ninstitution = "{institution}"\nyear = {year}\n'
    return head + f'missing = "{reason}"\n'


ALLOWANCE = "allowance_eur = 1000\n"
GIRO = account("giro", f'ledger = "{CASH}"', "Bank A")
SAVE = account("save", f'ledger = "{SAVINGS}"', "Bank A", "savings")
DEPOT = account(
    "depot",
    "as_of = 2026-04-20\n"
    'positions = [{ name = "Acme", isin = "XX0000000001", value_eur = 5 }]',
    "Bank A",
    "securities",
)


class TaxYear(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.ledger = self.root / "Ledger"
        self.ledger.mkdir()
        self.accounts = self.root / "accounts.toml"
        self.write_ledger(
            ("2026-01-05", CASH, "-20.00", "expenses:food"),
            ("2026-02-01", CASH, "10.50", INTEREST),
            ("2026-02-02", SAVINGS, "1.25", INTEREST),
            ("2026-03-01", CASH, "7.00", DIVIDENDS),
            ("2026-03-01", CASH, "-3.00", TAX),
            ("2026-04-02", CASH, "1.00", TAX),
            ("2026-04-10", CASH, "-9.00", "expenses:food"),
            ("2026-04-11", "assets:bank:other", "99.00", INTEREST),
        )

    def write_ledger(self, *rows, year=2026, currency="EUR"):
        lines = [",".join(LEDGER_CSV_COLUMNS)]
        for number, (day, name, amount, category) in enumerate(rows):
            lines.append(
                f"{day},Row,{name},{amount},{currency},{category},id-{year}-{number}"
            )
        text = "\n".join(lines) + "\n"
        (self.ledger / f"{year}.csv").write_text(text, encoding="utf-8")

    def write_accounts(self, *parts):
        self.accounts.write_text("\n".join(parts), encoding="utf-8")

    def run_report(self, *parts, year=2026, today=TODAY):
        self.write_accounts(*parts)
        return tax_year(self.accounts, self.ledger, year, today)

    def cli(self, *args):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = main(
                ["tax-year", "--accounts", str(self.accounts)]
                + ["--ledger-dir", str(self.ledger), *args]
            )
        return code, out.getvalue(), err.getvalue()

    def test_complete_report(self):
        report = self.run_report(ALLOWANCE, GIRO, SAVE, DEPOT, tax())
        self.assertEqual(
            report,
            {
                "year": 2026,
                "as_of": "2026-04-30",
                "complete": True,
                "allowance_eur": "1000.00",
                "ordered_eur": "500.00",
                "used_eur": "410.83",
                "unassigned_eur": "500.00",
                "institutions": [
                    {
                        "name": "Bank A",
                        "interest_eur": "11.75",
                        "dividends_eur": "7.00",
                        "tax_booked_eur": "-2.00",
                        "income_to": "2026-04-10",
                        "order_eur": "500.00",
                        "used_eur": "410.83",
                        "left_eur": "89.17",
                        "stock_loss_eur": None,
                        "other_loss_eur": "88.10",
                        "status_as_of": "2026-04-20",
                        "months": [
                            {
                                "month": f"2026-0{month}",
                                "interest_eur": interest,
                                "dividends_eur": dividends,
                            }
                            for month, interest, dividends in (
                                (1, "0.00", "0.00"),
                                (2, "11.75", "0.00"),
                                (3, "0.00", "7.00"),
                            )
                        ],
                    }
                ],
                "gaps": [],
            },
        )

    def test_institutions_without_ledger_rows_or_orders(self):
        report = self.run_report(
            ALLOWANCE,
            tax("Bank D", 2025),
            missing("Bank B", "Exemption order not checked"),
            account("empty", 'ledger = "assets:bank:none"', "Bank C"),
            GIRO,
        )
        self.assertEqual(
            [row["name"] for row in report["institutions"]],
            ["Bank C", "Bank A", "Bank B"],
        )
        for row in (report["institutions"][0], report["institutions"][2]):
            for key in "interest_eur dividends_eur tax_booked_eur income_to".split():
                self.assertIsNone(row[key])
            self.assertEqual(row["months"], [])
        for row in report["institutions"]:
            for key in (
                "order_eur used_eur left_eur stock_loss_eur other_loss_eur status_as_of"
            ).split():
                self.assertIsNone(row[key])
        self.assertFalse(report["complete"])
        self.assertEqual(
            [(gap["institution"], gap["text"]) for gap in report["gaps"]],
            [
                (
                    "Bank C",
                    "Bank C: No ledger rows in 2026, so the income is unknown.",
                ),
                ("Bank C", "Bank C: No tax entry for 2026."),
                ("Bank A", "Bank A: No tax entry for 2026."),
                (
                    "Bank B",
                    "Bank B: No ledger account, so the income is unknown.",
                ),
                ("Bank B", "Bank B: Exemption order not checked."),
            ],
        )
        self.assertEqual(report["ordered_eur"], "0.00")
        self.assertEqual(report["unassigned_eur"], "1000.00")

    def test_orders_above_the_allowance(self):
        other = tax("Bank B", order_eur=600, used_eur=0)
        report = self.run_report(ALLOWANCE, GIRO, tax(), other)
        self.assertEqual(report["unassigned_eur"], "-100.00")
        self.assertEqual(
            report["gaps"][-1],
            {
                "institution": None,
                "text": "The orders exceed the allowance by 100.00 EUR.",
            },
        )

    def test_missing_allowance(self):
        report = self.run_report(GIRO, tax())
        self.assertIsNone(report["allowance_eur"])
        self.assertIsNone(report["unassigned_eur"])
        self.assertEqual(
            report["gaps"],
            [
                {
                    "institution": None,
                    "text": "No allowance_eur in the accounts file.",
                }
            ],
        )

    def test_another_year_and_rows_without_income(self):
        self.write_ledger(("2025-06-01", CASH, "-1.00", "expenses:food"), year=2025)
        report = self.run_report(ALLOWANCE, GIRO, tax(), tax(year=2025), year=2025)
        (bank,) = report["institutions"]
        self.assertEqual((bank["interest_eur"], bank["months"]), ("0.00", []))
        self.assertEqual(bank["income_to"], "2025-06-01")
        self.assertEqual(report["ordered_eur"], "500.00")

    def test_debt_account_is_left_out(self):
        card = account("card", "missing = 'x'", "Card Bank", kind="debt")
        report = self.run_report(ALLOWANCE, GIRO, card, tax())
        self.assertEqual([row["name"] for row in report["institutions"]], ["Bank A"])

    def test_loss_balance_left_out_is_unknown_and_zero_is_zero(self):
        (bank,) = self.run_report(GIRO, tax(stock_loss_eur=0, other_loss_eur=None))[
            "institutions"
        ]
        self.assertEqual(bank["stock_loss_eur"], "0.00")
        self.assertIsNone(bank["other_loss_eur"])
        self.assertEqual(bank["left_eur"], "89.17")

    def test_refusals(self):
        cases = [
            ("usage exceeds", (GIRO, tax(used_eur=500.01))),
            ("duplicate tax entry", (GIRO, tax(), tax())),
            ("duplicate tax entry", (GIRO, tax(), missing("Bank A", "x"))),
            ("missing fields: as_of", (GIRO, tax(as_of=None))),
            ("unknown fields: used_eur", (GIRO, missing("B", "x") + "used_eur = 1")),
            ("unknown fields: colour", (GIRO, tax(colour=1))),
            ("future date", (GIRO, tax(as_of="2026-05-01"))),
            ("must be a date", (GIRO, tax(as_of='"2026-04-01"'))),
            ("in cents", (GIRO, tax(order_eur=500.001))),
            ("nonnegative", (GIRO, tax(other_loss_eur=-1))),
            ("must be a number", (GIRO, tax(order_eur='"500"'))),
            ("whole number", (GIRO, tax(year='"2026"'))),
            ("list of tables", ("tax = 1", GIRO)),
            ("allowance_eur", ("allowance_eur = -1", GIRO)),
            ("institution must be", (account("x", "missing = 'x'", " "),)),
        ]
        for message, parts in cases:
            with self.subTest(message), self.assertRaisesRegex(ValueError, message):
                self.run_report(*parts)
        self.write_ledger(("2026-01-01", CASH, "1.00", INTEREST), currency="USD")
        with self.assertRaisesRegex(ValueError, "non-EUR"):
            self.run_report(GIRO)

    def test_networth_accepts_the_new_entries(self):
        self.write_accounts(
            ALLOWANCE,
            'funds = ["XX0000000009"]\nclosed_ledger_accounts = ["liabilities:old"]',
            GIRO,
            tax(),
            missing("Bank B", "x"),
            '[[derivatives]]\nisin = "XX0000000002"\nunderlying_price_eur = 794.05\n'
            "strike_eur = 463.21\nknock_out_eur = 463.21\nas_of = 2026-04-20",
        )
        report = net_worth(self.accounts, self.ledger, TODAY)
        self.assertEqual(report["total_eur"], "-13.50")

    def test_command_prints_institutions_only(self):
        self.write_accounts(
            ALLOWANCE, GIRO, DEPOT, tax(), missing("Bank B", "Not checked")
        )
        for args in ((), ("--json",)):
            code, out, err = self.cli("--year", "2026", *args)
            self.assertEqual((code, err), (0, ""))
            for private in ("Acme", "XX0000000001"):
                self.assertNotIn(private, out)
            for shown in ("Bank A", "410.83", "Bank B: Not checked."):
                self.assertIn(shown, out)
        _, human, _ = self.cli("--year", "2026")
        self.assertIn("unassigned at most 500.00", human)
        self.assertIn("Income is as booked.", human)

    def test_default_year_and_error_exit(self):
        self.write_accounts(ALLOWANCE, GIRO)
        _, out, _ = self.cli("--json")
        self.assertEqual(json.loads(out)["year"], date.today().year)
        self.write_accounts(GIRO, tax(used_eur=600))
        self.assertEqual(self.cli()[0], 2)

    def test_json_contract(self):
        self.write_accounts(ALLOWANCE, GIRO, tax(), missing("Bank B", "x"))
        report = json.loads(self.cli("--year", "2026", "--json")[1])
        self.assertEqual(
            list(report),
            "year as_of complete allowance_eur ordered_eur used_eur unassigned_eur"
            " institutions gaps".split(),
        )
        for row in report["institutions"]:
            self.assertEqual(
                list(row),
                "name interest_eur dividends_eur tax_booked_eur income_to order_eur"
                " used_eur left_eur stock_loss_eur other_loss_eur status_as_of"
                " months".split(),
            )
        month = report["institutions"][0]["months"][0]
        self.assertEqual(list(month), ["month", "interest_eur", "dividends_eur"])
        self.assertEqual(list(report["gaps"][0]), ["institution", "text"])


if __name__ == "__main__":
    unittest.main()
