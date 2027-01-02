"""Synthetic checks for the policy check and the allocation gate."""

import json
from datetime import date
from pathlib import Path
from unittest.mock import patch

from test_analysis import POLICY
from test_integrity import BANK, RENT, SALARY, TemporaryLedger, cli
from ledger_store import apply_ledger_import

DECIDED = """tolerable_loss_eur = 100
custodians = ["A"]
review_by = 2026-12-31
"""
GOAL = """
[[goals]]
name = "Example"
needed_by = 2040-01-01
"""
COMPLETE = DECIDED + POLICY + GOAL


class PolicyGate(TemporaryLedger):
    def setUp(self):
        super().setUp()
        clock = patch("policy.today", return_value=date(2026, 2, 10))
        self.clock = clock.start()
        self.addCleanup(clock.stop)
        self.policy = self.root / "policy.toml"
        self.policy.write_text(COMPLETE)
        apply_ledger_import(self.ledger, [SALARY, RENT])

    def check(self, text):
        self.policy.write_text(text)
        return cli("policy-check", self.policy)

    def allocate(self, *extra):
        holdings = self.root / "holdings.json"
        holdings.write_text(
            '[{"broker":"A","isin":"TEST","asset_class":"equity","shares":2,"market_value":500}]'
        )
        controls = self.root / "controls.csv"
        controls.write_text(
            "as_of,broker,isin,shares,market_value,currency\n2026-01-31,A,TEST,2,500,EUR\n"
        )
        statements = self.root / "statements.csv"
        statements.write_text(
            f"month,account,opening,closing,count\n2026-01,{BANK},0,300,2\n"
        )
        base = ["allocate", "--policy", self.policy, "--holdings", holdings]
        checks = ["--check-positions", controls, "--ledger-dir", self.ledger]
        checks += ["--statements", statements, "--from", "2026-01-01"]
        checks += ["--to", "2026-01-31"]
        return cli(
            *base,
            *([] if "unchecked" in extra else checks),
            *[e for e in extra if e != "unchecked"],
        )

    def test_the_class_of_the_accounts_file_wins(self):
        # The policy gives `equity` 80 and `bond` 20. The holding of 500 EUR is `equity` in its own file.
        before = self.allocate()[1]
        account = '[[accounts]]\nid = "g"\nname = "G"\nkind = "cash"\nvalue_eur = 10\nas_of = 2026-01-31\n'
        instrument = '[[instruments]]\nisin = "TEST"\nclass = "bond"\n'
        self.policy.with_name("accounts.toml").write_text(account + instrument)
        after = self.allocate()[1]
        self.assertEqual(before["before_drift_pct"], "20.00")
        self.assertEqual(after["before_drift_pct"], "80.00")

    def test_the_file_that_the_web_page_writes_is_ready(self):
        example = Path(__file__).parent.parent / "web/test/policy-example.toml"
        rc, data = self.check(example.read_text())
        self.assertEqual((rc, data["ready"], data["blockers"]), (0, True, []))

    def test_complete_policy_is_ready(self):
        rc, data = self.check(COMPLETE)
        self.assertEqual((rc, data["ready"], data["blockers"]), (0, True, []))
        decided = data["decided"]
        self.assertEqual(decided["tolerable_loss_eur"], "100.00")
        self.assertEqual(sum(float(t["weight_pct"]) for t in decided["targets"]), 100)
        self.assertEqual(
            decided["goals"],
            [{"name": "Example", "needed_by": "2040-01-01", "amount_eur": None}],
        )

    def test_without_a_file_every_decision_is_open(self):
        accounts = self.ledger / "accounts.toml"
        rc, data = cli("policy-check", "--accounts", accounts)
        self.assertEqual((rc, data["ready"], data["decided"]), (1, False, None))
        self.assertIn("Missing decision: goals.", data["blockers"])
        accounts.with_name("policy.toml").write_text(COMPLETE)
        self.assertEqual(cli("policy-check", "--accounts", accounts)[0], 0)

    def test_each_gap_blocks(self):
        for old, new, expected in [
            ("tolerable_loss_eur = 100\n", "", "Missing decision: tolerable_loss_eur"),
            ("loss_eur = 100", "loss_eur = 0", "above zero"),
            ("loss_eur = 100", 'loss_eur = "x"', "euros and cents"),
            ('["A"]', "[]", "List each institution"),
            ("review_by = 2026-12-31", "review_by = 2026-01-01", "has passed"),
            ("review_by = 2026-12-31", 'review_by = "soon"', "to a date"),
            ("review_by", "reviewby", "Did you mean review_by?"),
            ("needed_by = 2040-01-01", "", "needs a needed_by date"),
            ("2040-01-01", "2040-01-01T00:00:00", "needs a needed_by date"),
            ("2040-01-01", "2026-01-01", "needed_by date that has passed"),
            (GOAL, "", "Missing decision: goals"),
            ("equity = 80", "equity = 70", "sum to 1 or 100"),
            ("cash_reserve = 4200\n", "", "Missing policy fields: cash_reserve"),
        ]:
            with self.subTest(expected=expected, new=new):
                rc, data = self.check(COMPLETE.replace(old, new, 1))
                self.assertEqual(rc, 1)
                self.assertFalse(data["ready"])
                self.assertIn(expected, " ".join(data["blockers"]))

    def test_ready_allocation_prints_orders(self):
        rc, data = self.allocate()
        self.assertEqual((rc, data["blockers"]), (0, []))
        self.assertTrue(data["decision_ready"])
        self.assertTrue(data["scenarios"]["pro_rata"]["orders"])

    def test_blocked_allocation_withholds_orders_unless_illustrated(self):
        rc, data = self.allocate("unchecked")
        self.assertEqual(rc, 1)
        self.assertFalse(data["decision_ready"])
        self.assertNotIn('"orders"', json.dumps(data))
        self.assertIn("Positions are not checked", " ".join(data["blockers"]))
        self.assertIn("budget is not checked", " ".join(data["blockers"]))
        rc, data = self.allocate("unchecked", "--illustrate")
        self.assertEqual(rc, 0)
        self.assertFalse(data["decision_ready"])
        self.assertTrue(data["scenarios"]["pro_rata"]["orders"])

    def test_old_or_future_snapshot_blocks(self):
        for day, expected in [
            (date(2026, 12, 1), "days old"),
            (date(2026, 1, 30), "future date"),
        ]:
            with self.subTest(day=day):
                self.clock.return_value = day
                rc, data = self.allocate()
                self.assertEqual(rc, 1)
                self.assertIn(expected, " ".join(data["blockers"]))

    def test_custodian_without_holdings_blocks(self):
        self.policy.write_text(COMPLETE.replace('["A"]', '["B"]'))
        rc, data = self.allocate()
        self.assertEqual(rc, 1)
        text = " ".join(data["blockers"])
        self.assertIn("No holdings from custodian b", text)
        self.assertIn("Holdings from a, which", text)
