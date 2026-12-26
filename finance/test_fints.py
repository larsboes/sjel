"""Offline tests for fints_fetch: no network, no keychain, no fints package."""

from __future__ import annotations

import tempfile
import unittest
from datetime import date
from decimal import Decimal
from pathlib import Path
from types import SimpleNamespace

from importers import parse_bank_export
import fints_fetch as ff


def mt940_txn(
    entry: date,
    amount: str,
    payee: str = "",
    purpose: str = "",
    posting_text: str = "",
    value=None,
):
    return SimpleNamespace(
        data={
            "date": value or entry,
            "entry_date": entry,
            "amount": SimpleNamespace(amount=Decimal(amount), currency="EUR"),
            "applicant_name": payee,
            "purpose": purpose,
            "posting_text": posting_text,
        }
    )


def with_closing(transactions, amount: str, on: date):
    closing = SimpleNamespace(
        amount=SimpleNamespace(amount=Decimal(amount), currency="EUR"), date=on
    )
    collection = SimpleNamespace(data={"final_closing_balance": closing})
    for txn in transactions:
        txn.transactions = collection
    return transactions


class TransactionRowTests(unittest.TestCase):
    def test_mt940_row_uses_booking_date_and_signed_amount(self):
        row = ff.transaction_row(
            mt940_txn(
                date(2026, 11, 2),
                "-42.5",
                "REWE  Markt GmbH",
                "Einkauf\nREWE",
                value=date(2026, 11, 1),
            ).data
        )
        self.assertEqual(
            row,
            {
                "date": "2026-11-02",
                "payee": "REWE Markt GmbH",
                "description": "Einkauf REWE",
                "amount": "-42.50",
                "currency": "EUR",
            },
        )

    def test_camt_row_and_posting_text_fallback(self):
        data = {
            "date": date(2026, 11, 3),
            "entry_date": None,
            "amount": SimpleNamespace(amount=Decimal("1000"), currency="eur"),
            "applicant_name": None,
            "purpose": None,
            "posting_text": "Gutschrift",
        }
        row = ff.transaction_row(data)
        self.assertEqual(
            (
                row["date"],
                row["payee"],
                row["description"],
                row["amount"],
                row["currency"],
            ),
            ("2026-11-03", "", "Gutschrift", "1000.00", "EUR"),
        )

    def test_rows_sorted_by_date_keep_bank_order_within_day(self):
        rows = ff.transactions_to_rows(
            [
                mt940_txn(date(2026, 11, 3), "1", purpose="b"),
                mt940_txn(date(2026, 11, 2), "2", purpose="a"),
                mt940_txn(date(2026, 11, 3), "3", purpose="c"),
            ]
        )
        self.assertEqual([r["description"] for r in rows], ["a", "b", "c"])

    def test_missing_amount_is_rejected(self):
        with self.assertRaises(ValueError):
            ff.transaction_row({"entry_date": date(2026, 11, 2)})


class BalanceTests(unittest.TestCase):
    start, end, today = date(2026, 11, 1), date(2026, 11, 30), date(2026, 12, 18)

    def rows(self):
        return ff.transactions_to_rows(
            [
                mt940_txn(date(2026, 11, 2), "-42.50"),
                mt940_txn(date(2026, 11, 3), "1000.00"),
            ]
        )

    def test_statement_closing_from_last_62f(self):
        txns = with_closing(
            [mt940_txn(date(2026, 11, 2), "-42.50")], "1057.50", date(2026, 11, 30)
        )
        self.assertEqual(
            ff.statement_closing(txns), (Decimal("1057.50"), date(2026, 11, 30), "EUR")
        )
        self.assertIsNone(ff.statement_closing([]))
        self.assertIsNone(ff.statement_closing([mt940_txn(date(2026, 11, 2), "1")]))

    def test_opening_is_closing_minus_movements(self):
        result = ff.period_balances(
            self.rows(),
            self.start,
            self.end,
            self.today,
            (Decimal("1057.50"), self.end, "EUR"),
            None,
        )
        self.assertEqual(result["opening_balance"], "100.00")
        self.assertEqual(result["closing_balance"], "1057.50")
        self.assertEqual(result["movement"], "957.50")
        self.assertEqual(result["row_count"], 2)

    def test_current_balance_used_only_when_period_reaches_today(self):
        current = (Decimal("1057.50"), self.today, "EUR")
        past = ff.period_balances(
            self.rows(), self.start, self.end, self.today, None, current
        )
        self.assertIsNone(past["closing_balance"])
        self.assertIsNone(past["opening_balance"])
        live = ff.period_balances(
            self.rows(), self.start, self.today, self.today, None, current
        )
        self.assertEqual(
            (live["opening_balance"], live["closing_balance"]), ("100.00", "1057.50")
        )

    def test_statement_and_current_disagreement_is_reported(self):
        result = ff.period_balances(
            self.rows(),
            self.start,
            self.today,
            self.today,
            (Decimal("1057.50"), self.today, "EUR"),
            (Decimal("1000.00"), self.today, "EUR"),
        )
        self.assertEqual(result["checks"][0]["agrees"], False)
        self.assertEqual(result["closing_balance"], "1057.50")

    def test_mixed_currencies_are_rejected(self):
        rows = self.rows()
        rows[0]["currency"] = "USD"
        with self.assertRaises(ValueError):
            ff.period_balances(
                rows,
                self.start,
                self.end,
                self.today,
                (Decimal("1"), self.end, "EUR"),
                None,
            )


class PeriodTests(unittest.TestCase):
    today = date(2026, 12, 18)

    def test_valid_period(self):
        ff.check_period(date(2026, 9, 19), self.today, self.today, 90)

    def test_rejects_history_older_than_the_bank_serves(self):
        with self.assertRaisesRegex(ValueError, "--from 2026-09-19"):
            ff.check_period(date(2026, 8, 1), self.today, self.today, 90)

    def test_rejects_reversed_and_future_periods(self):
        with self.assertRaises(ValueError):
            ff.check_period(date(2026, 12, 2), date(2026, 12, 1), self.today, None)
        with self.assertRaises(ValueError):
            ff.check_period(date(2026, 12, 1), date(2026, 12, 19), self.today, None)

    def test_date_argument(self):
        self.assertEqual(ff.parse_iso_date("2026-08-01"), date(2026, 8, 1))
        with self.assertRaises(ff.argparse.ArgumentTypeError):
            ff.parse_iso_date("01.08.2026")


class KeychainTests(unittest.TestCase):
    def test_secret_command_reads_password_only_with_w(self):
        self.assertEqual(
            ff.keychain_secret_cmd("sjel-fints-ing", "me"),
            [
                "security",
                "find-generic-password",
                "-s",
                "sjel-fints-ing",
                "-a",
                "me",
                "-w",
            ],
        )
        self.assertNotIn("-w", ff.keychain_attrs_cmd("sjel-fints-ing"))
        self.assertNotIn("-g", ff.keychain_attrs_cmd("sjel-fints-ing"))
        self.assertEqual(ff.keychain_service("ing"), "sjel-fints-ing")

    def test_account_parsed_from_attributes(self):
        output = 'keychain: "x"\nattributes:\n    "acct"<blob>="max.muster"\n    "svce"<blob>="sjel-fints-ing"\n'
        self.assertEqual(ff.parse_keychain_account(output), "max.muster")
        self.assertIsNone(ff.parse_keychain_account('"acct"<blob>=<NULL>'))

    def test_failure_does_not_echo_output(self):
        def runner(cmd, **kwargs):
            return SimpleNamespace(returncode=44, stdout="SECRET", stderr="SECRET")

        with self.assertRaises(SystemExit) as ctx:
            ff.run_keychain(
                ["security", "find-generic-password", "-s", "svc", "-w"],
                "the PIN",
                runner,
            )
        self.assertNotIn("SECRET", str(ctx.exception))

    def test_success_strips_only_newline(self):
        def runner(cmd, **kwargs):
            return SimpleNamespace(returncode=0, stdout=" p w \n", stderr="")

        self.assertEqual(
            ff.run_keychain(["security", "-s", "svc"], "x", runner), " p w "
        )


class FakeNeedTAN:
    def __init__(self, decoupled: bool):
        self.decoupled = decoupled
        self.challenge = "Confirm"


class TanTests(unittest.TestCase):
    def test_decoupled_polls_until_confirmed(self):
        responses = [FakeNeedTAN(True), "done"]
        sent = []
        client = SimpleNamespace(
            send_tan=lambda r, tan: sent.append(tan) or responses.pop(0)
        )
        result = ff.resolve_tan(
            client,
            FakeNeedTAN(True),
            FakeNeedTAN,
            ask=lambda _: "",
            say=lambda _: None,
            sleep=lambda _: None,
        )
        self.assertEqual(result, "done")
        self.assertEqual(sent, ["", ""])

    def test_decoupled_gives_up(self):
        client = SimpleNamespace(send_tan=lambda r, tan: FakeNeedTAN(True))
        with self.assertRaises(SystemExit):
            ff.resolve_tan(
                client,
                FakeNeedTAN(True),
                FakeNeedTAN,
                ask=lambda _: "",
                say=lambda _: None,
                sleep=lambda _: None,
                max_polls=3,
            )

    def test_text_tan_from_stdin(self):
        sent = []
        client = SimpleNamespace(
            send_tan=lambda r, tan: sent.append(tan) or ["accounts"]
        )
        result = ff.resolve_tan(
            client,
            FakeNeedTAN(False),
            FakeNeedTAN,
            ask=lambda _: " 123456 \n",
            say=lambda _: None,
        )
        self.assertEqual((result, sent), (["accounts"], ["123456"]))

    def test_no_challenge_passes_through(self):
        self.assertEqual(ff.resolve_tan(None, ["a"], FakeNeedTAN), ["a"])


class OutputTests(unittest.TestCase):
    def test_csv_reads_back_through_generic_importer(self):
        rows = ff.transactions_to_rows(
            [
                mt940_txn(
                    date(2026, 11, 2),
                    "-1234.50",
                    "REWE Markt GmbH",
                    "Einkauf; Karte, 1",
                ),
                mt940_txn(
                    date(2026, 11, 3), "3450.00", "ACME GmbH", 'Gehalt "November"'
                ),
            ]
        )
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "out.csv"
            ff.write_csv(path, rows)
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            parsed, source = parse_bank_export(path, source="generic")
        self.assertEqual(source, "generic")
        self.assertEqual(
            [
                (r.txn_date, r.payee, r.description, r.amount, r.currency)
                for r in parsed
            ],
            [
                (
                    date(2026, 11, 2),
                    "REWE Markt GmbH",
                    "Einkauf; Karte, 1",
                    Decimal("-1234.50"),
                    "EUR",
                ),
                (
                    date(2026, 11, 3),
                    "ACME GmbH",
                    'Gehalt "November"',
                    Decimal("3450.00"),
                    "EUR",
                ),
            ],
        )

    def test_out_dir_inside_repo_is_rejected(self):
        with self.assertRaises(ValueError):
            ff.check_out_dir(ff.REPO_ROOT / "finance" / "out")

    def test_follow_up_command(self):
        balances = {
            "period_start": "2026-11-01",
            "period_end": "2026-11-30",
            "opening_balance": "100.00",
            "closing_balance": "1057.50",
        }
        command = ff.ledger_import_command(
            Path("/tmp/my dir/x.csv"), "assets:bank:ing", balances
        )
        self.assertIn("'/tmp/my dir/x.csv'", command)
        for part in (
            "--source generic",
            "--account assets:bank:ing",
            "--opening-balance 100.00",
            "--closing-balance 1057.50",
            "--period-end 2026-11-30",
        ):
            self.assertIn(part, command)
        balances["opening_balance"] = balances["closing_balance"] = None
        self.assertNotIn(
            "--opening-balance",
            ff.ledger_import_command(Path("/tmp/x.csv"), "a", balances),
        )

    def test_mask_iban(self):
        self.assertEqual(ff.mask_iban("DE02500105170137075030"), "DE02…5030")


if __name__ == "__main__":
    unittest.main()
