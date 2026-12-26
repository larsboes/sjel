"""Comprehensive offline tests for finance CLI."""

from __future__ import annotations

import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from decimal import Decimal
from pathlib import Path

import finance as fin
from finance_io import parse_date_str, parse_decimal_amount, parse_money_with_currency
from importers import detect_bank_source, parse_amex_csv, parse_ing_csv
from ledger_store import load_vault_ledger

GERMAN_CSV = """\ufeffBuchungstag;Begünstigter;Verwendungszweck;Betrag;Währung
15.11.2026;REWE Markt GmbH;Kartenzahlung Einkauf;-42,50;EUR
16.11.2026;ACME GmbH;Gehalt November;3.450,00;EUR
17.11.2026;Deutsche Bahn AG;ICE Ticket Berlin;-1.234,56;EUR
18.11.2026;Mystery Shop;Unbekannte Buchung;-19,99;EUR
"""

ENGLISH_QUOTED_CSV = """Date,Payee,Description,Amount,Currency
2026-11-15,Whole Foods,Weekly groceries,-85.40,USD
2026-11-16,Client Corp,Invoice #42,"1,250.00",USD
"""

CUSTOM_CSV = """Booked;Vendor;Notes;Total
2026-11-20;Coffee Roasters;Espresso beans;-18,50 €
"""

RULES_TOML = """default_account = "Assets:Bank:Giro"
default_expense = "Expenses:Uncategorized"
default_income = "Income:Uncategorized"
currency = "EUR"

[[rules]]
name = "groceries"
match = "REWE|EDEKA|Whole Foods"
account = "Expenses:Food:Groceries"
tags = ["groceries"]

[[rules]]
name = "salary"
match = "ACME"
sign = "credit"
account = "Income:Salary"
payee = "ACME GmbH"

[[rules]]
name = "transit"
match = "Deutsche Bahn"
account = "Expenses:Travel:Transit"
"""

RULES_JSON = json.dumps(
    {
        "default_account": "Assets:Bank:USD",
        "currency": "USD",
        "rules": [
            {
                "name": "groceries",
                "match": "Whole Foods",
                "account": "Expenses:Food:Groceries",
            },
            {
                "name": "consulting",
                "match": "Client Corp",
                "sign": "credit",
                "account": "Income:Consulting",
            },
        ],
    }
)

EXISTING_JOURNAL = """2026-11-15 REWE Markt
    Expenses:Food:Groceries       42.50 EUR
    Assets:Bank:Giro             -42.50 EUR

2026-11-18 Deutsche Bahn AG
    Expenses:Travel:Transit     1234.56 EUR
    Assets:Bank:Giro
"""

SUBSCRIPTIONS_MD = """# Recurring Subscriptions

| Name | Category | Amount | Cadence | Previous | Status |
| --- | --- | --- | --- | --- | --- |
| Fastmail | Email | 60.00 EUR | annual | 60.00 EUR | active |
| Cloud Drive | Storage | 11,99 € | monthly | 9,99 € | active |
| StreamFlix | Media | 17.99 EUR | monthly | 14.99 EUR | active |
| Cancelled Tool | Tools | 9.00 EUR | monthly | - | cancelled |
"""

SUBSCRIPTIONS_JOURNAL = """2026-09-01 StreamFlix
    Expenses:Subscriptions:Media       14.99 EUR
    Assets:Bank:Giro                  -14.99 EUR

2026-10-01 StreamFlix
    Expenses:Subscriptions:Media       14.99 EUR
    Assets:Bank:Giro                  -14.99 EUR

2026-11-01 StreamFlix
    Expenses:Subscriptions:Media       17.99 EUR
    Assets:Bank:Giro                  -17.99 EUR

2026-09-05 Cloud Backup
    Expenses:Subscriptions:Storage      5.00 EUR
    Assets:Bank:Giro                   -5.00 EUR

2026-10-05 Cloud Backup
    Expenses:Subscriptions:Storage      5.00 EUR
    Assets:Bank:Giro                   -5.00 EUR

2026-11-05 Cloud Backup
    Expenses:Subscriptions:Storage      5.00 EUR
    Assets:Bank:Giro                   -5.00 EUR

2026-01-10 Domain Registrar  ; cadence:annual
    Expenses:Subscriptions:Infra       24.00 EUR
    Assets:Bank:Giro                  -24.00 EUR
"""


class NumberAndDateParsingTests(unittest.TestCase):
    def test_parse_german_and_english_decimals(self) -> None:
        self.assertEqual(parse_decimal_amount("1.234,56"), Decimal("1234.56"))
        self.assertEqual(parse_decimal_amount("-42,50"), Decimal("-42.50"))
        self.assertEqual(parse_decimal_amount("1,234.56"), Decimal("1234.56"))
        self.assertEqual(parse_decimal_amount("1234.56"), Decimal("1234.56"))
        self.assertEqual(parse_decimal_amount("(19.99)"), Decimal("-19.99"))
        self.assertEqual(parse_decimal_amount("1.234.567"), Decimal("1234567"))

    def test_parse_money_with_currency(self) -> None:
        self.assertEqual(
            parse_money_with_currency("-18,50 €"), (Decimal("-18.50"), "EUR")
        )
        self.assertEqual(
            parse_money_with_currency("$1,250.00"), (Decimal("1250.00"), "USD")
        )
        self.assertEqual(
            parse_money_with_currency("99.00 GBP"), (Decimal("99.00"), "GBP")
        )


class CsvReviewTests(unittest.TestCase):
    def _run_cli(self, argv: list[str]) -> tuple[int, str]:
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = fin.main(argv)
        return rc, buf.getvalue()

    def test_german_csv_toml_rules_duplicates_and_staging(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            csv_path = root / "bank.csv"
            rules_path = root / "rules.toml"
            journal_path = root / "main.journal"
            staging_path = root / "staged.journal"

            csv_path.write_text(GERMAN_CSV, encoding="utf-8")
            rules_path.write_text(RULES_TOML, encoding="utf-8")
            journal_path.write_text(EXISTING_JOURNAL, encoding="utf-8")

            rc, out = self._run_cli(
                [
                    "csv-review",
                    str(csv_path),
                    "--rules",
                    str(rules_path),
                    "--journal",
                    str(journal_path),
                    "--output",
                    str(staging_path),
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            data = json.loads(out)

            self.assertEqual(data["total_rows"], 4)
            # REWE (exact date+amount) and Deutsche Bahn (within 1 day + same amount) are duplicates
            self.assertEqual(data["duplicate_count"], 2)
            self.assertEqual(data["proposed_count"], 2)

            txns = data["transactions"]
            # Row 1: REWE -> groceries + duplicate
            self.assertEqual(txns[0]["counter_account"], "Expenses:Food:Groceries")
            self.assertIsNotNone(txns[0]["duplicate_of"])
            # Row 2: ACME -> salary, not duplicate
            self.assertEqual(txns[1]["counter_account"], "Income:Salary")
            self.assertEqual(txns[1]["amount"], "3450.00")
            self.assertIsNone(txns[1]["duplicate_of"])
            # Row 3: Deutsche Bahn -> transit + duplicate (1 day apart, elided posting inferred)
            self.assertEqual(txns[2]["counter_account"], "Expenses:Travel:Transit")
            self.assertEqual(txns[2]["amount"], "-1234.56")
            self.assertIsNotNone(txns[2]["duplicate_of"])
            # Row 4: Mystery Shop -> uncategorized
            self.assertEqual(txns[3]["counter_account"], "Expenses:Uncategorized")
            self.assertIsNone(txns[3]["duplicate_of"])

            # Main journal untouched, staging file has only the 2 non-duplicate entries
            self.assertEqual(journal_path.read_text(encoding="utf-8"), EXISTING_JOURNAL)
            staged = staging_path.read_text(encoding="utf-8")
            self.assertIn("ACME GmbH", staged)
            self.assertIn("Mystery Shop", staged)
            self.assertNotIn("REWE", staged)

    def test_english_csv_json_rules_and_custom_column_mapping(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            en_csv = root / "en.csv"
            rules_json = root / "rules.json"
            custom_csv = root / "custom.csv"

            en_csv.write_text(ENGLISH_QUOTED_CSV, encoding="utf-8")
            rules_json.write_text(RULES_JSON, encoding="utf-8")
            custom_csv.write_text(CUSTOM_CSV, encoding="utf-8")

            rc, out = self._run_cli(
                ["csv-review", str(en_csv), "--rules", str(rules_json), "--json"]
            )
            self.assertEqual(rc, 0)
            data = json.loads(out)
            self.assertEqual(data["total_rows"], 2)
            self.assertEqual(
                data["transactions"][0]["counter_account"], "Expenses:Food:Groceries"
            )
            self.assertEqual(data["transactions"][0]["currency"], "USD")
            self.assertEqual(
                data["transactions"][1]["counter_account"], "Income:Consulting"
            )
            self.assertEqual(data["transactions"][1]["amount"], "1250.00")

            # Custom columns via CLI flags
            rc, out = self._run_cli(
                [
                    "csv-review",
                    str(custom_csv),
                    "--date-col",
                    "Booked",
                    "--payee-col",
                    "Vendor",
                    "--desc-col",
                    "Notes",
                    "--amount-col",
                    "Total",
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            custom_data = json.loads(out)
            self.assertEqual(custom_data["total_rows"], 1)
            self.assertEqual(custom_data["transactions"][0]["payee"], "Coffee Roasters")
            self.assertEqual(custom_data["transactions"][0]["amount"], "-18.50")
            self.assertEqual(custom_data["transactions"][0]["currency"], "EUR")

    def test_refuses_to_overwrite_main_journal(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            csv_path = root / "bank.csv"
            journal_path = root / "main.journal"
            csv_path.write_text(GERMAN_CSV, encoding="utf-8")
            journal_path.write_text(EXISTING_JOURNAL, encoding="utf-8")

            rc = fin.main(
                [
                    "csv-review",
                    str(csv_path),
                    "--journal",
                    str(journal_path),
                    "--output",
                    str(journal_path),
                ]
            )
            self.assertEqual(rc, 2)
            self.assertEqual(journal_path.read_text(encoding="utf-8"), EXISTING_JOURNAL)


class SubscriptionsTests(unittest.TestCase):
    def _run_cli(self, argv: list[str]) -> tuple[int, str]:
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = fin.main(argv)
        return rc, buf.getvalue()

    def test_markdown_subscriptions_burn_and_price_hikes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            md_path = Path(tmp) / "subscriptions.md"
            md_path.write_text(SUBSCRIPTIONS_MD, encoding="utf-8")

            rc, out = self._run_cli(["subscriptions", str(md_path), "--json"])
            self.assertEqual(rc, 0)
            data = json.loads(out)

            # Cancelled tool excluded -> 3 active subscriptions
            self.assertEqual(len(data["subscriptions"]), 3)
            # Monthly burn: Fastmail (60/12=5.00) + Cloud Drive (11.99) + StreamFlix (17.99) = 34.98 EUR
            self.assertEqual(data["totals"]["EUR"]["monthly"], "34.98")
            self.assertEqual(data["totals"]["EUR"]["annual"], "419.76")
            self.assertEqual(data["by_category"]["EUR"]["Email"]["monthly"], "5.00")

            # Two price hikes: Cloud Drive (+2.00, +20.02%) and StreamFlix (+3.00, +20.01%)
            hikes = {h["name"]: h for h in data["price_hikes"]}
            self.assertEqual(set(hikes.keys()), {"Cloud Drive", "StreamFlix"})
            self.assertEqual(hikes["Cloud Drive"]["delta"], "2.00")
            self.assertEqual(hikes["StreamFlix"]["delta"], "3.00")

    def test_journal_subscriptions_burn_and_price_hikes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            j_path = Path(tmp) / "main.journal"
            j_path.write_text(SUBSCRIPTIONS_JOURNAL, encoding="utf-8")

            rc, out = self._run_cli(
                [
                    "subscriptions",
                    str(j_path),
                    "--account-prefix",
                    "Expenses:Subscriptions",
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            data = json.loads(out)

            subs = {s["name"]: s for s in data["subscriptions"]}
            self.assertEqual(
                set(subs.keys()), {"StreamFlix", "Cloud Backup", "Domain Registrar"}
            )
            self.assertEqual(subs["StreamFlix"]["cadence"], "monthly")
            self.assertEqual(subs["Domain Registrar"]["cadence"], "annual")
            self.assertEqual(subs["Domain Registrar"]["monthly_burn"], "2.00")

            # Total monthly: 17.99 + 5.00 + 2.00 = 24.99 EUR
            self.assertEqual(data["totals"]["EUR"]["monthly"], "24.99")
            self.assertEqual(data["totals"]["EUR"]["annual"], "299.88")

            # Only StreamFlix had a price hike (14.99 -> 17.99)
            self.assertEqual(len(data["price_hikes"]), 1)
            hike = data["price_hikes"][0]
            self.assertEqual(hike["name"], "StreamFlix")
            self.assertEqual(hike["previous_amount"], "14.99")
            self.assertEqual(hike["current_amount"], "17.99")
            self.assertEqual(hike["delta"], "3.00")


AMEX_CSV = """Datum,Beschreibung,Betrag,Weitere Details,Erscheint auf Ihrer Abrechnung als,Adresse,Stadt,PLZ,Land,Betreff
03/08/2026,REWE ERIK BEISPIEL      JENA,"54,14",,REWE ERIK BEISPIEL      JENA,"STRASSE 1
JENA",,07743,GERMANY,'TEST-REFERENCE-1'
02/08/2026,ZAHLUNG/ÜBERWEISUNG ERHALTEN BESTEN DANK,"-764,94",,ZAHLUNG/ÜBERWEISUNG ERHALTEN BESTEN DANK,,,,,'TEST-REFERENCE-2'
01/08/2026,AMAZON REFUND,"-19,99",,AMAZON REFUND,,,,,'TEST-REFERENCE-3'
"""

ING_CSV = """Umsatzanzeige;Datei erstellt am: 12.12.2026 10:00
IBAN;DE00500105170000000000
Kontoname;Girokonto
Saldo;2.500,00;EUR

Buchung;Wertstellungsdatum;Auftraggeber/Empfänger;Buchungstext;Verwendungszweck;Saldo;Währung;Betrag;Währung
03.08.2026;03.08.2026;AMERICAN EXPRESS EUROPE S.A.;Lastschrift;Abrechnung August;2.500,00;EUR;-764,94;EUR
01.08.2026;01.08.2026;ACME GMBH;Gehalt/Rente;Lohn/Gehalt 202608;3.264,94;EUR;3.100,00;EUR
"""

TRADE_REPUBLIC_CSV = """Datum;Typ;Beschreibung;ISIN;Betrag;Währung
2026-08-05;Sparplan;MSCI World ETF;IE00B4L5Y983;-250,00;EUR
2026-08-01;Zinsen;Zinszahlung August;;16,26;EUR
2026-08-02;Kartentransaktion;REWE Markt;;-12,40;EUR
"""


class BankAdaptersAndLedgerImportTests(unittest.TestCase):
    def _run_cli(self, argv: list[str]) -> tuple[int, str]:
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = fin.main(argv)
        return rc, buf.getvalue()

    def test_slash_dates_default_to_dmy_and_support_mdy(self) -> None:
        self.assertEqual(parse_date_str("03/08/2026").isoformat(), "2026-08-03")
        self.assertEqual(
            parse_date_str("03/08/2026", date_order="mdy").isoformat(), "2026-03-08"
        )

    def test_amex_adapter_parses_dates_signs_multiline_and_betreff(self) -> None:
        self.assertEqual(detect_bank_source(AMEX_CSV), "amex")
        rows = parse_amex_csv(AMEX_CSV)
        self.assertEqual(len(rows), 3)
        self.assertEqual(rows[0].txn_date.isoformat(), "2026-08-03")
        self.assertEqual(rows[0].amount, Decimal("-54.14"))
        self.assertEqual(rows[0].external_id, "TEST-REFERENCE-1")
        self.assertEqual(rows[0].tx_type, "card-charge")
        self.assertEqual(rows[0].description, "REWE ERIK BEISPIEL JENA")

        self.assertEqual(rows[1].txn_date.isoformat(), "2026-08-02")
        self.assertEqual(rows[1].amount, Decimal("764.94"))
        self.assertEqual(rows[1].tx_type, "card-repayment")

        self.assertEqual(rows[2].amount, Decimal("19.99"))
        self.assertEqual(rows[2].tx_type, "card-refund")

    def test_ing_adapter_skips_preamble_and_reads_duplicate_currency_columns(
        self,
    ) -> None:
        self.assertEqual(detect_bank_source(ING_CSV), "ing")
        rows = parse_ing_csv(ING_CSV)
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0].txn_date.isoformat(), "2026-08-03")
        self.assertEqual(rows[0].amount, Decimal("-764.94"))
        self.assertEqual(rows[0].currency, "EUR")
        self.assertEqual(rows[0].running_balance, Decimal("2500.00"))
        self.assertIn("AMERICAN EXPRESS EUROPE S.A.", rows[0].description)
        self.assertEqual(rows[1].amount, Decimal("3100.00"))

    def test_trade_republic_adapter_and_default_categories(self) -> None:
        self.assertEqual(detect_bank_source(TRADE_REPUBLIC_CSV), "trade-republic")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            tr_path = root / "tr.csv"
            ledger_dir = root / "Ledger"
            tr_path.write_text(TRADE_REPUBLIC_CSV, encoding="utf-8")

            rc, out = self._run_cli(
                [
                    "ledger-import",
                    str(tr_path),
                    "--ledger-dir",
                    str(ledger_dir),
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            data = json.loads(out)
            self.assertEqual(data["detected_source"], "trade-republic")
            self.assertEqual(data["account"], "assets:broker:trade-republic:cash")
            cats = {t["tx_type"]: t["category"] for t in data["transactions"]}
            self.assertEqual(cats["Sparplan"], "transfers:investment")
            self.assertEqual(cats["Zinsen"], "income:interest")
            self.assertEqual(cats["Kartentransaktion"], "expenses:uncategorized")

    def test_ledger_import_idempotent_and_matches_card_repayment_transfer(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ledger_dir = root / "Ledger"
            ing_path = root / "ing.csv"
            amex_path = root / "amex.csv"
            ing_path.write_text(ING_CSV, encoding="utf-8")
            amex_path.write_text(AMEX_CSV, encoding="utf-8")

            # 1. Import ING first
            rc, out = self._run_cli(
                [
                    "ledger-import",
                    str(ing_path),
                    "--ledger-dir",
                    str(ledger_dir),
                    "--apply",
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            ing_res = json.loads(out)
            self.assertEqual(ing_res["new_count"], 2)
            self.assertEqual(ing_res["added_per_year"], {"2026": 2})

            # 2. Import Amex: repayment should match ING's -764.94 outflow and classify as assets:bank:ing
            rc, out = self._run_cli(
                [
                    "ledger-import",
                    str(amex_path),
                    "--ledger-dir",
                    str(ledger_dir),
                    "--apply",
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            amex_res = json.loads(out)
            self.assertEqual(amex_res["new_count"], 3)
            self.assertEqual(amex_res["transfer_match_count"], 1)
            repay = next(
                t for t in amex_res["transactions"] if t["tx_type"] == "card-repayment"
            )
            self.assertEqual(repay["category"], "assets:bank:ing")
            self.assertIsNotNone(repay["transfer_match"])

            # 3. Repeat import of Amex must be strictly idempotent (0 new rows, 3 duplicate_source_id)
            rc, out = self._run_cli(
                [
                    "ledger-import",
                    str(amex_path),
                    "--ledger-dir",
                    str(ledger_dir),
                    "--apply",
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            repeat_res = json.loads(out)
            self.assertEqual(repeat_res["new_count"], 0)
            self.assertEqual(repeat_res["duplicate_source_id_count"], 3)
            self.assertEqual(len(load_vault_ledger(ledger_dir)), 5)

    def test_ledger_import_balance_check(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ing_path = root / "ing.csv"
            ing_path.write_text(ING_CSV, encoding="utf-8")
            # ING_CSV has -764.94 + 3100.00 = +2335.06 net
            rc, out = self._run_cli(
                [
                    "ledger-import",
                    str(ing_path),
                    "--ledger-dir",
                    str(root / "Ledger"),
                    "--opening-balance",
                    "1000.00",
                    "--closing-balance",
                    "3335.06",
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            data = json.loads(out)
            self.assertTrue(data["balance_check"]["matched"])
            self.assertEqual(data["balance_check"]["difference"], "0.00")
            self.assertEqual(data["latest_running_balance"], "2500.00")

    def test_summary_excludes_transfers_and_investments_and_computes_runway(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            ledger_dir = Path(tmp) / "Ledger"
            ledger_dir.mkdir()
            (ledger_dir / "2026.csv").write_text(
                "date,description,account,amount,currency,category,source_id\n"
                "2026-08-01,ACME Salary,assets:bank:ing,3000.00,EUR,income:salary,id1\n"
                "2026-08-02,Rent,assets:bank:ing,-900.00,EUR,expenses:housing:rent,id2\n"
                "2026-08-03,REWE,liabilities:card:amex,-300.00,EUR,expenses:food:groceries,id3\n"
                "2026-08-04,Amex Lastschrift,assets:bank:ing,-300.00,EUR,liabilities:card:amex,id4\n"
                "2026-08-05,MSCI World Sparplan,assets:broker:trade-republic:cash,-500.00,EUR,transfers:investment,id5\n"
                "2026-08-06,Mystery,liabilities:card:amex,-50.00,EUR,expenses:uncategorized,id6\n",
                encoding="utf-8",
            )
            rc, out = self._run_cli(
                [
                    "summary",
                    "--ledger-dir",
                    str(ledger_dir),
                    "--year",
                    "2026",
                    "--cash-reserve",
                    "7500",
                    "--target-reserve-months",
                    "6",
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            rep = json.loads(out)
            # Living = 900 fixed + 300 groceries + 50 uncategorized = 1250 (excludes 300 Amex repayment & 500 ETF!)
            self.assertEqual(rep["totals"]["income"], "3000.00")
            self.assertEqual(rep["totals"]["fixed"], "900.00")
            self.assertEqual(rep["totals"]["discretionary"], "350.00")
            self.assertEqual(rep["totals"]["living"], "1250.00")
            self.assertEqual(rep["totals"]["transfers"], "-300.00")
            self.assertEqual(rep["totals"]["investments"], "500.00")
            self.assertEqual(rep["totals"]["net_savings"], "1750.00")
            self.assertEqual(rep["totals"]["savings_rate_pct"], "58.3")
            self.assertEqual(rep["uncategorized"]["count"], 1)
            # 7500 / 1250 = 6.0 months runway
            self.assertEqual(rep["liquidity"]["runway_months"], "6.0")
            self.assertEqual(rep["liquidity"]["reserve_gap"], "0.00")

    def test_recategorize_updates_only_uncategorized_by_default(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ledger_dir = root / "Ledger"
            ledger_dir.mkdir()
            (ledger_dir / "2026.csv").write_text(
                "date,description,account,amount,currency,category,source_id\n"
                "2026-08-01,REWE JENA,liabilities:card:amex,-42.00,EUR,expenses:uncategorized,id1\n"
                "2026-08-02,REWE CUSTOM,liabilities:card:amex,-10.00,EUR,expenses:food:custom,id2\n"
                "2026-08-03,UNKNOWN SHOP,liabilities:card:amex,-5.00,EUR,expenses:uncategorized,id3\n",
                encoding="utf-8",
            )
            rules_path = root / "rules.toml"
            rules_path.write_text(RULES_TOML, encoding="utf-8")

            # Preview does not mutate
            rc, out = self._run_cli(
                [
                    "recategorize",
                    "--ledger-dir",
                    str(ledger_dir),
                    "--rules",
                    str(rules_path),
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            prev = json.loads(out)
            self.assertEqual(prev["matched_count"], 1)
            self.assertEqual(prev["remaining_uncategorized"], 1)
            self.assertEqual(
                load_vault_ledger(ledger_dir)[0].category, "expenses:uncategorized"
            )

            # Apply updates only id1, preserving id2's custom category
            rc, out = self._run_cli(
                [
                    "recategorize",
                    "--ledger-dir",
                    str(ledger_dir),
                    "--rules",
                    str(rules_path),
                    "--apply",
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            rows = load_vault_ledger(ledger_dir)
            self.assertEqual(rows[0].category, "expenses:food:groceries")
            self.assertEqual(rows[1].category, "expenses:food:custom")
            self.assertEqual(rows[2].category, "expenses:uncategorized")


class PortfolioAndAllocationTests(unittest.TestCase):
    def _run_cli(self, argv: list[str]) -> tuple[int, str]:
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = fin.main(argv)
        return rc, buf.getvalue()

    def test_portfolio_merges_scalable_json_and_pp_csv_and_computes_lookthrough(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sc_json = root / "scalable.json"
            sc_json.write_text(
                json.dumps(
                    {
                        "broker": "Scalable Capital",
                        "holdings": [
                            {
                                "isin": "IE00B4L5Y983",
                                "name": "iShares Core MSCI World",
                                "shares": 50,
                                "market_value": 5000.0,
                                "cost_basis": 4000.0,
                                "asset_class": "equity:world",
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            pp_csv = root / "trade-republic.csv"
            pp_csv.write_text(
                "ISIN;Name;Stück;Marktwert;Einstandswert;Währung;Anlageklasse\n"
                "IE00B4L5Y983;iShares Core MSCI World;20;2.000,00;1.500,00;EUR;equity:world\n"
                "IE00BKM4GZ66;iShares Core EM IMI;30;1.000,00;;EUR;equity:emerging\n",
                encoding="utf-8",
            )
            etf_map = root / "etf.json"
            etf_map.write_text(
                json.dumps(
                    {
                        "IE00B4L5Y983": {"Apple": 5.0, "Microsoft": 4.0},
                        "IE00BKM4GZ66": {"TSMC": 8.0},
                    }
                ),
                encoding="utf-8",
            )

            rc, out = self._run_cli(
                [
                    "portfolio",
                    str(sc_json),
                    str(pp_csv),
                    "--etf-holdings",
                    str(etf_map),
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            rep = json.loads(out)
            self.assertEqual(rep["positions_count"], 2)
            self.assertEqual(rep["total_market_value"], "8000.00")
            # EM position lacks cost basis -> overall performance marked unknown
            self.assertFalse(rep["performance_known"])
            world = next(p for p in rep["positions"] if p["isin"] == "IE00B4L5Y983")
            self.assertEqual(world["shares"], "70")
            self.assertEqual(world["market_value"], "7000.00")
            self.assertEqual(world["cost_basis"], "5500.00")
            self.assertEqual(world["unrealized_gain"], "1500.00")
            self.assertEqual(world["brokers"], ["Scalable Capital", "trade-republic"])
            self.assertTrue(rep["concentration_warnings"])
            lt = {x["component"]: x["value"] for x in rep["lookthrough"]}
            self.assertEqual(lt["Apple"], "350.00")
            self.assertEqual(lt["TSMC"], "80.00")

    def test_allocate_respects_cash_reserve_and_reduces_drift_buy_only(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            policy_path = root / "policy.toml"
            policy_path.write_text(
                """currency = "EUR"
cash_reserve = 7000.00
monthly_living_expenses = 1200.00
target_reserve_months = 6
upcoming_expenses = 0.00
monthly_contribution = 1000.00
min_order_eur = 50.00

[targets]
"equity:world" = 70
"equity:emerging" = 30
""",
                encoding="utf-8",
            )
            holdings_path = root / "holdings.json"
            holdings_path.write_text(
                json.dumps(
                    [
                        {
                            "isin": "W",
                            "name": "World",
                            "market_value": 9000,
                            "asset_class": "equity:world",
                        },
                        {
                            "isin": "E",
                            "name": "EM",
                            "market_value": 1000,
                            "asset_class": "equity:emerging",
                        },
                    ]
                ),
                encoding="utf-8",
            )

            rc, out = self._run_cli(
                [
                    "allocate",
                    "--policy",
                    str(policy_path),
                    "--holdings",
                    str(holdings_path),
                    "--illustrate",
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            plan = json.loads(out)
            # Required cash = 6 * 1200 = 7200; reserve = 7000 -> hold back 200, invest 800
            self.assertEqual(plan["cash_holdback"], "200.00")
            self.assertEqual(plan["investable"], "800.00")
            # Portfolio is 90% world / 10% EM (drift 20 pp); buy-only puts all 800 into EM!
            bo = plan["scenarios"]["buy_only_rebalance"]
            self.assertEqual(bo["orders"], {"equity:emerging": "800.00"})
            self.assertLess(
                Decimal(bo["after_drift_pct"]),
                Decimal(plan["scenarios"]["pro_rata"]["after_drift_pct"]),
            )


if __name__ == "__main__":
    unittest.main()
