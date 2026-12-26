"""Synthetic checks for the Scalable broker CSV import. No real exports."""

from dataclasses import replace
from datetime import date
from decimal import Decimal as D

from importers import BankRow, detect_bank_source, parse_scalable_csv
from ledger_import import reconcile_rows_against_ledger
from rules import RulesConfig
from cash_checks import TRANSFER_WINDOW_DAYS, unmatched_transfers
from test_integrity import BANK, TemporaryLedger

HEADER = "date;time;status;reference;description;assetType;type;isin;shares;price;amount;fee;tax;currency"
ROWS = [
    '2026-03-02;10:00:00;Executed;"SC-DEP";"Deposit";Cash;Deposit;;;;1.000,00;0,00;;EUR',
    '2026-03-03;09:00:00;Executed;"SC-BUY";"World ETF";Security;Buy;XX0000000001;2;11,198;-22,396;-0,99;0,00;EUR',
    '2026-03-04;09:00:00;Cancelled;"SC-CXL";"World ETF";Security;Buy;XX0000000001;0;0,00;0,00;0,00;0,00;EUR',
    '2026-03-05;09:00:00;Open;"SC-OPEN";"World ETF";Security;Buy;XX0000000001;1;11,00;-11,00;0,00;0,00;EUR',
    '2026-03-06;08:00:00;Executed;"SC-DIV";"World ETF";Security;Distribution;XX0000000001;0;0;15,50;0;-2,33;EUR',
    '2026-03-07;08:00:00;Executed;"SC-SPLIT";"World ETF";Security;Corporate action;XX0000000001;2;0;0,00;0,00;0,00;EUR',
    '2026-03-20;12:00:00;Executed;"SC-WD";"Withdrawal";Cash;Withdrawal;;;;-100,00;0,00;;EUR',
    '2026-03-31;23:59:00;Executed;"SC-INT";"Interest";Cash;Interest;;;;1,20;0;0;EUR',
]
CSV = "\n".join([HEADER, *ROWS]) + "\n"
ACCOUNT = "assets:broker:scalable:cash"
PERIOD = ("--period-start", "2026-03-01", "--period-end", "2026-03-31")


class ScalableImport(TemporaryLedger):
    def test_posts_executed_cash_and_counts_each_skip(self):
        self.assertEqual(detect_bank_source(CSV), "scalable")
        rc, report = self.run_import(
            CSV, "--opening-balance", "0", "--closing-balance", "890.98", *PERIOD
        )
        self.assertEqual(rc, 0)
        self.assertEqual(report["account"], ACCOUNT)
        self.assertEqual(
            report["skipped"], {"cancelled": 1, "pending": 1, "no_cash": 1}
        )
        got = {
            t["external_id"]: (t["amount"], t["category"])
            for t in report["transactions"]
        }
        self.assertEqual(
            got,
            {
                "SC-DEP": ("1000.00", "transfers:bank"),
                "SC-BUY": ("-23.39", "transfers:investment"),
                "SC-DIV": ("13.17", "income:investments:dividends"),
                "SC-WD": ("-100.00", "transfers:bank"),
                "SC-INT": ("1.20", "income:interest"),
            },
        )
        self.assertTrue(report["balance_check"]["matched"])

    def test_apply_then_replay_adds_nothing(self):
        args = (
            "--opening-balance",
            "0",
            "--closing-balance",
            "890.98",
            *PERIOD,
            "--apply",
        )
        rc, report = self.run_import(CSV, *args)
        self.assertEqual((rc, report["new_count"], report["applied"]), (0, 5, True))
        rc, report = self.run_import(CSV, *args)
        self.assertEqual(
            (rc, report["new_count"], report["duplicate_source_id_count"]), (0, 0, 5)
        )

    def test_wrong_sign_convention_fails_the_balance_check(self):
        rc, report = self.run_import(
            CSV,
            "--opening-balance",
            "0",
            "--closing-balance",
            "892.96",
            *PERIOD,
            "--apply",
        )
        self.assertEqual((rc, report["applied"]), (2, False))

    def test_apply_requires_balances_even_outside_the_vault(self):
        rc, report = self.run_import(CSV, *PERIOD, "--apply")
        self.assertEqual((rc, report["applied"]), (2, False))
        self.assertFalse(self.ledger.exists() and any(self.ledger.iterdir()))

    def test_refuses_rows_it_cannot_post_safely(self):
        bad = {
            "negative deposit": ROWS[0]
            .replace("SC-DEP", "SC-X")
            .replace("1.000,00", "-1.000,00"),
            "positive buy": ROWS[1]
            .replace("SC-BUY", "SC-X")
            .replace("-22,396;-0,99", "22,396;0,00"),
            "unknown type with cash": ROWS[6].replace("Withdrawal;;", "Mystery;;"),
            "unknown status": ROWS[6].replace("Executed", "Partially executed"),
            "repeated reference": ROWS[4].replace("SC-DIV", "SC-DEP"),
            "English number": ROWS[6].replace("-100,00", "-1,000.00"),
            "missing amount": ROWS[6].replace("-100,00", ""),
            "short row": ROWS[6].rsplit(";", 1)[0],
        }
        good = parse_scalable_csv("\n".join([HEADER, ROWS[0], ROWS[1], ROWS[6]]))
        self.assertEqual(len(good), 3)
        for name, row in bad.items():
            with self.subTest(name), self.assertRaises(ValueError):
                parse_scalable_csv("\n".join([HEADER, ROWS[0], ROWS[1], row]))

    def test_deposit_pairs_with_the_bank_leg_in_either_order(self):
        ing = BankRow(
            5,
            date(2026, 3, 1),
            "Scalable Capital GmbH",
            "Scalable Capital GmbH · Depot · Überweisung",
            D("-1000.00"),
            "EUR",
            tx_type="Überweisung",
            source_format="ing",
        )
        deposit = parse_scalable_csv("\n".join([HEADER, ROWS[0]]))[0]
        config = RulesConfig(
            default_expense="expenses:uncategorized",
            default_income="income:uncategorized",
        )

        lone = reconcile_rows_against_ledger([ing], BANK, [], config)[0]
        self.assertEqual(
            (lone.ledger_row.category, lone.transfer_match), ("transfers:bank", None)
        )
        broker = reconcile_rows_against_ledger(
            [deposit], ACCOUNT, [lone.ledger_row], config
        )[0]
        self.assertEqual(
            (broker.ledger_row.category, broker.transfer_match),
            (BANK, lone.ledger_row.source_id),
        )
        self.assertEqual(
            unmatched_transfers(
                [lone.ledger_row, broker.ledger_row], TRANSFER_WINDOW_DAYS
            ),
            [],
        )

        first = reconcile_rows_against_ledger([deposit], ACCOUNT, [], config)[0]
        bank = reconcile_rows_against_ledger([ing], BANK, [first.ledger_row], config)[0]
        self.assertEqual(bank.ledger_row.category, ACCOUNT)
        self.assertEqual(
            unmatched_transfers(
                [first.ledger_row, bank.ledger_row], TRANSFER_WINDOW_DAYS
            ),
            [],
        )

        other_payee = replace(ing, payee="Example GmbH")
        unrelated = reconcile_rows_against_ledger(
            [other_payee], BANK, [first.ledger_row], config
        )[0]
        self.assertIsNone(unrelated.transfer_match)
