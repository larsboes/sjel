"""Amex cycle imports and the one-time Trade Republic history import. All data is synthetic."""

from __future__ import annotations

import io
import json
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from datetime import date
from decimal import Decimal as D
from pathlib import Path

import finance as f
from finance_io import detect_csv_delimiter, header_delimiter
from importers import detect_bank_source, parse_amex_csv, parse_trade_republic_csv
from ledger_import import ledger_continuity
from ledger_store import LedgerRow, load_vault_ledger
from rules import amex_category_hint, load_rules_config, RulesConfig

CARD = "liabilities:card:amex"
TR_ACCOUNT = "assets:broker:trade-republic:cash"
OLD_HEADER = "Datum,Beschreibung,Betrag,Weitere Details,Erscheint auf Ihrer Abrechnung als,Adresse,Stadt,PLZ,Land,Betreff"
NEW_HEADER = OLD_HEADER + ",Kategorie"


def amex(header: str, *rows: str) -> str:
    return "\n".join([header, *rows]) + "\n"


# Cycle A: 2026-08-20..2026-09-19. Cycle B: 2026-09-20..2026-10-19. Synthetic merchants and references.
CYCLE_A_ROWS = (
    '22/08/2026,SAMPLE CAFE,"12,50",,SAMPLE CAFE,"LINE ONE\nLINE TWO",,00000,GERMANY,\'REF-A1\'',
    "15/09/2026,SAMPLE SHOP,\"1.234,56\",,SAMPLE SHOP,,,,,'REF-A2'",
)
CYCLE_B_ROWS = (
    '21/09/2026,SAMPLE DINER,"20,00","multi\nline details",SAMPLE DINER,"STREET 1\nTOWN",'
    "\"TOWN\nDISTRICT\",00000,GERMANY,'REF-B1',Restaurant-Restaurant",
    "25/09/2026,SAMPLE MISC,\"5,00\",,SAMPLE MISC,,,,,'REF-B2',Miscellaneous-Other",
    "01/10/2026,ZAHLUNG/ÜBERWEISUNG ERHALTEN BESTEN DANK,\"-1.247,06\",,ZAHLUNG,,,,,'REF-B3',",
    "05/10/2026,SAMPLE GROCER,\"30,00\",,SAMPLE GROCER,,,,,'REF-B4',Merchandise & Supplies-Groceries",
)
CYCLE_A = amex(OLD_HEADER, *CYCLE_A_ROWS)
CYCLE_B = amex(NEW_HEADER, *CYCLE_B_ROWS)

TR_HEADER = (
    "datetime,date,account_type,category,type,asset_class,name,symbol,shares,price,amount,fee,tax,currency,"
    "original_amount,original_currency,fx_rate,description,transaction_id,counterparty_name,counterparty_iban,"
    "payment_reference,mcc_code"
)
# Account opened 2022. Corporate actions carry no cash. Retirement moves the rest out in 2026.
TR_HISTORY = (
    "\n".join(
        [
            TR_HEADER,
            "2022-04-15T10:00:00Z,2022-04-15,DEFAULT,CASH,CUSTOMER_INBOUND,,,,,,500.00,,,EUR,,,,In,tr-1,,,,",
            "2022-05-02T10:00:00Z,2022-05-02,DEFAULT,TRADING,BUY,ETF,Fund,TEST0001,1,100,-100.00,-1.00,,EUR,,,,,tr-2,,,,",
            "2023-06-01T10:00:00Z,2023-06-01,DEFAULT,CASH,INTEREST_PAYMENT,,,,,,3.20,,-0.80,EUR,,,,,tr-3,,,,",
            "2024-01-10T10:00:00Z,2024-01-10,DEFAULT,CORPORATE_ACTION,SPLIT,ETF,Fund,TEST0001,,,,,,EUR,,,,,tr-4,,,,",
            "2025-03-03T10:00:00Z,2025-03-03,DEFAULT,CASH,DISTRIBUTION,,Fund,TEST0001,,,2.00,,,EUR,,,,,tr-5,,,,",
            "2026-02-01T10:00:00Z,2026-02-01,DEFAULT,TRADING,SELL,ETF,Fund,TEST0001,1,120,120.00,-1.00,,EUR,,,,,tr-6,,,,",
        ]
    )
    + "\n"
)
TR_FINAL = (
    TR_HEADER
    + "\n"
    + (
        "2026-12-20T10:00:00Z,2026-12-20,DEFAULT,CASH,TRANSFER_INSTANT_OUTBOUND,,,,,,-522.40,,,EUR,,,,Out,tr-7,,,,\n"
    )
)


class LedgerCase(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.ledger = self.root / "Ledger"

    def run_import(self, body: str, *args: str) -> tuple[int, dict]:
        path = self.root / "export.csv"
        path.write_text(body, encoding="utf-8")
        out = io.StringIO()
        with redirect_stdout(out), redirect_stderr(io.StringIO()):
            rc = f.main(
                [
                    "ledger-import",
                    str(path),
                    "--ledger-dir",
                    str(self.ledger),
                    *args,
                    "--json",
                ]
            )
        return rc, json.loads(out.getvalue())


class AmexParsing(unittest.TestCase):
    def test_both_headers_multiline_fields_and_german_numbers(self) -> None:
        for body in (CYCLE_A, CYCLE_B):
            self.assertEqual(detect_bank_source(body), "amex")
        a = parse_amex_csv(CYCLE_A)
        self.assertEqual([r.amount for r in a], [D("-12.50"), D("-1234.56")])
        self.assertEqual([r.bank_category for r in a], ["", ""])
        b = parse_amex_csv(CYCLE_B)
        self.assertEqual(len(b), 4)
        self.assertEqual(b[0].bank_category, "Restaurant-Restaurant")
        self.assertEqual(b[2].tx_type, "card-repayment")
        self.assertEqual(b[2].amount, D("1247.06"))
        self.assertEqual(b[2].bank_category, "")
        self.assertEqual(
            [r.external_id for r in b], ["REF-B1", "REF-B2", "REF-B3", "REF-B4"]
        )

    def test_delimiter_comes_from_the_header_only(self) -> None:
        # Semicolons in quoted free text outscore the header's commas in a line sniffer.
        noisy = ";".join(["SAMPLE"] * 30)
        body = amex(
            OLD_HEADER,
            *(f'2{n}/08/2026,"{noisy}","1{n},00",,X,,,,,\'REF-{n}\'' for n in range(4)),
        )
        self.assertEqual(detect_csv_delimiter(body.splitlines()), ";")
        self.assertEqual(header_delimiter(OLD_HEADER), ",")
        rows = parse_amex_csv(body)
        self.assertEqual([r.amount for r in rows][:2], [D("-10.00"), D("-11.00")])
        # A tie keeps `,`.
        self.assertEqual(header_delimiter("a;b,c"), ",")

    def test_short_rows_and_fractional_cents_fail(self) -> None:
        for bad in (
            CYCLE_B.replace(",Miscellaneous-Other", ""),
            CYCLE_A.replace('"12,50"', '"12,505"'),
        ):
            with self.assertRaises(ValueError):
                parse_amex_csv(bad)


class AmexCategoryHints(LedgerCase):
    def test_hint_fills_only_rows_without_a_rule(self) -> None:
        rules = self.root / "rules.toml"
        rules.write_text(
            '[[rules]]\nmatch = "SAMPLE DINER"\naccount = "expenses:food:canteen"\n\n'
            '[amex_categories]\n"Merchandise & Supplies-Groceries" = "expenses:food:market"\n',
            encoding="utf-8",
        )
        rc, data = self.run_import(CYCLE_B, "--account", CARD, "--rules", str(rules))
        self.assertEqual(rc, 0)
        by_ref = {t["external_id"]: t for t in data["transactions"]}
        self.assertEqual(by_ref["REF-B1"]["category"], "expenses:food:canteen")
        self.assertFalse(by_ref["REF-B1"]["hinted"])
        self.assertEqual(by_ref["REF-B2"]["category"], "expenses:uncategorized")
        self.assertEqual(by_ref["REF-B4"]["category"], "expenses:food:market")
        self.assertTrue(by_ref["REF-B4"]["hinted"])
        self.assertEqual(by_ref["REF-B3"]["category"], "transfers:card-repayment")
        self.assertEqual(data["hinted_new_count"], 1)

    def test_default_table_group_fallback_and_disable(self) -> None:
        config = RulesConfig()
        self.assertEqual(
            amex_category_hint("Restaurant-Restaurant", config),
            "expenses:food:dining-out",
        )
        self.assertEqual(
            amex_category_hint("Travel-Unknown Sub", config), "expenses:travel"
        )
        self.assertEqual(amex_category_hint("Miscellaneous-Other", config), "")
        config.amex_categories = {"restaurant-restaurant": ""}
        self.assertEqual(amex_category_hint("Restaurant-Restaurant", config), "")

    def test_rules_loader_rejects_non_text_hints(self) -> None:
        rules = self.root / "rules.toml"
        rules.write_text("[amex_categories]\nTravel = 3\n", encoding="utf-8")
        with self.assertRaises(ValueError):
            load_rules_config(rules)


class AmexCycles(LedgerCase):
    def test_consecutive_cycles_with_statement_balances(self) -> None:
        # Statement A: "Saldo der Vorabrechnung" 0,00, "Neuer Saldo" 1.247,06 -> ledger 0.00 and -1247.06.
        rc, data = self.run_import(
            CYCLE_A,
            "--account",
            CARD,
            "--period-start",
            "2026-08-20",
            "--period-end",
            "2026-09-19",
            "--opening-balance",
            "0.00",
            "--closing-balance",
            "-1247.06",
            "--apply",
        )
        self.assertEqual(
            (rc, data["new_count"], data["continuity"]["status"]),
            (0, 2, "first import"),
        )
        rc, data = self.run_import(
            CYCLE_B,
            "--account",
            CARD,
            "--period-start",
            "2026-09-20",
            "--period-end",
            "2026-10-19",
            "--opening-balance",
            "-1247.06",
            "--closing-balance",
            "-55.00",
            "--apply",
        )
        self.assertEqual(rc, 0, data["errors"])
        self.assertEqual(data["continuity"]["status"], "continuous")
        self.assertTrue(data["balance_check"]["matched"])
        self.assertEqual(data["added_per_year"], {"2026": 4})

    def test_positive_debt_sign_blocks_apply(self) -> None:
        rc, data = self.run_import(
            CYCLE_A,
            "--account",
            CARD,
            "--period-start",
            "2026-08-20",
            "--period-end",
            "2026-09-19",
            "--opening-balance",
            "0.00",
            "--closing-balance",
            "1247.06",
            "--apply",
        )
        self.assertEqual(rc, 2)
        self.assertFalse(data["balance_check"]["matched"])
        self.assertFalse(self.ledger.exists())

    def test_overlap_deduplicates_by_betreff(self) -> None:
        self.run_import(CYCLE_A, "--account", CARD, "--apply")
        # One export spanning both cycles, in the newer layout.
        both = amex(NEW_HEADER, *(row + "," for row in CYCLE_A_ROWS), *CYCLE_B_ROWS)
        rc, data = self.run_import(both, "--account", CARD)
        self.assertEqual(rc, 0, data["errors"])
        self.assertEqual((data["duplicate_source_id_count"], data["new_count"]), (2, 4))
        self.assertEqual(data["continuity"]["status"], "overlap")
        self.assertEqual(data["continuity"]["overlap"]["ledger_rows"], 2)

    def test_gap_is_reported_with_missing_dates(self) -> None:
        self.run_import(
            CYCLE_A.replace("15/09/2026", "25/08/2026"), "--account", CARD, "--apply"
        )
        rc, data = self.run_import(
            CYCLE_B,
            "--account",
            CARD,
            "--period-start",
            "2026-09-20",
            "--period-end",
            "2026-10-19",
        )
        self.assertEqual(rc, 0)
        self.assertEqual(data["continuity"]["gaps"], ["missing 2026-08-26..2026-09-19"])

    def test_gap_before_rows_already_in_the_ledger(self) -> None:
        later = LedgerRow(
            date(2026, 12, 1),
            "Later",
            CARD,
            D("-1"),
            "EUR",
            "expenses:uncategorized",
            "x",
        )
        result = ledger_continuity(
            [later], {CARD}, date(2026, 9, 20), date(2026, 10, 19)
        )
        self.assertEqual(result["gaps"], ["missing 2026-10-20..2026-11-30"])


class TradeRepublicHistory(LedgerCase):
    def test_multi_year_export_replay_and_closing_transfer(self) -> None:
        history = (
            "--account",
            TR_ACCOUNT,
            "--period-start",
            "2022-04-15",
            "--period-end",
            "2026-12-18",
            "--opening-balance",
            "0.00",
            "--closing-balance",
            "522.40",
        )
        rc, data = self.run_import(TR_HISTORY, *history, "--apply")
        self.assertEqual(rc, 0, data["errors"])
        self.assertEqual(data["total_rows"], 5)  # The zero-cash split is skipped.
        self.assertEqual(
            data["added_per_year"], {"2022": 2, "2023": 1, "2025": 1, "2026": 1}
        )
        cats = {t["external_id"]: t["category"] for t in data["transactions"]}
        self.assertEqual(cats["tr-1"], "transfers:bank")
        self.assertEqual(cats["tr-5"], "income:investments:dividends")

        rc, data = self.run_import(TR_HISTORY, *history, "--apply")
        self.assertEqual(
            (rc, data["new_count"], data["duplicate_source_id_count"]), (0, 0, 5)
        )

        rc, data = self.run_import(
            TR_FINAL,
            "--account",
            TR_ACCOUNT,
            "--period-start",
            "2026-12-19",
            "--period-end",
            "2026-12-31",
            "--opening-balance",
            "522.40",
            "--closing-balance",
            "0.00",
            "--apply",
        )
        self.assertEqual(rc, 0, data["errors"])
        self.assertEqual(data["transactions"][0]["category"], "transfers:bank")
        total = sum(
            r.amount for r in load_vault_ledger(self.ledger) if r.account == TR_ACCOUNT
        )
        self.assertEqual(total, D("0.00"))

    def test_corporate_action_with_cash_fails(self) -> None:
        bad = TR_HISTORY.replace(
            "SPLIT,ETF,Fund,TEST0001,,,,", "SPLIT,ETF,Fund,TEST0001,,,5.00,"
        )
        with self.assertRaises(ValueError):
            parse_trade_republic_csv(bad)


if __name__ == "__main__":
    unittest.main()
