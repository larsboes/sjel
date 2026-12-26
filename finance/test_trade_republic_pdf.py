"""Synthetic checks for the Trade Republic statement reader. No real statement text."""

import json
import unittest
from decimal import Decimal as D
from unittest import mock

import trade_republic_pdf as tr
from ledger_store import LedgerRow, load_vault_ledger, apply_ledger_import
from test_integrity import TemporaryLedger, cli

HEAD = """TRADE REPUBLIC BANK GMBH        BRUNNENSTRASSE 19-21        10119 BERLIN
 NAME                                    DATUM     01 Nov. 2025 - 31 März 2026
Cashkonto      {opening} €       {inflow} €          {outflow} €           {closing} €

UMSATZÜBERSICHT

"""
TABLE = "DATUM    TYP                BESCHREIBUNG                 ZAHLUNGSEINGANG ZAHLUNGSAUSGANG   SALDO\n"
BOOKINGS = [
    """
03 Dez.                     Incoming transfer from
         Überweisung                                         1.000,00 €                1.000,00 €
2025                        SAMPLE PERSON
""",
    """
04                          Buy trade XX0000000001 SAMPLE
Dez.     Handel                                                          300,00 €       700,00 €
2025                        AG, quantity: 3
""",
    # The description may start before its header column.
    """
05 Jan.
         Kartentransaktion SAMPLE CAFE                                    20,00 €       680,00 €
2026
""",
    """
05 Jan.
         Kartentransaktion OTHER SHOP                                     20,00 €       660,00 €
2026
""",
    """
06 Feb.
         Ertrag            Cash Dividend for ISIN XX0000000001     1,50 €               661,50 €
2026
""",
]
FOOTER = """
Trade Republic Bank GmbH            www.traderepublic.com           Sitz der Gesellschaft: Berlin
Brunnenstraße 19-21                                                 AG Charlottenburg HRB 1 B
10119 Berlin                                                        Umsatzsteuer-ID DE1
                                                                                                    Erika Muster
Erstellt am 2026-04-01 10:00:00                                                       Seite 1 von 2
\f"""


def statement(bookings=BOOKINGS, **totals):
    values = dict(opening="0,00", inflow="1.001,50", outflow="340,00", closing="661,50")
    head = HEAD.format(**{**values, **totals})
    first, second = "\n".join(bookings[:2]), "\n".join(bookings[2:])
    return f"{head}{TABLE}{first}{FOOTER}{TABLE}{second}\nBARMITTELÜBERSICHT\n"


class Reader(unittest.TestCase):
    def test_reads_split_dates_page_breaks_and_signs(self):
        rows, summary = tr.parse_statement(statement())
        self.assertEqual(
            [(str(r["txn_date"]), r["tx_type"], r["amount"]) for r in rows],
            [
                ("2025-12-03", "transfer_in", D("1000.00")),
                ("2025-12-04", "buy", D("-300.00")),
                ("2026-01-05", "card_transaction", D("-20.00")),
                ("2026-01-05", "card_transaction", D("-20.00")),
                ("2026-02-06", "dividend", D("1.50")),
            ],
        )
        self.assertEqual(
            rows[1]["description"], "Buy trade XX0000000001 SAMPLE AG, quantity: 3"
        )
        self.assertEqual(rows[2]["description"], "SAMPLE CAFE")
        self.assertEqual(len({r["external_id"] for r in rows}), 5)
        self.assertEqual(summary["closing"], D("661.50"))

    def test_expired_certificate_is_a_sale_with_the_same_id(self):
        text = "Cash Dividend for ISIN XX0000000001"
        paid = BOOKINGS[4].replace(text, "Warrant Exercise for ISIN XX0000000001")
        rows, _ = tr.parse_statement(statement([*BOOKINGS[:4], paid]))
        plain, _ = tr.parse_statement(statement())
        self.assertEqual(rows[4]["tx_type"], "sell")
        self.assertEqual(rows[4]["external_id"], plain[4]["external_id"])

    def test_negative_warrant_booking_stays_a_dividend(self):
        paid = BOOKINGS[4].replace("Cash Dividend", "Warrant Exercise")
        paid = paid.replace("661,50", "658,50")
        totals = dict(inflow="1.000,00", outflow="341,50", closing="658,50")
        rows, _ = tr.parse_statement(statement([*BOOKINGS[:4], paid], **totals))
        self.assertEqual((rows[4]["tx_type"], rows[4]["amount"]), ("dividend", D("-1.50")))  # fmt: skip

    def test_refuses_a_statement_that_does_not_add_up(self):
        broken = {
            "lost booking": statement(BOOKINGS[:2] + BOOKINGS[3:]),
            "lost last booking": statement(BOOKINGS[:4]),
            "wrong total": statement(inflow="1.001,51"),
            "unknown type": statement(
                [*BOOKINGS[:4], BOOKINGS[4].replace("Ertrag", "Rätsel")]
            ),
            "outside period": statement(
                [*BOOKINGS[:4], BOOKINGS[4].replace("2026", "2027")]
            ),
            "no statement": "DATUM TYP BESCHREIBUNG",
        }
        for name, text in broken.items():
            with self.subTest(name), self.assertRaises(ValueError):
                tr.parse_statement(text)


class Import(TemporaryLedger):
    def run_pdf(self, *args, bookings=BOOKINGS):
        path = self.root / "statement.pdf"
        path.write_bytes(b"%PDF")
        with mock.patch.object(tr, "read_pdf", return_value=statement(bookings)):
            return cli("ledger-import", path, "--ledger-dir", self.ledger, *args)

    def test_expired_certificate_gets_the_category_of_sales(self):
        paid = BOOKINGS[4].replace("Cash Dividend", "Warrant Exercise")
        found = {}
        for name, last in (("dividend", BOOKINGS[4]), ("warrant", paid)):
            _, report = self.run_pdf(bookings=[*BOOKINGS[:4], last])
            row = report["transactions"][-1]
            found[name] = row["source_id"], row["category"]
        self.assertEqual(found["dividend"][1], "income:investments:dividends")
        self.assertEqual(found["warrant"][1], "transfers:investment")
        self.assertEqual(found["dividend"][0], found["warrant"][0])

    def test_keeps_existing_categories_and_adds_the_rest_once(self):
        account = "assets:broker:trade-republic:cash"
        old = [
            LedgerRow(
                tr._day("05", "Jan", "2026"),
                name,
                account,
                D("-20.00"),
                "EUR",
                cat,
                key,
            )
            for name, cat, key in (
                ("Other Shop · CARD", "expenses:shopping:gear", "a" * 16),
                ("Sample Cafe · CARD", "expenses:food:dining-out", "b" * 16),
            )
        ]
        apply_ledger_import(self.ledger, old)
        rc, report = self.run_pdf()
        self.assertEqual((rc, report["review_count"], report["new_count"]), (0, 2, 3))
        by_text = {t["source_id"]: t["description"] for t in report["transactions"]}
        pairs = {by_text[k]: v for k, v in report["suggested_review"].items()}
        self.assertEqual(pairs, {"SAMPLE CAFE": "b" * 16, "OTHER SHOP": "a" * 16})

        review = self.root / "review.json"
        review.write_text(json.dumps(report["suggested_review"]))
        for expected in (3, 0):
            rc, report = self.run_pdf("--review", review, "--apply")
            self.assertEqual((rc, report["new_count"]), (0, expected))
        rows = load_vault_ledger(self.ledger)
        self.assertEqual(sum(r.amount for r in rows), D("661.50"))
        self.assertEqual(len(rows), 5)


if __name__ == "__main__":
    unittest.main()
