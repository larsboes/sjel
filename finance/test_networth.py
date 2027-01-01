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

TODAY = date(2026, 4, 30)
A, B, C = "XX0000000001", "XX0000000002", "XX0000000003"
NAMES = ("Acme", "Knockout", "Fund")


def account(name, source, kind="securities", as_of="2026-04-20"):
    dated = f"as_of = {as_of}\n" if as_of else ""
    return (
        f'[[accounts]]\nid = "{name}"\nname = "The {name}"\nkind = "{kind}"\n'
        f"{dated}{source}\n"
    )


def position(name, isin, value, gain=None):
    extra = "" if gain is None else f", gain_eur = {gain}"
    return f'{{ name = "{name}", isin = "{isin}", value_eur = {value}{extra} }}'


def positions(*items):
    return f"positions = [{', '.join(items)}]"


GIRO = account("giro", 'ledger = "assets:bank:example"', "cash", None)
SAVINGS = account("savings", "value_eur = 5000", "savings")
LOAN = account("loan", "value_eur = -1500.50", "debt")
DEPOT = account("depot-a", positions(position("Acme", A, 500, 100)))
HELD = account("depot-b", 'holdings = "b.csv"')
SCALABLE = account("scalable", 'scalable = "latest"', as_of=None)
OTHER = account("other", 'missing = "No statement yet"', as_of=None)
COMPANIES = f'[companies]\n"Acme Group" = ["{A}", "{B}"]\n'


class NetWorth(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.ledger = self.root / "Ledger"
        self.ledger.mkdir()
        self.accounts = self.root / "config" / "accounts.toml"
        self.accounts.parent.mkdir()
        self.write_ledger(
            ("2026-04-01", "assets:bank:example", "1000.10", "EUR"),
            ("2026-04-10", "assets:bank:example", "-200.05", "EUR"),
            ("2026-04-29", "assets:bank:elsewhere", "7.00", "EUR"),
        )
        self.write_held(f"Fund,{C},300,250,EUR", f"Knockout,{B},200,,EUR")

    def write_ledger(self, *rows, year="2026"):
        lines = [",".join(LEDGER_CSV_COLUMNS)]
        for number, (day, name, amount, currency) in enumerate(rows):
            lines.append(f"{day},Row,{name},{amount},{currency},income:x,id-{number}")
        text = "\n".join(lines) + "\n"
        (self.ledger / f"{year}.csv").write_text(text, encoding="utf-8")

    def write_held(self, *rows):
        text = "\n".join(["name,isin,market_value,cost_basis,currency", *rows])
        (self.accounts.parent / "b.csv").write_text(text, encoding="utf-8")

    def write_snapshot(self, name, value, **extra):
        folder = self.root / name[:4] / "Statements" / "Scalable" / name
        folder.mkdir(parents=True)
        item = {"isin": A, "name": "Acme", "quantity": 1, "valuation": value}
        item |= extra
        text = json.dumps({"items": [item]})
        (folder / "holdings.json").write_text(text, encoding="utf-8")

    def run_report(self, *parts, detail=True, today=TODAY):
        self.accounts.write_text("\n".join(parts), encoding="utf-8")
        return net_worth(self.accounts, self.ledger, today, detail)

    def cli(self, *args):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = main(
                ["networth", "--accounts", str(self.accounts)]
                + ["--ledger-dir", str(self.ledger), *args]
            )
        return code, out.getvalue(), err.getvalue()

    def test_every_source(self):
        self.write_snapshot("2025-12-31T235959", 1)
        self.write_snapshot("2026-04-25T080000", 400)
        # An interrupted fetch and unrelated folders do not count.
        (self.root / "2026/Statements/Scalable/.scalable-x").mkdir()
        (self.root / "2026/Statements/Scalable/zzz").mkdir()
        report = self.run_report(GIRO, SAVINGS, LOAN, DEPOT, HELD, SCALABLE, OTHER)
        found = {
            row["id"]: (row["source"], row["value_eur"], row["as_of"], row["days_old"])
            for row in report["accounts"]
        }
        self.assertEqual(
            found,
            {
                "giro": ("ledger", "800.05", "2026-04-10", 20),
                "savings": ("value_eur", "5000.00", "2026-04-20", 10),
                "loan": ("value_eur", "-1500.50", "2026-04-20", 10),
                "depot-a": ("positions", "500.00", "2026-04-20", 10),
                "depot-b": ("holdings", "500.00", "2026-04-20", 10),
                "scalable": ("scalable", "400.00", "2026-04-25", 5),
                "other": ("missing", None, None, None),
            },
        )
        self.assertEqual(report["assets_eur"], "7200.05")
        self.assertEqual(report["debts_eur"], "-1500.50")
        self.assertEqual(report["total_eur"], "5699.55")
        self.assertEqual(
            report["by_kind"],
            [
                {"kind": "cash", "total_eur": "800.05", "share_pct": "11.1"},
                {"kind": "savings", "total_eur": "5000.00", "share_pct": "69.4"},
                {"kind": "securities", "total_eur": "1400.00", "share_pct": "19.4"},
                {"kind": "debt", "total_eur": "-1500.50", "share_pct": None},
            ],
        )

    def test_the_securities_line_for_the_history(self):
        self.write_held(f"Fund,{C},300,250,EUR")
        self.assertEqual(
            self.run_report(DEPOT, HELD, SAVINGS, OTHER)["securities"],
            {
                "as_of": "2026-04-20",
                "value_eur": "800.00",
                "cost_eur": "650.00",
                "accounts": ["depot-a", "depot-b"],
                "missing": ["The other"],
            },
        )
        # A depot with only a total has no cost, and one without figures is named.
        total = account("depot-c", "value_eur = 70")
        lost = account("depot-d", 'missing = "No statement yet"', as_of=None)
        line = self.run_report(DEPOT, total, lost)["securities"]
        self.assertEqual((line["value_eur"], line["cost_eur"]), ("570.00", None))
        self.assertEqual(len(line["missing"]), 1)
        self.assertIsNone(self.run_report(SAVINGS)["securities"]["as_of"])

    def test_share_and_derivative_form_one_company(self):
        report = self.run_report(DEPOT, HELD, COMPANIES)
        group, fund = report["companies"]
        self.assertEqual(
            group,
            {
                "name": "Acme Group",
                "value_eur": "700.00",
                "share_pct": "70.0",
                "gain_eur": None,
                "positions": 2,
            },
        )
        self.assertEqual((fund["name"], fund["gain_eur"]), ("Fund", "50.00"))
        self.assertEqual(
            [(p["name"], p["company"], p["account"]) for p in report["positions"]],
            [
                ("Acme", "Acme Group", "depot-a"),
                ("Fund", "Fund", "depot-b"),
                ("Knockout", "Acme Group", "depot-b"),
            ],
        )

    def test_same_isin_in_two_accounts_is_one_company(self):
        second = account("second", positions(position("ACME SE", A.lower(), 700, -20)))
        report = self.run_report(DEPOT, second)
        (company,) = report["companies"]
        self.assertEqual((company["name"], company["positions"]), ("ACME SE", 2))
        self.assertEqual((company["value_eur"], company["gain_eur"]), ("1200.00", "80.00"))  # fmt: skip
        self.assertEqual({p["company"] for p in report["positions"]}, {"ACME SE"})

    def test_equal_names_with_different_isins_stay_apart(self):
        both = positions(position("Acme", A, 1), position("Acme", B, 2))
        self.assertEqual(
            len(self.run_report(account("d", both))["companies"]),
            2,
        )

    def test_stale_starts_after_35_days(self):
        fresh = self.run_report(SAVINGS, today=date(2026, 5, 25))
        self.assertTrue(fresh["complete"])
        self.assertEqual(fresh["gaps"], [])
        old = self.run_report(SAVINGS, today=date(2026, 5, 26))
        self.assertFalse(old["complete"])
        self.assertTrue(old["accounts"][0]["stale"])
        self.assertEqual(
            old["gaps"],
            [
                {
                    "account": "savings",
                    "reason": "stale",
                    "text": "The savings: last data 36 days old.",
                }
            ],
        )

    def test_outdated_quote_is_a_gap_and_pending_units_stop(self):
        quote = {"valuation_currency": "EUR", "quote_is_outdated": True}
        self.write_snapshot("2026-04-25T080000", 400, **quote)
        report = self.run_report(SCALABLE)
        self.assertEqual(report["total_eur"], "400.00")
        self.assertTrue(report["accounts"][0]["stale"])
        text = "The scalable: 1 of 1 positions with an outdated quote."
        gap = {"account": "scalable", "reason": "stale", "text": text}
        self.assertEqual(report["gaps"], [gap])
        # An old snapshot adds its age to the same gap.
        (gap,) = self.run_report(SCALABLE, today=date(2026, 6, 1))["gaps"]
        self.assertIn("37 days old, 1 of 1 positions", gap["text"])
        self.write_snapshot("2026-04-26T080000", 400, pending_quantity=1, **quote)
        with self.assertRaisesRegex(ValueError, "scalable: .*pending units"):
            self.run_report(SCALABLE)

    def test_missing_accounts(self):
        empty = account("empty", 'ledger = "assets:bank:none"', "cash", None)
        report = self.run_report(SAVINGS, OTHER, empty, SCALABLE)
        self.assertFalse(report["complete"])
        self.assertEqual(
            [(gap["account"], gap["reason"]) for gap in report["gaps"]],
            [("other", "missing"), ("empty", "missing"), ("scalable", "missing")],
        )
        self.assertEqual(report["gaps"][0]["text"], "The other: No statement yet")
        for row in report["accounts"][1:]:
            self.assertEqual(
                (row["value_eur"], row["as_of"], row["days_old"], row["stale"]),
                (None, None, None, False),
            )
        self.assertEqual(report["total_eur"], "5000.00")
        self.assertEqual([row["kind"] for row in report["by_kind"]], ["savings"])

    def test_debts_follow_the_sign_of_the_balance(self):
        self.write_ledger(
            ("2026-04-10", "assets:bank:example", "-50.00", "EUR"),
            ("2026-04-10", "liabilities:card", "20.00", "EUR"),
        )
        card = account("card", 'ledger = "liabilities:card"', "debt", None)
        report = self.run_report(GIRO, card, SAVINGS)
        self.assertEqual(report["debts_eur"], "-50.00")
        self.assertEqual(report["assets_eur"], "5020.00")
        self.assertEqual(report["total_eur"], "4970.00")

    def test_rounding_and_zero_denominators(self):
        # 14.949 percent rounds once to 14.9, not through 14.95 to 15.0.
        parts = positions(position("Acme", A, 149.49), position("Fund", C, 850.51))
        report = self.run_report(account("d", parts))
        self.assertEqual(report["positions"][1]["share_pct"], "14.9")
        half = positions(position("Acme", A, 0.25), position("Fund", C, 99.75))
        report = self.run_report(account("d", half))
        self.assertEqual(report["positions"][1]["share_pct"], "0.3")
        report = self.run_report(account("d", positions(position("Acme", A, 0))))
        self.assertIsNone(report["by_kind"][0]["share_pct"])
        self.assertIsNone(report["companies"][0]["share_pct"])
        self.assertIsNone(report["positions"][0]["share_pct"])
        self.assertEqual(report["debts_eur"], "0.00")

    def test_refusals(self):
        self.write_held(f"Fund,{C},300,250,USD")
        two = positions(position("Acme", A, 1), position("Acme", A, 2))
        cases = [
            ("unknown fields: colour", (SAVINGS + "colour = 1\n",)),
            ("unknown fields: extra", ("extra = 1", SAVINGS)),
            ("duplicate account id", (SAVINGS, SAVINGS)),
            ("kind must be", (account("x", "value_eur = 1", "crypto"),)),
            ("exactly one", (SAVINGS + 'missing = "x"\n',)),
            ("exactly one", (account("x", ""),)),
            ("more than once", (SAVINGS, f'[companies]\nY = ["{A}"]\nZ = ["{A}"]')),
            ("needs as_of", (account("x", "value_eur = 1", "cash", None),)),
            ("Remove as_of", (account("x", 'missing = "x"'),)),
            ("needs kind securities", (account("x", two, "cash"),)),
            ("duplicate ISIN", (account("x", two),)),
            ('must be "latest"', (account("x", 'scalable = "old"', as_of=None),)),
            ("as a negative", (account("x", "value_eur = 1", "debt"),)),
            ("only a debt", (account("x", "value_eur = -1", "cash"),)),
            ("in cents", (account("x", "value_eur = 1.001", "cash"),)),
            ("must be a number", (account("x", 'value_eur = "1"', "cash"),)),
            ("future date", (account("x", "value_eur = 1", "cash", "2026-05-01"),)),
            ("another account", (GIRO, GIRO.replace('"giro"', '"giro2"'))),
            ("EUR only", (HELD,)),
            ("at least one", ("accounts = []",)),
        ]
        for message, parts in cases:
            with self.subTest(message), self.assertRaisesRegex(ValueError, message):
                self.run_report(*parts)
        self.write_ledger(("2026-04-10", "assets:bank:example", "1.00", "USD"))
        with self.assertRaisesRegex(ValueError, "non-EUR"):
            self.run_report(GIRO)

    def write_dated_today(self):
        """Accounts for the CLI, which reads the real clock."""
        today = date.today().isoformat()
        parts = [
            'sale_plan = "../plan.toml"',
            GIRO,
            account("depot-a", positions(position("Acme", A, 500, 100)), as_of=today),
            account("depot-b", 'holdings = "b.csv"', as_of=today),
            OTHER,
            COMPANIES,
        ]
        self.accounts.write_text("\n".join(parts), encoding="utf-8")
        # Each year has its own file.
        (self.ledger / "2026.csv").unlink()
        self.write_ledger(
            (today, "assets:bank:example", "10.00", "EUR"), year=today[:4]
        )

    def test_default_output_has_no_position_or_company_names(self):
        self.write_dated_today()
        for args in ((), ("--json",)):
            code, out, err = self.cli(*args)
            self.assertEqual((code, err), (0, ""))
            for private in (*NAMES, A, B, C):
                self.assertNotIn(private, out)
        self.assertNotIn("companies", json.loads(out))
        self.assertNotIn("positions", json.loads(out))

    def test_command_prints_both_formats(self):
        self.write_dated_today()
        _, plain, _ = self.cli()
        self.assertIn("Total 1010.00 EUR | assets 1010.00 | debts 0.00", plain)
        self.assertIn("from imported rows", plain)
        self.assertIn("The other: No statement yet", plain)
        _, human, _ = self.cli("--detail")
        for name in (*NAMES, "Acme Group", "not its leveraged exposure"):
            self.assertIn(name, human)
        _, data, _ = self.cli("--detail", "--json")
        self.assertEqual(json.loads(data)["total_eur"], "1010.00")

    def test_default_accounts_file_is_in_the_ledger_directory(self):
        (self.ledger / "accounts.toml").write_text(OTHER, encoding="utf-8")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = main(["networth", "--ledger-dir", str(self.ledger), "--json"])
        self.assertEqual(code, 0)
        self.assertIsNone(json.loads(out.getvalue())["sale_plan"])

    def test_json_contract(self):
        self.write_dated_today()
        _, data, _ = self.cli("--detail", "--json")
        report = json.loads(data)
        self.assertEqual(
            list(report),
            "as_of complete total_eur assets_eur debts_eur sale_plan by_kind"
            " accounts gaps securities companies positions".split(),
        )
        rows = {
            "by_kind": "kind total_eur share_pct",
            "accounts": "id name kind institution value_eur as_of days_old source stale",
            "gaps": "account reason text",
            "companies": "name value_eur share_pct gain_eur positions",
            "positions": "name isin account company value_eur gain_eur share_pct",
        }
        for key, fields in rows.items():
            self.assertTrue(report[key])
            for row in report[key]:
                self.assertEqual(list(row), fields.split())
        self.assertEqual(report["sale_plan"], str(self.root / "plan.toml"))


if __name__ == "__main__":
    unittest.main()
