"""Synthetic checks for `finance risk`."""

import contextlib
import io
import json
import tempfile
import unittest
from datetime import date
from pathlib import Path

from finance import main
from risk import risk

TODAY = date(2026, 4, 30)
A, B, C, D = (f"XX000000000{n}" for n in range(1, 5))


def securities(*items, name="depot", as_of="2026-04-20"):
    rows = ", ".join(
        f'{{ name = "{label}", isin = "{isin}", value_eur = {value} }}'
        for label, isin, value in items
    )
    return (
        f'[[accounts]]\nid = "{name}"\nname = "The {name}"\nkind = "securities"\n'
        f"as_of = {as_of}\npositions = [{rows}]\n"
    )


def typed(name, kind, value, as_of="2026-04-20"):
    return (
        f'[[accounts]]\nid = "{name}"\nname = "The {name}"\nkind = "{kind}"\n'
        f"as_of = {as_of}\nvalue_eur = {value}\n"
    )


def turbo(isin=B, price=100, strike=60, knock_out=60, as_of="2026-04-20"):
    return (
        f'[[derivatives]]\nisin = "{isin}"\nunderlying_price_eur = {price}\n'
        f"strike_eur = {strike}\nknock_out_eur = {knock_out}\nas_of = {as_of}\n"
    )


SHARE = ("Acme", A, 600)
TURBO = ("Acme Turbo", B, 400)
FUND = ("World", C, 1000)
FUNDS = f'funds = ["{C}"]\n'
GROUP = f'[companies]\nAcme = ["{A}", "{B}"]\n'
CASH = typed("cash", "cash", 2000)


class Risk(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.ledger = self.root / "Ledger"
        self.ledger.mkdir()
        self.accounts = self.root / "accounts.toml"

    def run_report(self, *parts):
        self.accounts.write_text("\n".join(parts), encoding="utf-8")
        return risk(self.accounts, self.ledger, TODAY)

    def texts(self, *parts):
        return [gap["text"] for gap in self.run_report(*parts)["gaps"]]

    def test_share_turbo_and_fund(self):
        report = self.run_report(
            FUNDS, CASH, securities(SHARE, TURBO, FUND), turbo(), GROUP
        )
        self.assertTrue(report["complete"])
        self.assertEqual(report["securities_eur"], "2000.00")
        self.assertEqual(report["net_worth_eur"], "4000.00")
        # The turbo moves like 400 * 100 / 40 = 1000 EUR of shares.
        self.assertEqual(
            report["companies"],
            [
                {
                    "name": "Acme",
                    "value_eur": "1000.00",
                    "share_pct": "50.0",
                    "exposure_eur": "1600.00",
                    "exposure_pct": "80.0",
                    "fund": False,
                },
                {
                    "name": "World",
                    "value_eur": "1000.00",
                    "share_pct": "50.0",
                    "exposure_eur": "1000.00",
                    "exposure_pct": "50.0",
                    "fund": True,
                },
            ],
        )
        self.assertEqual(
            report["derivatives"],
            [
                {
                    "name": "Acme Turbo",
                    "isin": B,
                    "company": "Acme",
                    "value_eur": "400.00",
                    "exposure_eur": "1000.00",
                    "leverage": "2.5",
                    "knock_out_fall_pct": "40.0",
                    "stale": False,
                }
            ],
        )
        # 1 / (1600 / 2600)^2 = 2.64. The fund is in the total, not in the sum.
        self.assertEqual(report["effective_holdings"], "2.6")
        self.assertEqual(
            report["crashes"],
            [
                {
                    "fall_pct": fall,
                    "securities_after_eur": after,
                    "loss_eur": loss,
                    "loss_pct": pct,
                    "net_worth_after_eur": worth,
                    "knocked_out": out,
                }
                for fall, after, loss, pct, worth, out in (
                    ("20.0", "1480.00", "520.00", "26.0", "3480.00", []),
                    ("40.0", "960.00", "1040.00", "52.0", "2960.00", ["Acme Turbo"]),
                    ("60.0", "640.00", "1360.00", "68.0", "2640.00", ["Acme Turbo"]),
                )
            ],
        )
        self.assertEqual(
            report["single_falls"],
            [
                {
                    "name": "Acme",
                    "fall_pct": "50.0",
                    "loss_eur": "700.00",
                    "loss_pct": "17.5",
                    "knocked_out": ["Acme Turbo"],
                }
            ],
        )

    def test_turbo_value_at_each_fall(self):
        cases = {
            # strike, knock-out: value left of 400 EUR after 20, 40 and 60 percent
            (50, 50): ["240.00", "80.00", "0.00"],
            (30, 30): ["285.71", "171.43", "57.14"],
            # Knocked out above the strike, although some value would be left.
            (50, 70): ["240.00", "0.00", "0.00"],
            # Exactly at the knock-out counts as knocked out.
            (50, 80): ["0.00", "0.00", "0.00"],
            (50, 79.99): ["240.00", "0.00", "0.00"],
        }
        for (strike, barrier), expected in cases.items():
            with self.subTest(strike=strike, barrier=barrier):
                terms = turbo(strike=strike, knock_out=barrier)
                report = self.run_report(securities(TURBO), terms)
                self.assertEqual(
                    [row["securities_after_eur"] for row in report["crashes"]],
                    expected,
                )
                self.assertEqual(
                    [bool(row["knocked_out"]) for row in report["crashes"]],
                    [value == "0.00" for value in expected],
                )

    def test_leverage_and_distance_from_the_example(self):
        terms = turbo(price=794.05, strike=463.21, knock_out=463.21)
        (row,) = self.run_report(securities(TURBO), terms)["derivatives"]
        self.assertEqual((row["leverage"], row["knock_out_fall_pct"]), ("2.4", "41.7"))
        self.assertEqual(row["exposure_eur"], "960.04")

    def test_exposure_can_exceed_the_securities(self):
        report = self.run_report(securities(TURBO), turbo())
        self.assertEqual(report["companies"][0]["exposure_pct"], "250.0")

    def test_effective_holdings(self):
        four = [(name, isin, 100) for name, isin in zip("PQRS", (A, B, C, D))]
        self.assertEqual(
            self.run_report(securities(*four))["effective_holdings"], "4.0"
        )
        only_fund = self.run_report(FUNDS, securities(FUND))
        self.assertIsNone(only_fund["effective_holdings"])
        self.assertEqual(only_fund["single_falls"], [])
        worthless = self.run_report(securities(("Acme", A, 0)))
        self.assertIsNone(worthless["effective_holdings"])
        self.assertIsNone(worthless["crashes"][0]["loss_pct"])

    def test_certificate_on_a_fund_keeps_the_fund(self):
        group = f'[companies]\nWorld = ["{B}", "{C}"]\n'
        report = self.run_report(FUNDS, securities(TURBO, FUND), turbo(), group)
        self.assertTrue(report["companies"][0]["fund"])

    def test_three_largest_companies_fall_alone(self):
        items = [("P", A, 100), ("Q", B, 300), ("R", C, 200), ("S", D, 400)]
        report = self.run_report(securities(*items))
        self.assertEqual(
            [
                (row["name"], row["loss_eur"], row["loss_pct"])
                for row in report["single_falls"]
            ],
            [("S", "200.00", "20.0"), ("Q", "150.00", "15.0"), ("R", "100.00", "10.0")],
        )
        self.assertEqual(
            [row["name"] for row in report["companies"]], ["S", "Q", "R", "P"]
        )

    def test_equal_names_stay_apart_and_accounts_add_up(self):
        report = self.run_report(
            securities(("Acme", A, 100), ("Acme", B, 50)),
            securities(("Acme SE", A, 10), name="second"),
        )
        self.assertEqual(
            [row["value_eur"] for row in report["companies"]], ["110.00", "50.00"]
        )

    def test_turbo_in_two_accounts_is_one_product(self):
        report = self.run_report(
            securities(TURBO), securities(TURBO, name="second"), turbo()
        )
        (row,) = report["derivatives"]
        self.assertEqual(row["value_eur"], "800.00")
        self.assertEqual(report["crashes"][2]["knocked_out"], ["Acme Turbo"])

    def test_no_loss_share_without_positive_net_worth(self):
        report = self.run_report(securities(SHARE), typed("loan", "debt", -600))
        self.assertIsNone(report["single_falls"][0]["loss_pct"])
        self.assertEqual(report["crashes"][0]["loss_pct"], "20.0")
        self.assertEqual(report["crashes"][0]["net_worth_after_eur"], "-120.00")

    def test_net_worth_and_derivative_age_gaps(self):
        old = "2026-03-25"  # 36 days
        self.assertEqual(
            self.texts(
                typed("cash", "cash", 1, old),
                securities(TURBO),
                turbo(as_of=old),
                '[[accounts]]\nid = "x"\nname = "X"\nkind = "cash"\nmissing = "None"',
            ),
            [
                "The cash: last data 36 days old.",
                "X: None",
                "Acme Turbo: derivative data 36 days old.",
            ],
        )
        fresh = self.run_report(securities(TURBO), turbo(as_of="2026-03-26"))
        self.assertTrue(fresh["complete"])
        stale = self.run_report(securities(TURBO), turbo(as_of=old))
        self.assertTrue(stale["derivatives"][0]["stale"])

    def test_fund_named_covered_call_is_not_a_derivative(self):
        self.assertEqual(self.texts(FUNDS, securities(("Covered Call", C, 100))), [])

    def test_position_that_looks_like_a_derivative(self):
        for name in "TURBO X|Knock-Out X|X Call 12|X put|Optionsschein X|X Hebel".split(
            "|"
        ):
            with self.subTest(name):
                report = self.run_report(securities((name, A, 100)))
                self.assertEqual(
                    report["gaps"],
                    [
                        {
                            "text": f"{name}: looks like a derivative without a"
                            " derivatives entry. It counts at market value only."
                        }
                    ],
                )
                self.assertEqual(report["companies"][0]["exposure_eur"], "100.00")
        for name in ("Callaway", "Computer", "Turbomachines"):
            self.assertEqual(self.texts(securities((name, A, 100))), [])

    def test_securities_without_positions_fall_too(self):
        report = self.run_report(
            securities(("Acme", A, 100)), typed("old", "securities", 300)
        )
        self.assertEqual(report["crashes"][0]["loss_eur"], "80.00")
        self.assertEqual(
            [gap["text"] for gap in report["gaps"]],
            [
                "Securities of 300.00 EUR have no positions."
                " They count in the crashes, not in the companies."
            ],
        )

    def test_entry_that_is_not_held_is_ignored(self):
        report = self.run_report(securities(SHARE), turbo(as_of="2020-01-01"))
        self.assertEqual((report["derivatives"], report["gaps"]), ([], []))

    def test_refusals(self):
        held = securities(TURBO)
        order = "knock_out_eur >= strike_eur"
        cases = [
            (order, (held, turbo(price=60))),
            (order, (held, turbo(knock_out=59))),
            (order, (held, turbo(knock_out=100))),
            ("strike_eur must be a positive", (held, turbo(strike=0))),
            ("duplicate ISIN", (held, turbo(), turbo(B.lower()))),
            ("future date", (held, turbo(as_of="2026-05-01"))),
            ("must be a date", (held, turbo(as_of='"x"'))),
            ("missing fields: as_of", (held, turbo().split("as_of")[0])),
            ("unknown fields: ratio", (held, turbo() + "ratio = 1")),
            ("funds must be a list", ("funds = 1", held)),
            ("funds: each entry", ("funds = [1]", held)),
        ]
        for message, parts in cases:
            with self.subTest(message), self.assertRaisesRegex(ValueError, message):
                self.run_report(*parts)

    def test_command_and_json_contract(self):
        today = date.today().isoformat()
        self.accounts.write_text(
            "\n".join(
                (
                    FUNDS,
                    securities(SHARE, TURBO, FUND, ("Put X", D, 1), as_of=today),
                    turbo(as_of=today),
                    GROUP,
                )
            ),
            encoding="utf-8",
        )
        outputs = []
        for extra in ((), ("--json",)):
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                code = main(
                    ["risk", "--accounts", str(self.accounts)]
                    + ["--ledger-dir", str(self.ledger), *extra]
                )
            self.assertEqual(code, 0)
            outputs.append(out.getvalue())
        for shown in ("not a forecast", "Acme Turbo", "effective holdings", "Gaps"):
            self.assertIn(shown, outputs[0])
        report = json.loads(outputs[1])
        self.assertEqual(
            list(report),
            "as_of complete securities_eur net_worth_eur effective_holdings companies"
            " derivatives crashes single_falls gaps".split(),
        )
        rows = {
            "companies": "name value_eur share_pct exposure_eur exposure_pct fund",
            "derivatives": "name isin company value_eur exposure_eur leverage"
            " knock_out_fall_pct stale",
            "crashes": "fall_pct securities_after_eur loss_eur loss_pct"
            " net_worth_after_eur knocked_out",
            "single_falls": "name fall_pct loss_eur loss_pct knocked_out",
            "gaps": "text",
        }
        for key, fields in rows.items():
            self.assertTrue(report[key])
            for row in report[key]:
                self.assertEqual(list(row), fields.split())


if __name__ == "__main__":
    unittest.main()
