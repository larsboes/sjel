"""Synthetic checks for `rules-check`, `month-plan` and `sale-steps`. All holdings, prices and rules are invented."""

import json
import tempfile
import unittest
from datetime import UTC, date, datetime
from pathlib import Path

from guide import Market
from month_plan import month_plan
from rules_check import render, rules_check
from sale_steps import sale_steps
from test_guide import ACCOUNTS as BARE
from test_guide import NOW, RULES, SHARE, TODAY, TURBO, FakeSc
from test_guide import envelope as answer
from test_integrity import cli

BETA = "XX0000000003"
ACCOUNTS = (
    "allowance_eur = 1000\n"
    + BARE.replace('kind = "securities"\n', 'kind = "securities"\ninstitution = "Broker"\n')
    + "".join(
        f'[[instruments]]\nisin = "{isin}"\nclass = "{name}"\n'
        for isin, name in ((SHARE, "shares"), (TURBO, "shares"), (BETA, "bonds"))
    )
    + """
[[tax]]
institution = "Broker"
year = 2026
as_of = 2026-12-20
order_eur = 800
used_eur = 100
stock_loss_eur = 0
other_loss_eur = 0
"""
)  # fmt: skip
POLICY = """tolerable_loss_eur = 3000
custodians = ["Broker"]
review_by = 2027-12-31
cash_reserve = 7000
monthly_living_expenses = 1000
target_reserve_months = 7
upcoming_expenses = 0
monthly_contribution = 1000
[targets]
shares = 20
bonds = 80
[[goals]]
name = "Example"
needed_by = 2040-01-01
"""
BAND = "band_pp = 5\n"
SALE = f"""
allowance_eur = 1000
tax_years = []
scenarios = {{}}
[[positions]]
id = "Acme"
isin = "{SHARE}"
institution = "Broker"
pot = "stock"
price_eur = 1
lots = [["2024-01-01", 4, 20], ["2025-01-01", 6, 70]]
[[positions]]
id = "Beta"
isin = "{BETA}"
institution = "Broker"
pot = "other"
value_eur = 1
gain_eur = 1
[[positions]]
id = "Old name"
institution = "Broker"
pot = "other"
value_eur = 1
gain_eur = 1
"""


class Case(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.ledger = self.root / "Finance/Ledger"
        self.ledger.mkdir(parents=True)
        self.accounts = self.ledger / "accounts.toml"
        self.write(ACCOUNTS, BAND + RULES, POLICY)
        snapshot = self.root / "Finance/2026/Statements/Scalable/2026-12-22T120000"
        snapshot.mkdir(parents=True)
        held = {"items": [{"isin": SHARE, "quantity": 10, "fifo_price": 50}]}
        (snapshot / "holdings.json").write_text(answer("broker.holdings", held))
        self.sc = FakeSc()

    def write(self, accounts=None, rules=None, policy=None):
        names = "accounts.toml", "guide.toml", "policy.toml"
        for name, text in zip(names, (accounts, rules, policy)):
            if text is not None:
                (self.ledger / name).write_text(text)


class RulesCheck(Case):
    def report(self, today=TODAY, now=NOW):
        market = Market(self.root / "cache", now, self.sc)
        return rules_check(
            self.ledger / "guide.toml", self.accounts, self.ledger, today, market
        )

    def rows(self, kind, **when):
        return [row for row in self.report(**when)["rules"] if row["kind"] == kind]

    def states(self, kind, **when):
        return [row["state"] for row in self.rows(kind, **when)]

    def test_what_needs_a_look_comes_first(self):
        report = self.report()
        states = [row["state"] for row in report["rules"]]
        self.assertEqual(states, sorted(states, key=("reached", "unknown", "near", "ok").index))  # fmt: skip
        self.assertEqual({row["kind"] for row in report["rules"]}, {"step", "reserve", "band", "company", "review", "order", "allowance"})  # fmt: skip
        self.assertEqual(report["not_set"], [])
        text = render(report, lambda text, *_: text)
        self.assertIn("Needs a look Acme at or above 95.00 EUR | now 100.00 EUR | since the week of 2026-12-21", text)  # fmt: skip
        for word in ("should", "recommend", "sell", "buy"):
            self.assertNotIn(word, text.lower())

    def test_a_price_step_says_since_when(self):
        above, below = [row for row in self.rows("step") if row["state"] == "reached"]
        # Week 28 closed at 88, all others at 100.
        self.assertEqual((above["since"], above["since_or_earlier"]), ("2026-12-21", False))  # fmt: skip
        self.assertEqual((below["value"], below["since"]), ("88.00", "2026-12-14"))
        self.write(rules=RULES.replace("price_eur = 95", "price_eur = 80"))
        above = self.rows("step")[0]
        self.assertEqual((above["since"], above["since_or_earlier"]), ("2026-06-01", True))  # fmt: skip

    def test_a_price_step_at_its_exact_price_is_reached(self):
        for old, new in (("price_eur = 95", "price_eur = 100"), ("price_eur = 90", "price_eur = 88")):  # fmt: skip
            with self.subTest(new):
                self.write(rules=RULES.replace(old, new))
                self.assertEqual(self.states("step"), ["reached", "reached", "ok"])

    def test_an_old_or_missing_price_cannot_say(self):
        self.report()
        self.sc.fail = True
        later = datetime(2026, 12, 27, 15, tzinfo=UTC)
        rows = self.rows("step", today=later.date(), now=later)
        # The last finished week is still the newest one that the prices hold.
        self.assertEqual([row["state"] for row in rows], ["reached", "unknown", "unknown"])  # fmt: skip
        self.assertEqual(rows[1]["note"], "The price is from 2026-12-22.")
        self.assertIsNone(rows[1]["since"])
        # The running week of 22 December never became a finished one in the saved prices.
        later = datetime(2027, 1, 8, 15, tzinfo=UTC)
        self.assertEqual(self.states("step", today=later.date(), now=later), ["unknown"] * 3)  # fmt: skip
        for file in (self.root / "cache").iterdir():
            file.unlink()
        self.assertEqual(self.rows("step")[0]["note"], "There is no price.")

    def test_a_done_step_is_not_checked(self):
        self.write(rules=RULES.replace('"decided"', '"done"'))
        self.assertEqual(self.states("step"), ["reached", "ok"])

    def test_a_class_leaves_its_band_only_beyond_the_limit(self):
        # Shares are 15 % of the securities and the target is 20 %.
        shares, bonds = self.rows("band")
        self.assertEqual((shares["state"], shares["value"], bonds["value"]), ("ok", "-5.0", "+5.0"))  # fmt: skip
        self.write(rules=RULES.replace("limit_pct", "band_pp = 4.9\nlimit_pct"))
        self.assertEqual(self.states("band"), ["reached", "reached"])

    def test_rounding_cannot_move_a_class_to_the_limit(self):
        for offset, state, drift in ((-4, "reached", "5.04"), (4, "ok", "4.96")):
            with self.subTest(offset):
                self.write(
                    ACCOUNTS.replace(
                        "value_eur = 1000,", f"value_eur = {1000 + offset},"
                    ).replace("value_eur = 8500,", f"value_eur = {8500 - offset},")
                )
                shares, bonds = self.rows("band")
                self.assertEqual([shares["state"], bonds["state"]], [state, state])
                self.assertEqual(
                    [shares["value"], bonds["value"]], [f"-{drift}", f"+{drift}"]
                )

    def test_a_missing_class_or_an_old_depot_cannot_say(self):
        self.write(ACCOUNTS.replace(f'isin = "{BETA}"\nclass = "bonds"\n', f'isin = "{BETA}"\n'))  # fmt: skip
        rows = self.rows("band")
        self.assertEqual({row["state"] for row in rows}, {"unknown"})
        self.assertIn("have no class", rows[0]["note"])
        old = 'institution = "Broker"\nas_of = 2026-12-22'
        self.write(ACCOUNTS.replace(old, old.replace("12-22", "11-01")))
        self.assertEqual(self.states("band"), ["unknown"] * 2)
        company = self.rows("company")[1]
        self.assertEqual((company["state"], company["value"]), ("unknown", "20.0"))
        self.assertIn("51 days old", company["note"])

    def test_a_second_depot_without_data_cannot_say(self):
        depot = '[[accounts]]\nid = "b"\nname = "Old depot"\nkind = "securities"\nmissing = "No statement"\n'
        self.write(ACCOUNTS.replace("[companies]", depot + "[companies]"))
        self.assertEqual(self.states("band") + self.states("company"), ["unknown"] * 4)

    def test_an_old_cash_account_does_not_hide_a_company(self):
        self.write(ACCOUNTS.replace("value_eur = 5000\nas_of = 2026-12-22", "value_eur = 5000\nas_of = 2026-10-01"))  # fmt: skip
        self.assertEqual(self.states("company"), ["reached"] * 2)

    def test_a_company_at_its_exact_limit_is_within(self):
        self.assertEqual([row["company"] for row in self.rows("company")], ["Beta", "Acme"])  # fmt: skip
        self.assertEqual(self.states("company"), ["reached", "reached"])
        # Acme counts 20 % with its leverage, and Beta 85 %.
        self.write(rules=RULES.replace("limit_pct = 15", "limit_pct = 85"))
        [row] = self.rows("company")
        self.assertEqual((row["state"], row["value"], row["note"]), ("ok", "85.0", "The largest is Beta."))  # fmt: skip

    def test_the_reserve(self):
        reserve = self.rows("reserve")[0]
        self.assertEqual((reserve["state"], reserve["value"], reserve["limit"]), ("reached", "7000.00", "10000.00"))  # fmt: skip
        self.write(rules=RULES.replace("eur = 10000", "eur = 7000"))
        self.assertEqual(self.states("reserve"), ["ok", "ok"])
        self.write(ACCOUNTS.replace("value_eur = 7000\nas_of = 2026-12-22", "value_eur = 7000\nas_of = 2026-10-01"))  # fmt: skip
        self.assertEqual(self.states("reserve"), ["unknown", "ok"])

    def test_the_review_date(self):
        for day, state, since in (
            ("2026-12-21", "reached", "2026-12-21"),
            ("2026-12-22", "near", None),
            ("2027-01-21", "near", None),
            ("2027-01-22", "ok", None),
        ):
            with self.subTest(day):
                self.write(policy=POLICY.replace("2027-12-31", day))
                [row] = self.rows("review")
                self.assertEqual((row["state"], row["since"]), (state, since))
        self.write(policy=POLICY.replace("2027-12-31", '"soon"'))
        self.assertEqual(self.states("review"), ["unknown"])

    def test_exemption_orders(self):
        for used, state in ((719.99, "ok"), (720, "near"), (799.99, "near"), (800, "reached")):  # fmt: skip
            with self.subTest(used):
                self.write(ACCOUNTS.replace("used_eur = 100", f"used_eur = {used}"))
                self.assertEqual(self.states("order"), [state])
        other = '[[tax]]\ninstitution = "Bank"\nyear = 2026\n'
        dated = "as_of = 2026-12-20\nused_eur = 0\norder_eur = "
        for text, orders, together in (
            (dated + "200\n", ["ok", "ok"], "ok"),
            (dated + "200.01\n", ["ok", "ok"], "reached"),
            (dated.replace("12-20", "10-20") + "900\n", ["unknown", "ok"], "unknown"),
            ('missing = "Not checked"\n', ["unknown", "ok"], "unknown"),
        ):
            with self.subTest(text):
                self.write(ACCOUNTS + other + text)
                self.assertEqual(self.states("order"), orders)
                self.assertEqual(self.states("allowance"), [together])
        self.write(ACCOUNTS.replace("order_eur = 800", "order_eur = 1100") + other + 'missing = "Not checked"\n')  # fmt: skip
        self.assertEqual(self.states("allowance"), ["reached"])

    def test_a_new_year_has_no_order_yet(self):
        first = datetime(2027, 1, 1, 9, tzinfo=UTC)
        [row] = self.rows("order", today=first.date(), now=first)
        self.assertEqual((row["state"], row["note"]), ("unknown", "No tax entry for 2027."))  # fmt: skip

    def test_what_is_not_set_gets_no_verdict(self):
        (self.ledger / "guide.toml").unlink()
        (self.ledger / "policy.toml").unlink()
        self.write(BARE)
        report = self.report()
        self.assertEqual(report["rules"], [])
        self.assertEqual(
            [row["key"] for row in report["not_set"]],
            ["targets", "band_pp", "limit_pct", "steps", "reserve", "review_by", "allowance_eur", "tax"],
        )  # fmt: skip

    def test_a_band_needs_target_weights_that_add_up(self):
        self.write(policy=POLICY.replace("bonds = 80", "bonds = 70"))
        [row] = self.rows("band")
        self.assertEqual(row["state"], "unknown")
        self.assertIn("sum to 1 or 100", row["note"])
        self.write(policy="")
        report = self.report()
        self.assertNotIn("band", {row["kind"] for row in report["rules"]})
        self.assertEqual([row["key"] for row in report["not_set"]], ["targets", "review_by"])  # fmt: skip


class MonthPlan(Case):
    def report(self):
        return month_plan(self.accounts, self.ledger, TODAY)

    def test_the_amount_goes_where_the_plan_lacks_most(self):
        amounts = self.report()["amounts"]
        rows = [(r["name"], r["amount_eur"], r["actual_pct"], r["after_pct"], r["target_pct"]) for r in amounts["classes"]]  # fmt: skip
        self.assertEqual(rows, [("shares", "700.00", "15.0", "20.0", "20.0"), ("bonds", "300.00", "85.0", "80.0", "80.0")])  # fmt: skip
        self.assertEqual((amounts["drift_before_pp"], amounts["drift_after_pp"]), ("5.00", "0.00"))  # fmt: skip

    def test_a_reserve_below_the_plan_comes_first(self):
        self.write(policy=POLICY.replace("cash_reserve = 7000", "cash_reserve = 6000"))
        amounts = self.report()["amounts"]
        self.assertEqual((amounts["to_reserve_eur"], amounts["to_invest_eur"]), ("1000.00", "0.00"))  # fmt: skip
        self.assertEqual({row["amount_eur"] for row in amounts["classes"]}, {"0.00"})

    def test_no_amount_without_a_complete_policy(self):
        (self.ledger / "policy.toml").unlink()
        report = self.report()
        self.assertIsNone(report["amounts"])
        self.assertEqual(len(report["missing"]), 10)
        self.assertNotIn("1000", json.dumps(report))
        self.write(policy=POLICY.replace("2027-12-31", "2026-12-21"))
        report = self.report()
        self.assertIsNone(report["amounts"])
        self.assertIn("review_by date has passed", report["problems"][0])

    def test_no_amount_with_incomplete_data(self):
        broker = 'institution = "Broker"\nas_of = 2026-12-22'
        for accounts, policy, message in (
            (ACCOUNTS.replace(broker, broker.replace("12-22", "11-01")), POLICY, "days old"),
            (ACCOUNTS.replace('class = "bonds"\n', ""), POLICY, "have no class"),
            (ACCOUNTS.replace('class = "bonds"', 'class = "gold"'), POLICY, "gold is not in your target"),
            (ACCOUNTS, POLICY.replace('["Broker"]', '["Broker", "Bank"]'), "No holdings from custodian bank"),
        ):  # fmt: skip
            with self.subTest(message):
                self.write(accounts, policy=policy)
                report = self.report()
                self.assertIsNone(report["amounts"])
                self.assertIn(message, " ".join(report["gaps"]))


class SaleSteps(Case):
    def report(self, sale=SALE, accounts=ACCOUNTS):
        (self.ledger / "sale.toml").write_text(sale)
        self.write('sale_plan = "sale.toml"\n' + accounts)
        return sale_steps(self.accounts, self.ledger, TODAY)

    def test_a_partial_sale_takes_the_oldest_lots_at_the_newest_value(self):
        acme = self.report()["positions"][0]
        self.assertIsNone(acme["problem"])
        # 10 units worth 1000. The lots cost 4 × 20 and 6 × 70, as the holding says.
        found = [(s["share_pct"], s["proceeds_eur"], s["gain_eur"], s["tax_eur"]) for s in acme["steps"]]  # fmt: skip
        self.assertEqual(found, [(25, "250.00", "200.00", "0.00"), (50, "500.00", "350.00", "0.00"), (100, "1000.00", "500.00", "0.00")])  # fmt: skip
        self.assertEqual(acme["steps"][2]["order_left_eur"], "200.00")
        # Shares are 1500 of 10000 before and 500 of 9000 after.
        self.assertEqual([(m["actual_pct"], m["after_pct"]) for m in acme["steps"][2]["mix"]], [("15.0", "5.6"), ("85.0", "94.4")])  # fmt: skip

    def test_tax_starts_after_the_order_and_the_losses(self):
        used = ACCOUNTS.replace("used_eur = 100", "used_eur = 700")
        whole = self.report(accounts=used)["positions"][0]["steps"][2]
        self.assertEqual((whole["tax_eur"], whole["after_tax_eur"], whole["order_left_eur"]), ("105.50", "894.50", "0.00"))  # fmt: skip
        loss = used.replace("stock_loss_eur = 0", "stock_loss_eur = 450")
        self.assertEqual(self.report(accounts=loss)["positions"][0]["steps"][2]["tax_eur"], "0.00")  # fmt: skip
        unknown = used.replace("stock_loss_eur = 0\n", "")
        self.assertIn("counts as 0", self.report(accounts=unknown)["positions"][0]["notes"][0])  # fmt: skip

    def test_without_lots_only_a_whole_sale(self):
        beta = self.report()["positions"][1]
        self.assertEqual([step["share_pct"] for step in beta["steps"]], [100])
        self.assertIn("only a whole sale", beta["notes"][0])

    def test_it_says_when_it_cannot_say(self):
        broker = 'institution = "Broker"\nas_of = 2026-12-22'
        for sale, accounts, message in (
            (SALE.replace(f'isin = "{SHARE}"\n', ""), ACCOUNTS, "Add its isin"),
            (SALE.replace("6, 70", "5, 70"), ACCOUNTS, "do not match"),
            (SALE.replace(", 6, 70]", "]"), ACCOUNTS, "date, units and unit cost"),
            (SALE.replace('pot = "stock"', 'pot = "x"'), ACCOUNTS, "pot must be"),
            (SALE.replace('pot = "stock"\n', ""), ACCOUNTS, "missing fields"),
            (SALE, ACCOUNTS.replace(broker, broker.replace("12-22", "11-01")), "is old"),
            (SALE, ACCOUNTS.replace(", gain_eur = 500", ""), "cost of the holding"),
            (SALE, ACCOUNTS.replace("as_of = 2026-12-20", "as_of = 2026-10-20"), "order is from 2026-10-20"),
            (SALE, ACCOUNTS.replace("year = 2026", "year = 2025"), "order for 2026 is unknown"),
            (SALE, ACCOUNTS.replace('name = "Depot"\nkind = "securities"\ninstitution = "Broker"', 'name = "Depot"\nkind = "securities"'), "no such holding"),
        ):  # fmt: skip
            with self.subTest(message):
                acme = self.report(sale, accounts)["positions"][0]
                self.assertEqual(acme["steps"], [])
                self.assertIn(message, acme["problem"])

    def test_a_missing_or_broken_file_is_a_sentence(self):
        report = sale_steps(self.accounts, self.ledger, TODAY)
        self.assertIn("no sale plan", report["problem"])
        self.assertIn("cannot be read", self.report("positions = 3")["problem"])
        self.assertIn("cannot be read", self.report("not toml")["problem"])

    def test_an_unknown_class_hides_the_mix(self):
        acme = self.report(accounts=ACCOUNTS.replace('class = "bonds"\n', ""))["positions"][0]  # fmt: skip
        self.assertEqual(acme["steps"][0]["mix"], [])
        self.assertIn("The mix is unknown", acme["notes"][0])


class Commands(Case):
    def test_each_command_prints_one_json_report(self):
        today = date.today().isoformat()
        # No price steps, so no command asks the broker for a price.
        self.write(
            f'[[accounts]]\nid = "giro"\nname = "Giro"\nkind = "cash"\nvalue_eur = 10\nas_of = {today}\n',
            "limit_pct = 10\n",
        )
        for command, key in (("rules-check", "rules"), ("month-plan", "missing"), ("sale-steps", "positions")):  # fmt: skip
            with self.subTest(command):
                code, report = cli(command, "--accounts", self.accounts, "--ledger-dir", self.ledger)  # fmt: skip
                self.assertEqual((code, report["as_of"]), (0, today))
                self.assertIn(key, report)


if __name__ == "__main__":
    unittest.main()
