"""Synthetic checks for `finance targets`. Holdings and weights are invented."""

import tempfile
import unittest
from datetime import date
from pathlib import Path

from targets import targets

TODAY = date(2026, 4, 30)
WORLD, BONDS, ACME = "XX0000000001", "XX0000000002", "XX0000000003"
ACCOUNTS = f"""funds = ["{WORLD}", "{BONDS}"]

[[accounts]]
id = "depot"
name = "Depot"
kind = "securities"
as_of = 2026-04-20
positions = [
  {{ name = "World Fund", isin = "{WORLD}", value_eur = 600 }},
  {{ name = "Bond Fund", isin = "{BONDS}", value_eur = 100 }},
  {{ name = "Acme", isin = "{ACME}", value_eur = 300 }},
]
"""
MAPPED = f"""
[[instruments]]
isin = "{WORLD}"
class = "Equity"
ter_pct = 0.2
currency = "mixed"

[[instruments]]
isin = "{BONDS}"
class = "bonds"
ter_pct = 0.1
currency = "EUR"
"""
SHARE = f"""
[[instruments]]
isin = "{ACME}"
class = "equity"
ter_pct = 0
currency = "USD"
"""
PLAN = "[targets]\nequity = 70\nbonds = 30\n"


class Targets(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()

    def report(self, accounts, policy=None):
        path = self.root / "accounts.toml"
        path.write_text(accounts)
        if policy is not None:
            (self.root / "policy.toml").write_text(policy)
        return targets(path, self.root, TODAY)

    @staticmethod
    def unmapped(report):
        return [row["isin"] for row in report["holdings"] if not row["class"]]

    def test_compares_each_class_with_the_plan(self):
        report = self.report(ACCOUNTS + MAPPED + SHARE, PLAN)
        rows = [
            (r["name"], r["target_pct"], r["actual_pct"], r["drift_pp"], r["positions"])
            for r in report["classes"]
        ]
        self.assertEqual(
            rows,
            [
                ("equity", "70.0", "90.0", "20.0", 2),
                ("bonds", "30.0", "10.0", "-20.0", 1),
            ],
        )
        self.assertEqual(report["drift_pp"], "20.0")
        self.assertEqual(self.unmapped(report), [])
        self.assertEqual(
            report["cost"],
            {
                "known_pct": "100.0",
                "known_annual_eur": "1.30",
                "weighted_pct": "0.13",
            },
        )
        self.assertEqual(
            [(r["currency"], r["share_pct"]) for r in report["currencies"]],
            [("mixed", "60.0"), ("USD", "30.0"), ("EUR", "10.0")],
        )
        self.assertEqual(report["largest_company"]["name"], "Acme")

    def test_names_holdings_without_a_class_and_hides_the_sums(self):
        report = self.report(ACCOUNTS + MAPPED, PLAN)
        self.assertEqual(self.unmapped(report), [ACME])
        self.assertEqual(report["unmapped_pct"], "30.0")
        self.assertIsNone(report["drift_pp"])
        self.assertIsNone(report["cost"]["weighted_pct"])
        self.assertEqual(report["cost"]["known_annual_eur"], "1.30")
        self.assertEqual(report["cost"]["known_pct"], "70.0")

    def test_a_missing_policy_names_every_decision_and_no_amount(self):
        report = self.report(ACCOUNTS + MAPPED + SHARE)
        self.assertFalse(report["policy"]["ready"])
        keys = [row["key"] for row in report["policy"]["missing"]]
        self.assertEqual(keys[:3], ["tolerable_loss_eur", "goals", "targets"])
        self.assertEqual(len(keys), 10)
        self.assertEqual(report["policy"]["problems"], [])
        self.assertEqual({r["target_pct"] for r in report["classes"]}, {None})
        self.assertNotIn("orders", str(report))

    def test_targets_show_while_other_decisions_are_open(self):
        report = self.report(ACCOUNTS + MAPPED + SHARE, PLAN)
        keys = [row["key"] for row in report["policy"]["missing"]]
        self.assertIn("goals", keys)
        self.assertNotIn("targets", keys)
        self.assertEqual(report["drift_pp"], "20.0")

    def test_weights_that_do_not_add_up_are_a_problem(self):
        report = self.report(ACCOUNTS, "[targets]\nequity = 70\n")
        self.assertIn("must sum to 1 or 100", " ".join(report["policy"]["problems"]))
        self.assertEqual(report["classes"], [])

    def test_a_class_outside_the_plan_has_the_target_zero(self):
        gold = SHARE.replace('"equity"', '"gold"')
        rows = self.report(ACCOUNTS + MAPPED + gold, PLAN)["classes"]
        self.assertEqual(
            [(r["name"], r["in_plan"], r["target_pct"], r["drift_pp"]) for r in rows][2],
            ("gold", False, "0.0", "30.0"),
        )  # fmt: skip

    def test_securities_without_positions_stay_unmapped(self):
        total = '\n[[accounts]]\nid = "x"\nname = "X"\nkind = "securities"\nvalue_eur = 1000\nas_of = 2026-04-20\n'
        report = self.report(ACCOUNTS + total + MAPPED + SHARE, PLAN)
        self.assertEqual(report["unmapped_pct"], "50.0")
        self.assertEqual(self.unmapped(report), [])
        self.assertIsNone(report["drift_pp"])

    def test_adds_up_what_the_securities_depend_on(self):
        facts = MAPPED.replace('currency = "mixed"', 'currency = "mixed"\nsector = "mixed"\nregion = "World"')  # fmt: skip
        share = SHARE + 'sector = "Shipping"\n'
        turbo = f"""
[[derivatives]]
isin = "{ACME}"
underlying_price_eur = 100
strike_eur = 50
knock_out_eur = 50
as_of = 2026-04-20
"""
        depends = self.report(ACCOUNTS + facts + share + turbo)["depends"]
        # The certificate moves like twice its value of 300.
        self.assertEqual(
            depends["sector"],
            {
                "unknown_pct": "10.0",
                "rows": [
                    {"name": "mixed", "exposure_pct": "60.0", "isins": [WORLD]},
                    {"name": "shipping", "exposure_pct": "60.0", "isins": [ACME]},
                ],
            },
        )
        self.assertEqual([row["name"] for row in depends["region"]["rows"]], ["world"])
        self.assertEqual(depends["region"]["unknown_pct"], "70.0")
        self.assertEqual(depends["currency"]["unknown_pct"], "0.0")

    def test_a_depot_without_positions_keeps_the_facts_incomplete(self):
        total = '\n[[accounts]]\nid = "x"\nname = "X"\nkind = "securities"\nvalue_eur = 1000\nas_of = 2026-04-20\n'
        report = self.report(ACCOUNTS + total + MAPPED + SHARE)
        self.assertEqual(report["depends"]["currency"]["unknown_pct"], "50.0")

    def test_bad_entries_are_refused(self):
        for bad, message in [
            (MAPPED + MAPPED, "duplicate ISIN"),
            (MAPPED.replace("0.2", "-1"), "from 0 to 100"),
            (MAPPED.replace('"EUR"', '"Euro"'), "code such as EUR"),
            (MAPPED.replace("ter_pct", "fee"), "unknown fields"),
            (MAPPED + 'sector = "unknown"\n', "leave it out"),
        ]:
            with self.assertRaisesRegex(ValueError, message):
                self.report(ACCOUNTS + bad)

    def test_an_empty_portfolio_has_no_shares(self):
        giro = '[[accounts]]\nid = "g"\nname = "G"\nkind = "cash"\nvalue_eur = 10\nas_of = 2026-04-20\n'
        report = self.report(giro, PLAN)
        self.assertEqual([r["actual_pct"] for r in report["classes"]], [None, None])
        self.assertIsNone(report["largest_company"])
