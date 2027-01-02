"""Synthetic checks for `finance edit`. Merchants, amounts and rules are invented."""

import argparse
import contextlib
import io
import json
import os
import tempfile
import tomllib
import unittest
from datetime import date
from decimal import Decimal
from pathlib import Path
from unittest import mock

import edit
from importers import BankRow
from ledger_store import LedgerRow, apply_ledger_import, load_vault_ledger
from rules import classify_row, load_rules_config

UNCAT = "expenses:uncategorized"
FOOD = "expenses:food:groceries"
RULES = """# My rules
[[rules]]
name = "Bakery"            # keep me
match = "\\\\bbackhaus\\\\b"
account = "Expenses:Food:Bakery"
"""
GUIDE = """# My guide
limit_pct = 15                  # largest share

[reserve]                       # emergency money
eur = 10000                     # three months
account = "saved"

[keep]
eur = 1000
account = "giro"

# Open charges
[[pending]]                     # not on the card yet
name = "Shoes"
eur = 200

[[pending]]
name = "Train"
eur = 45.50

# The certificate
[[positions]]
name = "Acme"
company = "Acme"
isin = "XX0000000001"
[[positions.steps]]
when = "above"                  # or below
price_eur = 95.5                # share price
quantity = 2
state = "decided"
[[positions.steps]]
when = "below"
price_eur = 90
state = "proposed"
# The end
"""
ACCOUNTS = """[[accounts]]
id = "giro"
name = "Giro"
kind = "cash"
ledger = "assets:bank:giro"

[[accounts]]
id = "loan"
name = "Loan"
kind = "debt"
value_eur = -5000               # typed, negative
as_of = 2026-03-31              # statement date
"""


def row(n, description, category=UNCAT, amount="-10.00", year=2026):
    return LedgerRow(date(year, 1, n), description, "assets:bank:giro", Decimal(amount), "EUR", category, f"id-{n}")  # fmt: skip


ROWS = [
    row(1, "ALPHA MARKT 123 JENA · card 7"),
    row(2, "Alpha Markt 456 Köln", amount="-20.00", year=2025),
    row(3, "ALPHA MARKT 789 JENA", FOOD),
    row(4, "ALPHA TANKSTELLE JENA", amount="-60.00"),
    row(5, "Backhaus Nord Jena", amount="-3.00"),
    row(6, "BETA SHOP JENA", "expenses:shopping:online"),
    row(7, "BETA SHOP KOELN", "expenses:household:furniture"),
    row(8, "BETA SHOP", amount="-1.00"),
    row(9, "ALPHA MARKT refund", "income:uncategorized", "5.00"),
]


class EditTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name).resolve()
        self.dir = root / "Ledger"
        self.dir.mkdir()
        self.input = root / "input.json"
        env = {"SJEL_FINANCE_BACKUPS": str(root / "backups")}
        patch = mock.patch.dict(os.environ, env)
        patch.start()
        self.addCleanup(patch.stop)
        apply_ledger_import(self.dir, ROWS)
        self.write("rules.toml", RULES)
        self.write("guide.toml", GUIDE)
        self.write("accounts.toml", ACCOUNTS)

    def write(self, name, content):
        (self.dir / name).write_bytes(content.encode())

    def read(self, name):
        return (self.dir / name).read_bytes().decode()

    def files(self):
        return {path.name: path.read_bytes() for path in self.dir.iterdir()}

    def cli(self, *argv):
        common = argparse.ArgumentParser(add_help=False)
        common.add_argument("--json", action="store_true", default=argparse.SUPPRESS)
        parser = argparse.ArgumentParser()
        edit.add_parser(parser.add_subparsers(), [common])
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(edit.cmd_edit(parser.parse_args(["edit", *argv])), 0)
        return json.loads(out.getvalue()) if "--json" in argv else out.getvalue()

    def apply(self, *ops):
        self.input.write_text(json.dumps({"changes": ops}))
        return self.cli("apply", "--input", str(self.input), "--ledger-dir", str(self.dir), "--json")  # fmt: skip

    def refused(self, message, *ops):
        before = self.files()
        with self.assertRaisesRegex(ValueError, message):
            self.apply(*ops)
        self.assertEqual(self.files(), before)
        self.assertEqual(self.cli("history", "--json"), {"changes": []})

    def values(self):
        return self.cli("values", "--ledger-dir", str(self.dir), "--json")

    def categories(self):
        return {r.source_id: r.category for r in load_vault_ledger(self.dir)}

    @staticmethod
    def category(n, name=FOOD, scope="merchant"):
        return {"op": "category", "id": f"id-{n}", "category": name, "scope": scope}

    # Payments

    def test_payments_lists_the_largest_open_rows_first(self):
        report = self.cli("payments", "--ledger-dir", str(self.dir), "--json")
        self.assertEqual(
            [p["id"] for p in report["payments"]],
            ["id-4", "id-2", "id-1", "id-9", "id-5", "id-8"],
        )
        self.assertIn("expenses:shopping:online", report["categories"])
        found = {p["id"]: p for p in report["payments"]}
        self.assertEqual(found["id-1"]["merchant"], "alpha markt")
        self.assertEqual(found["id-1"]["same_merchant"], {"count": 2, "total_eur": "-30.00"})  # fmt: skip
        self.assertIsNone(found["id-8"]["merchant"])  # two categories in its history
        self.assertEqual(found["id-8"]["same_merchant"]["count"], 1)

    def test_payments_all_is_newest_first(self):
        report = self.cli("payments", "--all", "--ledger-dir", str(self.dir), "--json")
        self.assertEqual(
            [p["id"] for p in report["payments"]],
            [f"id-{n}" for n in (9, 8, 7, 6, 5, 4, 3, 1, 2)],
        )
        self.assertFalse(report["payments"][2]["uncategorized"])

    def test_scope_one_changes_one_row_and_undo_restores_it(self):
        before = self.files()
        result = self.apply(self.category(1, "expenses:new-kind:a_b", "one"))
        self.assertEqual((result["changed_rows"], result["added_rules"]), (1, 0))
        self.assertEqual(self.categories()["id-1"], "expenses:new-kind:a_b")
        self.assertEqual(self.categories()["id-2"], UNCAT)
        entry = self.cli("history", "--json")["changes"][0]
        self.assertEqual((entry["id"], entry["label"], entry["can_undo"]), (result["change_id"], "Categorize 1 payment", True))  # fmt: skip
        undone = self.cli("undo", result["change_id"], "--json")
        self.assertEqual(undone["id"], result["change_id"])
        self.assertEqual(self.files(), before)

    def test_merchant_scope_adds_a_rule_that_an_import_uses(self):
        before = self.files()
        result = self.apply(self.category(1))
        self.assertEqual((result["changed_rows"], result["added_rules"]), (2, 1))
        after = self.categories()
        self.assertEqual((after["id-1"], after["id-2"]), (FOOD, FOOD))
        self.assertEqual((after["id-4"], after["id-9"]), (UNCAT, "income:uncategorized"))  # fmt: skip
        self.assertTrue(self.read("rules.toml").startswith(RULES))
        config = load_rules_config(self.dir / "rules.toml")
        for payee, text in (("", "Alpha Markt 9 Berlin"), ("Alpha Markt", "card 1")):
            new = BankRow(1, date(2026, 5, 1), payee, text, Decimal(-7), "EUR")
            self.assertEqual(classify_row(new, config)[0], FOOD)
        self.cli("undo", result["change_id"], "--json")
        self.assertEqual(self.files(), before)

    def test_merchant_scope_creates_a_missing_rules_file_and_undo_removes_it(self):
        (self.dir / "rules.toml").unlink()
        result = self.apply(self.category(1))
        self.assertEqual(len(load_rules_config(self.dir / "rules.toml").rules), 1)
        self.cli("undo", result["change_id"], "--json")
        self.assertFalse((self.dir / "rules.toml").exists())

    def test_merchant_scope_refuses_other_categories(self):
        self.refused("have the category expenses:food:groceries.*only this payment", self.category(1, "expenses:other"))  # fmt: skip
        self.refused("No safe rule.*only this payment", self.category(8))
        self.refused("real category", self.category(1, UNCAT))

    def test_merchant_scope_refuses_a_shadowed_rule(self):
        self.refused('"Bakery" sorts this payment to expenses:food:bakery.*only this payment', self.category(5))  # fmt: skip
        result = self.apply(self.category(5, "expenses:food:bakery"))
        self.assertEqual((result["changed_rows"], result["added_rules"]), (1, 0))

    def test_merchant_scope_leaves_rows_that_an_earlier_rule_wins(self):
        self.write("rules.toml", '[[rules]]\nmatch = "köln"\naccount = "expenses:trip"\n')  # fmt: skip
        self.assertEqual(self.apply(self.category(1))["changed_rows"], 1)
        self.assertEqual(self.categories()["id-2"], UNCAT)

    def test_category_and_id_are_checked(self):
        for name in ("food", "Expenses:Food", "assets:bank", "expenses:", "expenses:a b", 3):  # fmt: skip
            with self.subTest(name):
                self.refused("Write the category", self.category(1, name, "one"))
        self.refused("no longer in the ledger", self.category(99))
        self.refused("scope must", self.category(1, scope="all"))

    # Guide and accounts

    def test_values(self):
        report = self.values()
        self.assertEqual(report["rules"], {"limit_pct": "15", "band_pp": None, "reserve_eur": "10000.00", "keep_eur": "1000.00"})  # fmt: skip
        self.assertEqual(report["pending"][1], {"index": 1, "name": "Train", "amount_eur": "45.50"})  # fmt: skip
        self.assertEqual(
            report["steps"][1],
            {"position": 0, "step": 1, "name": "Acme", "when": "below", "price_eur": "90.00", "quantity": None, "state": "proposed"},
        )  # fmt: skip
        self.assertEqual(report["accounts"], [{"id": "loan", "name": "Loan", "value_eur": "-5000.00", "as_of": "2026-03-31"}])  # fmt: skip

    def test_values_without_files(self):
        (self.dir / "guide.toml").unlink()
        (self.dir / "accounts.toml").unlink()
        self.assertEqual(self.values(), {"rules": None, "pending": [], "steps": [], "accounts": []})  # fmt: skip
        self.refused("no guide.toml", {"op": "rules", "keep_eur": "5"})
        self.refused("no accounts.toml", {"op": "account_value", "id": "loan", "value_eur": "-1", "as_of": "2026-04-01"})  # fmt: skip

    def test_edits_keep_every_other_byte(self):
        self.apply(
            {"op": "rules", "limit_pct": "12.5", "reserve_eur": "9000", "keep_eur": "1000.00"},
            {"op": "step", "position": 0, "step": 0, "price_eur": "101.25", "state": "done"},
            {"op": "step", "position": 0, "step": 1, "quantity": "3", "name": "Acme", "when": "below"},
            {"op": "account_value", "id": "loan", "value_eur": "-4500.10", "as_of": "2026-04-30"},
        )  # fmt: skip
        expected = (
            GUIDE.replace("limit_pct = 15  ", "limit_pct = 12.5")
            .replace("eur = 10000 ", "eur = 9000  ")
            .replace("price_eur = 95.5  ", "price_eur = 101.25")
            .replace('"decided"', '"done"')
            .replace("# The end", "quantity = 3\n# The end")
        )
        self.assertEqual(self.read("guide.toml"), expected)  # fmt: skip
        self.assertEqual(
            self.read("accounts.toml"),
            ACCOUNTS.replace("-5000   ", "-4500.10").replace("2026-03-31", "2026-04-30"),
        )  # fmt: skip

    def test_pending_add_and_remove(self):
        name = 'Say "hi" \\ Köln # 1'
        result = self.apply(
            {"op": "pending_add", "name": name, "amount_eur": "12.30"},
            {"op": "pending_remove", "index": 0, "name": "Shoes"},
        )
        text = self.read("guide.toml")
        data = tomllib.loads(text)
        self.assertEqual([p["name"] for p in data["pending"]], ["Train", name])
        for comment in ("# Open charges", "# The certificate", "# The end"):
            self.assertIn(comment, text)
        self.assertEqual(result["changed_rows"], 0)
        self.assertEqual(self.values()["pending"][1]["amount_eur"], "12.30")
        self.cli("undo", result["change_id"], "--json")
        self.assertEqual(self.read("guide.toml"), GUIDE)

    def test_the_last_pending_charge_can_go_and_come_back(self):
        self.apply({"op": "pending_remove", "index": 1, "name": "Train"}, {"op": "pending_remove", "index": 0, "name": "Shoes"})  # fmt: skip
        self.assertEqual(self.values()["pending"], [])
        self.apply({"op": "pending_add", "name": "Hat", "amount_eur": "5"})
        self.assertEqual(self.values()["pending"][0]["name"], "Hat")
        self.assertEqual(len(self.values()["steps"]), 2)

    def test_stale_indices_are_refused(self):
        self.refused("pending charges changed", {"op": "pending_remove", "index": 0, "name": "Train"})  # fmt: skip
        self.refused("pending charges changed", {"op": "pending_remove", "index": 2, "name": "Train"})  # fmt: skip
        self.refused("planned steps changed", {"op": "step", "position": 0, "step": 2, "state": "done"})  # fmt: skip
        self.refused("planned steps changed", {"op": "step", "position": 0, "step": 0, "state": "done", "when": "below"})  # fmt: skip
        self.refused("from 0", {"op": "step", "position": -1, "step": 0, "state": "done"})  # fmt: skip

    def test_a_bad_second_change_saves_nothing(self):
        good = self.category(1), {"op": "rules", "keep_eur": "5"}
        self.refused("Change 3: rules: unknown", *good, {"op": "rules", "extra": 1})  # fmt: skip
        self.refused("Change 3: op must", *good, {"op": "delete"})

    def test_a_failed_write_puts_every_file_back(self):
        with mock.patch.object(edit, "replace_files", side_effect=OSError("disk full")):
            before = self.files()
            with self.assertRaisesRegex(OSError, "disk full"):
                self.apply(self.category(1))
        self.assertEqual(self.files(), before)

    def test_bad_values_are_refused(self):
        value = {"op": "account_value", "id": "loan", "value_eur": "-1", "as_of": "2026-04-01"}  # fmt: skip
        for message, op in (
            ("must be text", {"op": "rules", "keep_eur": 5.5}),
            ("must be text", {"op": "rules", "keep_eur": "5,50"}),
            ("must be text", {"op": "rules", "keep_eur": "1.234"}),
            ("positive", {"op": "rules", "keep_eur": "0"}),
            ("exceed 100", {"op": "rules", "limit_pct": "101"}),
            ("at least one", {"op": "rules"}),
            ("state must", {"op": "step", "position": 0, "step": 0, "state": "sold"}),
            ("one line", {"op": "pending_add", "name": "a\nb", "amount_eur": "5"}),
            ("negative value", value | {"value_eur": "1"}),
            ("future", value | {"as_of": "2999-01-01"}),
            ("must be a date", value | {"as_of": "soon"}),
            ("no typed value", value | {"id": "giro"}),
        ):
            with self.subTest(op):
                self.refused(message, op)

    def test_the_band_around_the_targets(self):
        self.refused("exceed 100", {"op": "rules", "band_pp": "101"})
        self.apply({"op": "rules", "band_pp": "7.5"})
        self.assertEqual(self.values()["rules"]["band_pp"], "7.5")
        self.assertIn("band_pp = 7.5", self.read("guide.toml"))

    def test_an_unsafe_layout_is_refused(self):
        self.write("guide.toml", 'reserve = { eur = 1, account = "a" }\npending = [{ name = "x", eur = 1 }]\n')  # fmt: skip
        self.refused("layout of guide.toml", {"op": "rules", "reserve_eur": "5"})
        self.refused("layout of guide.toml", {"op": "pending_add", "name": "y", "amount_eur": "5"})  # fmt: skip
        self.refused("layout of guide.toml", {"op": "pending_remove", "index": 0, "name": "x"})  # fmt: skip
        self.write("rules.toml", 'rules = [{ match = "zzz", account = "expenses:z" }]')
        self.refused("layout of rules.toml", self.category(1))

    def test_a_header_inside_a_string_is_not_edited(self):
        trap = 'note = """\n[keep]\neur = 1\n"""\n'
        guide = GUIDE.replace('state = "decided"\n', 'state = "decided"\n' + trap)  # fmt: skip
        self.write("guide.toml", guide)
        self.apply({"op": "rules", "keep_eur": "7"})
        self.assertEqual(self.read("guide.toml"), guide.replace("eur = 1000\n", "eur = 7\n"))  # fmt: skip
        self.write("guide.toml", 'limit_pct = 9\n[[positions]]\nname = "A"\ncompany = "A"\nisin = "X"\n[[positions.steps]]\nwhen = "above"\nprice_eur = 5\nstate = "done"\n' + trap + "[keep]\neur = 3\naccount = 'a'\n")  # fmt: skip
        before = self.read("guide.toml")
        with self.assertRaisesRegex(ValueError, "layout"):
            self.apply({"op": "rules", "keep_eur": "8"})
        self.assertEqual(self.read("guide.toml"), before)

    def test_windows_line_ends_and_a_missing_last_newline_survive(self):
        self.write("guide.toml", 'limit_pct = 5\r\n[keep]\r\naccount = "a"\r\neur = 3')
        self.apply({"op": "rules", "keep_eur": "4"}, {"op": "pending_add", "name": "x", "amount_eur": "1"})  # fmt: skip
        self.assertEqual(self.read("guide.toml"), 'limit_pct = 5\r\n[keep]\r\naccount = "a"\r\neur = 4\r\n\r\n[[pending]]\r\nname = "x"\r\neur = 1\r\n')  # fmt: skip

    def test_an_equal_value_changes_nothing(self):
        result = self.apply({"op": "rules", "keep_eur": "1000.00"}, self.category(3, scope="one"))  # fmt: skip
        self.assertEqual(result, {"change_id": None, "changed_rows": 0, "added_rules": 0})  # fmt: skip
        self.assertEqual(self.cli("history", "--json"), {"changes": []})


if __name__ == "__main__":
    unittest.main()

    # --- Classes and target weights ---

    def test_an_instrument_is_added_changed_and_undone(self):
        isin = "XX0000000001"
        before = self.files()
        first = self.apply({"op": "instrument", "isin": isin, "class": "Real Estate"})
        added = '\n[[instruments]]\nisin = "XX0000000001"\nclass = "real estate"\n'
        self.assertEqual(self.read("accounts.toml"), ACCOUNTS + added)
        second = self.apply({"op": "instrument", "isin": isin, "ter_pct": "0.20", "currency": "USD", "sector": "Banks", "region": "Singapore"})  # fmt: skip
        self.assertEqual(
            tomllib.loads(self.read("accounts.toml"))["instruments"],
            [
                {
                    "isin": isin,
                    "class": "real estate",
                    "ter_pct": 0.2,
                    "currency": "USD",
                    "sector": "banks",
                    "region": "singapore",
                }
            ],  # fmt: skip
        )
        self.cli("undo", second["change_id"])
        self.cli("undo", first["change_id"])
        self.assertEqual(self.files(), before)

    def test_target_weights_keep_the_rest_of_the_policy(self):
        policy = "cash_reserve = 100   # now\n\n[targets]\n# mine\nEquity = 70   # world\nbonds = 30\n\n[savings_plan]\nEquity = 50\n"
        self.write("policy.toml", policy)
        split = {"equity": "60", "real estate": "40"}
        self.apply({"op": "targets", "targets": split})
        self.assertEqual(
            self.read("policy.toml"),
            policy.replace("70 ", "60 ").replace("bonds = 30", '"real estate" = 40'),
        )
        self.apply({"op": "targets", "targets": {"equity": "100"}})
        self.assertEqual(
            tomllib.loads(self.read("policy.toml"))["targets"], {"Equity": 100}
        )

    def test_bad_classes_and_weights_are_refused(self):
        for message, op in [
            ("capital letters", {"op": "instrument", "isin": "xx1", "class": "a"}),
            ("at least one value", {"op": "instrument", "isin": "XX1"}),
            ("must name a class", {"op": "instrument", "isin": "XX1", "class": "unclassified"}),
            ("from 0 to 100", {"op": "instrument", "isin": "XX1", "ter_pct": "-1"}),
            ("code such as", {"op": "instrument", "isin": "XX1", "currency": "eur"}),
            ("leave it out", {"op": "instrument", "isin": "XX1", "sector": "unknown"}),
            ("add up to 100", {"op": "targets", "targets": {"equity": "99"}}),
            ("nonnegative", {"op": "targets", "targets": {"a": "101", "b": "-1"}}),
            ("appears twice", {"op": "targets", "targets": {"A": "50", "a": "50"}}),
            ("map each class", {"op": "targets", "targets": []}),
        ]:  # fmt: skip
            with self.subTest(message):
                self.refused(message, op)
