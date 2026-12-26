"""Synthetic checks for `finance overview`. No live accounts."""

import io
from contextlib import redirect_stdout

import finance as f
from test_integrity import BANK, CARD, TemporaryLedger, cli

AS_OF = "2026-12-18"


class Overview(TemporaryLedger):
    def write(self, *rows):
        self.ledger.mkdir()
        lines = ["date,description,account,amount,currency,category,source_id"]
        lines += [
            f"{d},{desc},{acct},{amt},EUR,{cat},id-{i}"
            for i, (d, desc, acct, amt, cat) in enumerate(rows)
        ]
        (self.ledger / "2026.csv").write_text("\n".join(lines) + "\n", encoding="utf-8")

    def overview(self, *args):
        rc, data = cli("overview", "--ledger-dir", self.ledger, "--to", AS_OF, *args)
        self.assertEqual(rc, 0)
        return data

    def test_stale_account_gets_flag_and_import_action(self):
        self.write(
            ("2026-12-10", "Pay", BANK, "1000.00", "income:salary"),
            ("2026-08-20", "Cafe", CARD, "-10.00", "expenses:food:dining"),
        )
        data = self.overview()
        fresh = {a["account"]: a for a in data["freshness"]}
        self.assertFalse(fresh[BANK]["stale"])
        self.assertTrue(fresh[CARD]["stale"])
        self.assertEqual(fresh[CARD]["days_since"], 120)
        imports = [a for a in data["next_actions"] if a["kind"] == "import"]
        self.assertEqual([a["account"] for a in imports], [CARD])
        self.assertIn(
            "--period-start 2026-08-21 --period-end 2026-11-30", imports[0]["text"]
        )

    def test_closed_account_keeps_its_cash_flow_only(self):
        charges = [
            (day, "Club", CARD, "-10.00", "expenses:sport")
            for day in ("2026-09-20", "2026-10-20", "2026-11-20")
        ]
        self.write(("2026-12-10", "Pay", BANK, "9.00", "income:salary"), *charges)
        before = self.overview()
        self.assertEqual([c["account"] for c in before["upcoming"]], [CARD])

        accounts = self.ledger / "accounts.toml"
        accounts.write_text(f'closed_ledger_accounts = ["{CARD.upper()}"]')
        data = self.overview()
        self.assertEqual([a["account"] for a in data["freshness"]], [BANK])
        self.assertEqual(data["upcoming"], [])
        self.assertEqual(data["cash_flow"], before["cash_flow"])
        self.assertEqual(data["categories"], before["categories"])

        accounts.rename(self.root / "other.toml")
        self.assertEqual(self.overview(), before)
        other = self.overview("--accounts", self.root / "other.toml")
        self.assertEqual(other, data)

    def test_stale_closed_account_gets_no_import_action(self):
        self.write(
            ("2026-12-10", "Pay", BANK, "1000.00", "income:salary"),
            *(
                (day, "Club", CARD, "-10.00", "expenses:sport")
                for day in ("2026-05-20", "2026-06-20", "2026-07-20")
            ),
        )
        self.assertEqual(self.overview()["stale_recurring_series"], 1)
        (self.ledger / "accounts.toml").write_text(
            f'closed_ledger_accounts = ["{CARD}"]'
        )
        data = self.overview()
        self.assertEqual(data["stale_recurring_series"], 0)
        self.assertNotIn("import", [a["kind"] for a in data["next_actions"]])

    def test_window_compares_top_level_categories_with_previous_window(self):
        self.write(
            ("2026-08-05", "Shop", BANK, "-60.00", "expenses:food:groceries"),
            ("2026-09-05", "Shop", BANK, "-40.00", "expenses:food:groceries"),
            ("2026-10-05", "Shop", BANK, "-90.00", "expenses:food:groceries"),
            ("2026-11-05", "Diner", BANK, "-60.00", "expenses:food:dining"),
            ("2026-11-06", "Train", BANK, "-50.00", "expenses:travel"),
            ("2026-11-07", "Card bill", BANK, "-500.00", "transfers:card-repayment"),
            ("2026-12-01", "Shop", BANK, "-999.00", "expenses:food:groceries"),
        )
        data = self.overview("--months", "2")
        self.assertEqual(
            data["window"], {"from": "2026-10-01", "to": "2026-11-30", "months": 2}
        )
        self.assertEqual(
            data["previous_window"], {"from": "2026-08-01", "to": "2026-09-30"}
        )
        cats = {c["category"]: c for c in data["categories"]}
        self.assertEqual(set(cats), {"food", "travel"})
        self.assertEqual(cats["food"]["total"], "150.00")
        self.assertEqual(cats["food"]["monthly_avg"], "75.00")
        self.assertEqual(cats["food"]["previous_total"], "100.00")
        self.assertEqual(cats["food"]["change_pct"], "50.0")
        self.assertEqual(cats["food"]["share_pct"], "75.0")
        self.assertIsNone(cats["travel"]["change_pct"])
        self.assertEqual(data["cash_flow"]["totals"]["spending"], "200.00")

    def test_savings_rate_without_statements_is_marked_unverified(self):
        self.write(
            ("2026-10-01", "Pay", BANK, "1000.00", "income:salary"),
            ("2026-10-02", "Rent", BANK, "-700.00", "expenses:housing"),
            ("2026-11-01", "Pay", BANK, "1000.00", "income:salary"),
            ("2026-11-02", "Rent", BANK, "-700.00", "expenses:housing"),
        )
        data = self.overview("--months", "2")
        totals = data["cash_flow"]["totals"]
        self.assertEqual(data["basis"], "observed_rows_only")
        self.assertEqual(totals["savings_rate_pct"], "30.0")
        self.assertFalse(totals["savings_rate_verified"])
        self.assertTrue(
            all(not m["statement_checked"] for m in data["cash_flow"]["months"])
        )
        self.assertIn("statements", [a["kind"] for a in data["next_actions"]])

        out = io.StringIO()
        with redirect_stdout(out):
            f.main(
                [
                    "overview",
                    "--ledger-dir",
                    str(self.ledger),
                    "--to",
                    AS_OF,
                    "--months",
                    "2",
                ]
            )
        text = out.getvalue()
        self.assertIn("30.0% unverified", text)
        self.assertNotIn("\033[", text)

    def test_missing_salary_month_withholds_rate_and_counts_empty_months(self):
        self.write(
            ("2026-11-01", "Pay", BANK, "1000.00", "income:salary"),
            ("2026-10-02", "Rent", BANK, "-700.00", "expenses:housing"),
        )
        flow = self.overview("--months", "3")["cash_flow"]
        self.assertIsNone(flow["totals"]["savings_rate_pct"])
        self.assertEqual(flow["months_without_rows"], 1)
        self.assertEqual(
            [m["month"] for m in flow["months"]], ["2026-09", "2026-10", "2026-11"]
        )

    def test_last_month_compares_spending_with_the_month_before(self):
        self.write(
            ("2026-10-02", "Rent", BANK, "-400.00", "expenses:housing"),
            ("2026-11-02", "Rent", BANK, "-500.00", "expenses:housing"),
        )
        for months in ("1", "3"):
            last = self.overview("--months", months)["last_month"]
            self.assertEqual(
                last,
                {
                    "month": "2026-11",
                    "spending": "500.00",
                    "previous_spending": "400.00",
                    "change_pct": "25.0",
                    "statement_checked": False,
                },
            )

    def test_next_actions_split_title_and_runnable_command(self):
        self.write(
            ("2026-12-10", "Pay", BANK, "1000.00", "income:salary"),
            ("2026-08-20", "Cafe", CARD, "-10.00", "expenses:food:dining"),
        )
        actions = self.overview()["next_actions"]
        first = actions[0]
        self.assertEqual(first["kind"], "import")
        self.assertEqual(first["title"], f"Import {CARD} from 2026-08-21 to 2026-11-30")
        self.assertTrue(first["command"].startswith("./finance/finance ledger-import "))
        for action in actions:
            self.assertTrue(action["text"].startswith(action["title"] + ": "))
            self.assertIn(action["command"], action["text"])
