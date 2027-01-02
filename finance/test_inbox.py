"""Dropped bank files. All data is synthetic. A test PDF holds its text after the PDF mark."""

import argparse
import io
import json
import os
import unittest
from contextlib import redirect_stdout
from datetime import date
from decimal import Decimal as D
from pathlib import Path
from unittest import mock

import amex_pdf
import changes
import inbox
import trade_republic_pdf as tr
from ledger_store import LedgerRow, apply_ledger_import, load_vault_ledger
from test_amex_import import CYCLE_A, CYCLE_B
from test_integrity import TemporaryLedger
from test_trade_republic_pdf import statement as tr_statement

BANK, CARD, PLATINUM = inbox.ING, inbox.AMEX, inbox.AMEX_PLATINUM
ING_HEAD = """Umsatzanzeige;Datei erstellt am: 12.12.2026 10:00
IBAN;DE00000000000000000000
Kontoname;{name}

Buchung;Wertstellungsdatum;Auftraggeber/Empfänger;Buchungstext;Verwendungszweck;Saldo;Währung;Betrag;Währung
"""
# Cycle A: no debt before, 1.247,06 after. Cycle B: 55,00 after.
AMEX_TEXT = """American Express Europe S.A.
{card}
Abrechnungszeitraum: {start} bis {end}

Saldo der Vorabrechnung    {opening} EUR
Neuer Saldo                {closing} EUR
"""
DROP_A = dict(start="20.08.2026", end="19.09.2026", opening="0,00", closing="1.247,06")
DROP_B = dict(start="20.09.2026", end="19.10.2026", opening="1.247,06", closing="55,00")
ANSWER_A = {
    "account": CARD,
    "period_start": "2026-08-20",
    "period_end": "2026-09-19",
    "opening_eur": "0.00",
    "closing_eur": "-1247.06",
}
TAX = "ING-DiBa AG\nSteuerbescheinigung\nfür das Kalenderjahr 2025\n"


def german(value):
    return f"{D(value):.2f}".replace(".", ",")


def ing(opening, *rows, name="Girokonto"):
    """Build an ING export, newest row first, from (day, payee, amount) in date order."""
    lines, balance = [], D(opening)
    for day, payee, amount in rows:
        balance += D(amount)
        when = f"{date.fromisoformat(day):%d.%m.%Y}"
        lines.append(f"{when};{when};{payee};Lastschrift;Ref {payee};{german(balance)};EUR;{german(amount)};EUR")  # fmt: skip
    return ING_HEAD.format(name=name) + "\n".join(reversed(lines)) + "\n"


NOVEMBER = ing("100", ("2026-11-02", "ACME", "50"), ("2026-11-20", "BAKER", "-10"))
DECEMBER = ing(
    "150", ("2026-11-20", "BAKER", "-10"), ("2026-12-05", "CINEMA", "-15.50")
)


def amex_text(values, card="Karte"):
    return AMEX_TEXT.format(card=card, **values)


class InboxCase(TemporaryLedger):
    def setUp(self):
        super().setUp()
        self.finance = self.root / "Vault/Areas/Finance"
        self.ledger = self.finance / "Ledger"
        self.ledger.mkdir(parents=True)
        self.drop = self.root / "drop"
        self.drop.mkdir()
        self.backups = self.root / "backups"
        env = mock.patch.dict(os.environ, {"SJEL_FINANCE_BACKUPS": str(self.backups)})
        read = mock.patch.object(tr, "read_pdf", lambda p: Path(p).read_text()[5:])
        for patch in (env, read):
            patch.start()
            self.addCleanup(patch.stop)

    def put(self, name, body):
        path = self.drop / name
        path.write_text("%PDF\n" + body if name.endswith(".pdf") else body)
        return str(path)

    def run_inbox(self, *files, answers=None, apply=True):
        given = self.root / "input.json"
        given.write_text(json.dumps({"files": files, "answers": answers or {}}))
        parser = argparse.ArgumentParser()
        json_flag = argparse.ArgumentParser(add_help=False)
        json_flag.add_argument("--json", action="store_true")
        inbox.add_parser(parser.add_subparsers(), [json_flag])
        args = ["inbox", "--input", given, "--ledger-dir", self.ledger, "--json"]
        out = io.StringIO()
        with redirect_stdout(out):
            inbox.cmd_inbox(parser.parse_args([str(a) for a in args] + ["--apply"] * apply))  # fmt: skip
        self.report = json.loads(out.getvalue())
        return self.report["files"]

    def states(self, *files, **options):
        return [f["state"] for f in self.run_inbox(*files, **options)]

    def rows(self):
        return load_vault_ledger(self.ledger)

    def filed(self):
        return sorted(
            p.relative_to(self.finance).as_posix()
            for p in self.finance.glob("**/Statements/*/*")
        )

    def add(self, day, text, amount, account=BANK, key="old", category="expenses:x"):
        when = date.fromisoformat(day)
        apply_ledger_import(self.ledger, [LedgerRow(when, text, account, D(amount), "EUR", category, key)])  # fmt: skip


class Bookings(InboxCase):
    def test_ing_preview_import_repeat_and_undo(self):
        path = self.put("umsatz.csv", NOVEMBER)
        (found,) = self.run_inbox(path, apply=False)
        self.assertEqual(found["state"], "ready")
        self.assertEqual((self.rows(), self.filed()), ([], []))
        self.assertIsNone(self.report["change_id"])
        (found,) = self.run_inbox(path)
        self.assertEqual(
            {k: found[k] for k in ("state", "institution", "kind", "account", "period", "new_count", "known_count", "uncategorized_count", "file_to")},
            {
                "state": "imported",
                "institution": "ING",
                "kind": "transactions",
                "account": BANK,
                "period": {"from": "2026-11-02", "to": "2026-11-20"},
                "new_count": 2,
                "known_count": 0,
                "uncategorized_count": 2,
                "file_to": "Documents/Finance/Statements/ING/2026-11 ING transactions.csv",
            },
        )  # fmt: skip
        self.assertEqual(sum(r.amount for r in self.rows()), D("40"))
        self.assertEqual(self.filed(), ["Statements/ING/2026-11 ING transactions.csv"])  # fmt: skip
        self.assertTrue(Path(path).exists())
        change_id = self.report["change_id"]
        (found,) = self.run_inbox(path)
        self.assertEqual((found["state"], found["known_count"]), ("known", 2))
        self.assertIsNone(self.report["change_id"])
        changes.undo(change_id)
        self.assertEqual((self.rows(), self.filed()), ([], []))

    def test_dependent_files_import_in_date_order(self):
        late, early = self.put("a.csv", DECEMBER), self.put("b.csv", NOVEMBER)
        found = self.run_inbox(late, early)
        self.assertEqual([f["state"] for f in found], ["imported"] * 2)
        self.assertEqual([f["new_count"] for f in found], [1, 2])
        self.assertEqual(found[0]["known_count"], 1)
        self.assertEqual(len(self.rows()), 3)
        self.assertEqual(len(changes.history()), 1)
        self.assertIn("Statements/ING/2026-11 to 2026-12 ING transactions.csv", self.filed())  # fmt: skip

    def test_rules_file_sets_categories(self):
        (self.ledger / "rules.toml").write_text(
            '[[rules]]\nmatch = "BAKER"\naccount = "expenses:food"\n'
        )
        (found,) = self.run_inbox(self.put("a.csv", NOVEMBER))
        self.assertEqual(found["uncategorized_count"], 1)
        self.assertIn("expenses:food", {r.category for r in self.rows()})

    def test_bad_file_does_not_stop_a_good_one(self):
        broken = self.put("bad.csv", NOVEMBER.replace("140,00", "141,00"))
        good = self.put("good.csv", DECEMBER)
        self.assertEqual(self.states(broken, good), ["failed", "imported"])
        self.assertEqual(len(self.rows()), 2)

    def test_ledger_only_row_fails(self):
        self.add("2026-11-10", "Typed by hand", "-3")
        (found,) = self.run_inbox(self.put("a.csv", NOVEMBER))
        self.assertEqual(found["state"], "failed")
        self.assertIn("ledger-only", found["message"])

    def test_matches_ask_and_then_import_the_rest(self):
        self.add("2026-11-20", "Other text", "-10")
        path = self.put("a.csv", NOVEMBER)
        (found,) = self.run_inbox(path)
        self.assertEqual((found["state"], found["questions"]), ("needs", ["matches"]))
        self.assertEqual(len(found["matches"]), 1)
        self.assertEqual(found["matches"][0]["amount_eur"], "-10.00")
        self.assertEqual(found["matches"][0]["existing"], "Other text")
        (found,) = self.run_inbox(path, answers={path: {"accept_matches": True}})
        self.assertEqual((found["state"], found["new_count"], found["known_count"]), ("imported", 1, 1))  # fmt: skip
        self.assertEqual(sum(r.amount for r in self.rows()), D("40"))

    def test_uncovered_match_fails(self):
        self.add("2026-11-19", "BAKER", "-10")
        path = self.put("a.csv", NOVEMBER)
        (found,) = self.run_inbox(path, answers={path: {"accept_matches": True}})
        self.assertEqual(found["state"], "failed")
        self.assertIn("cannot pair", found["message"])

    def test_closed_account(self):
        (self.ledger / "accounts.toml").write_text(
            f'closed_ledger_accounts = ["{BANK}"]\n'
            '[[accounts]]\nid = "g"\nname = "Cash"\nkind = "cash"\nmissing = "Not counted"\n'
        )
        (found,) = self.run_inbox(self.put("a.csv", NOVEMBER))
        self.assertEqual(found["state"], "failed")
        self.assertIn("closed", found["message"])
        self.assertNotIn(BANK, [a["id"] for a in self.report["accounts"]])

    def test_accounts_file_names_the_bank_account(self):
        main = "assets:bank:main"
        self.add("2026-10-01", "Older", "7", main)
        path = self.put("a.csv", NOVEMBER)
        (found,) = self.run_inbox(path, apply=False)
        self.assertEqual((found["account"], found["questions"]), (None, ["account"]))
        self.assertNotIn(BANK, [a["id"] for a in self.report["accounts"]])
        (self.ledger / "accounts.toml").write_text(
            '[[accounts]]\nid = "g"\nname = "Main"\nkind = "cash"\n'
            f'institution = "ING"\nledger = "{main}"\n'
        )
        (found,) = self.run_inbox(path)
        self.assertEqual((found["state"], found["account"]), ("imported", main))
        self.assertEqual({r.account for r in self.rows()}, {main})

    def test_similar_booking_before_a_proven_balance_is_new(self):
        self.add("2026-11-01", "ACME", "50")
        path = self.put("a.csv", NOVEMBER.replace("02.11.2026", "03.11.2026"))
        self.assertEqual(
            self.states(path), ["failed"]
        )  # the ledger says 50, the file 100
        self.add("2026-10-01", "Older", "50", BANK, "older")
        (found,) = self.run_inbox(path)
        self.assertEqual((found["state"], found["new_count"]), ("imported", 2))

    def test_proven_balances_accept_the_matches(self):
        self.add("2026-11-02", "Other text", "50")
        path = self.put("a.csv", NOVEMBER)
        (found,) = self.run_inbox(path)
        self.assertEqual(found["questions"], ["matches"])
        self.add("2026-10-01", "Older", "100", BANK, "older")
        (found,) = self.run_inbox(path)
        self.assertEqual((found["state"], found["new_count"], found["known_count"]), ("imported", 1, 1))  # fmt: skip
        self.assertEqual(sum(r.amount for r in self.rows()), D("140"))

    def test_file_with_only_known_bookings_asks_nothing(self):
        self.add("2026-11-02", "ACME", "50")
        self.add("2026-11-20", "Baker shop", "-10", BANK, "other")
        (found,) = self.run_inbox(self.put("a.csv", NOVEMBER))
        self.assertEqual((found["state"], found["known_count"]), ("known", 2))
        self.assertEqual(len(self.rows()), 2)

    def test_savings_export_asks_for_the_account(self):
        path = self.put("a.csv", NOVEMBER.replace("Girokonto", "Extra-Konto"))
        (found,) = self.run_inbox(path)
        self.assertEqual(found["questions"], ["account"])
        self.assertIsNone(found["account"])

    def test_trade_republic_statement(self):
        path = self.put("Kontoauszug.pdf", tr_statement())
        (found,) = self.run_inbox(path)
        self.assertEqual((found["state"], found["kind"], found["new_count"]), ("imported", "statement", 5))  # fmt: skip
        self.assertEqual(self.states(path), ["known"])
        broken = self.put("b.pdf", tr_statement(inflow="1.001,51"))
        self.assertEqual(self.states(broken), ["failed"])


class Amex(InboxCase):
    def test_missing_answers_then_answered(self):
        path = self.put("amex.csv", CYCLE_A)
        (found,) = self.run_inbox(path)
        self.assertEqual(found["state"], "needs")
        self.assertEqual(found["questions"], ["account", "period", "balances"])
        self.assertEqual(self.rows(), [])
        self.assertEqual(self.states(path, answers={path: ANSWER_A}), ["imported"])
        self.assertEqual(self.states(path), ["known"])

    def test_wrong_balances_fail(self):
        path = self.put("amex.csv", CYCLE_A)
        wrong = ANSWER_A | {"closing_eur": "-1247.07"}
        (found,) = self.run_inbox(path, answers={path: wrong})
        self.assertEqual(found["state"], "failed")
        self.assertIn("-0.01", found["message"])
        self.assertEqual(self.rows(), [])

    def test_statement_gives_balances_but_not_the_card(self):
        path = self.put("amex.csv", CYCLE_A)
        pdf = self.put("amex.pdf", amex_text(DROP_A))
        first, second = self.run_inbox(path, pdf)
        self.assertEqual((first["state"], first["questions"]), ("needs", ["account"]))
        self.assertEqual(second["state"], "filed")
        first, second = self.run_inbox(path, pdf, answers={path: {"account": CARD}})
        self.assertEqual((first["state"], second["state"]), ("imported", "known"))

    def test_the_chain_of_balances_names_the_card(self):
        self.add("2026-09-15", "Older", "-1247.06", CARD)
        self.add("2026-09-15", "Other card", "-3", PLATINUM, "other")
        found = self.run_inbox(self.put("b.csv", CYCLE_B), self.put("b.pdf", amex_text(DROP_B)))  # fmt: skip
        self.assertEqual([f["account"] for f in found], [CARD] * 2)
        self.assertIn("checks the dropped CSV", found[1]["message"])
        self.assertEqual([f["state"] for f in found], ["imported", "filed"])

    def test_platinum_statement_names_the_card(self):
        files = [
            self.put("b.csv", CYCLE_B),
            self.put("b.pdf", amex_text(DROP_B, "Platinum Card")),
        ]
        self.assertEqual(self.states(*files), ["imported", "filed"])
        self.assertEqual({r.account for r in self.rows()}, {PLATINUM})
        self.assertEqual(
            self.filed(),
            [
                "Statements/Amex/2026-09 to 2026-10 Amex Platinum statement.pdf",
                "Statements/Amex/2026-09 to 2026-10 Amex Platinum transactions.csv",
            ],
        )

    def test_evidence_that_disagrees_asks(self):
        self.add("2026-09-15", "Older", "-1247.06", CARD)
        found = self.run_inbox(
            self.put("b.csv", CYCLE_B),
            self.put("b.pdf", amex_text(DROP_B, "Platinum Card")),
        )
        self.assertEqual(found[0]["questions"], ["account"])

    def test_statement_of_another_export_is_not_used(self):
        other = CYCLE_A.replace("12,50", "99,00").replace("REF-A", "REF-Z")
        found = self.run_inbox(
            self.put("a.csv", CYCLE_A),
            self.put("other.csv", other),
            self.put("a.pdf", amex_text(DROP_A, "Platinum Card")),
        )
        self.assertEqual(found[0]["state"], "imported")
        self.assertEqual(found[1]["questions"], ["account", "period", "balances"])

    def test_wrong_kind_of_account(self):
        path = self.put("a.csv", CYCLE_A)
        answers = {path: ANSWER_A | {"account": BANK}}
        self.assertEqual(self.states(path, answers=answers), ["failed"])


class AmexPdf(unittest.TestCase):
    def test_amounts_beside_and_below_the_label(self):
        beside = amex_pdf.parse_statement(amex_text(DROP_B, "Platinum Card"))
        self.assertEqual((beside.opening, beside.closing), (D("-1247.06"), D("-55.00")))
        self.assertTrue(beside.platinum)
        table = (
            "American Express\n20.09.2026 - 19.10.2026\n"
            "Saldo der Vorabrechnung   Neue Umsätze   Neuer Saldo\n"
            "         1.247,06 EUR        55,00 EUR     55,00 EUR\n"
        )
        below = amex_pdf.parse_statement(table)
        self.assertEqual((below.opening, below.closing), (D("-1247.06"), D("-55.00")))

    def test_credit_is_positive(self):
        for raw in ("-10,00", "10,00-", "10,00 EUR CR"):
            text = amex_text(DROP_B | {"closing": raw})
            self.assertEqual(amex_pdf.parse_statement(text).closing, D("10.00"))

    def test_refuses_unclear_statements(self):
        text = amex_text(DROP_B)
        for name, bad in {
            "two balances": text + "Neuer Saldo 56,00 EUR\n",
            "no amount": text.replace("55,00", "siehe Seite 2"),
            "no dates": text.replace("bis", "und"),
            "two cycles": text + "20.08.2026 bis 19.09.2026\n",
        }.items():
            with self.subTest(name), self.assertRaises(ValueError):
                amex_pdf.parse_statement(bad)


class Documents(InboxCase):
    def test_known_documents_are_filed(self):
        self.assertEqual(self.states(self.put("x.pdf", TAX), apply=False), ["file"])
        self.assertEqual(self.filed(), [])
        depot = "Scalable Capital GmbH\nDepotauszug zum 31.12.2025\n"
        found = self.run_inbox(self.put("x.pdf", TAX), self.put("y.pdf", depot))
        self.assertEqual([f["state"] for f in found], ["filed", "filed"])
        self.assertEqual(
            self.filed(),
            [
                "Statements/ING/2025 ING tax certificate.pdf",
                "Statements/Scalable/2025 Scalable depot statement.pdf",
            ],
        )
        self.assertEqual(self.rows(), [])

    def test_unknown_documents_stay(self):
        texts = (
            "Sample Bank AG\nSteuerbescheinigung\nKalenderjahr 2025\n",
            "ING-DiBa AG\nHallo\nKalenderjahr 2025\n",
            "ING-DiBa AG\nSteuerbescheinigung\n",
            "ING-DiBa AG\nTrade Republic Bank GmbH\nSteuerbescheinigung\nJahr 2025\n",
            " \n",
        )
        files = [self.put(f"{n}.pdf", text) for n, text in enumerate(texts)]
        self.assertEqual(self.states(*files), ["unknown"] * len(texts))
        self.assertIsNone(self.report["change_id"])

    def test_legacy_copy_in_another_year_is_reused_without_moving_it(self):
        source = self.put("x.pdf", TAX)
        old = self.finance / "2026/Statements/ING/2025 ING tax certificate.pdf"
        old.parent.mkdir(parents=True)
        old.write_bytes(Path(source).read_bytes())
        (found,) = self.run_inbox(source)
        self.assertEqual(found["state"], "known")
        self.assertEqual(
            found["file_to"], f"Documents/Finance/{old.relative_to(self.finance)}"
        )
        self.assertEqual(self.filed(), [old.relative_to(self.finance).as_posix()])

    def test_collisions_and_repeats(self):
        first = self.put("x.pdf", TAX)
        self.assertEqual(self.states(first, self.put("twin.pdf", TAX)), ["filed", "known"])  # fmt: skip
        self.assertEqual(self.states(first), ["known"])
        (found,) = self.run_inbox(self.put("y.pdf", TAX + "Seite 2\n"))
        self.assertTrue(found["file_to"].endswith("2025 ING tax certificate 2.pdf"))
        folder = self.finance / "Statements/ING"
        self.assertEqual((folder / "2025 ING tax certificate.pdf").read_bytes(), Path(first).read_bytes())  # fmt: skip

    def test_scalable_and_other_csv_are_not_imported(self):
        header = "date;time;status;reference;description;assetType;type;isin;shares;price;amount;fee;tax;currency\n"
        found = self.run_inbox(
            self.put("s.csv", header), self.put("g.csv", "Datum;Betrag\n1.1.2026;5\n")
        )
        self.assertEqual([f["state"] for f in found], ["unknown", "unknown"])
        self.assertIn("fetches Scalable itself", found[0]["message"])
        self.assertIsNone(found[1]["institution"])


class Files(InboxCase):
    def test_refused_files(self):
        good = self.put("a.csv", NOVEMBER)
        link = self.drop / "link.csv"
        link.symlink_to(good)
        with mock.patch.object(inbox, "MAX_BYTES", 2000):
            big = self.put("big.csv", "x" * 2001)
            found = self.run_inbox(good, str(link), str(self.drop), big, str(self.drop / "none.csv"), "a.csv")  # fmt: skip
        self.assertEqual([f["state"] for f in found], ["imported"] + ["failed"] * 5)
        self.assertTrue(all(f["message"] for f in found))

    def test_missing_pdftotext_is_named(self):
        with mock.patch.object(tr, "read_pdf", side_effect=FileNotFoundError):
            (found,) = self.run_inbox(self.put("x.pdf", TAX))
        self.assertEqual(found["state"], "failed")
        self.assertIn("pdftotext", found["message"])

    def test_failed_write_restores_everything(self):
        path = self.put("a.csv", NOVEMBER)
        with mock.patch.object(Path, "mkdir", autospec=True, side_effect=self.fail_filing(Path.mkdir)):  # fmt: skip
            with self.assertRaises(OSError):
                self.run_inbox(path)
        self.assertEqual((self.rows(), self.filed()), ([], []))
        self.assertEqual(changes.history(), [])

    @staticmethod
    def fail_filing(real):
        def mkdir(path, *args, **kwargs):
            if "Statements" in path.parts:
                raise OSError("disk full")
            return real(path, *args, **kwargs)

        return mkdir

    def test_input_is_checked(self):
        path = self.put("a.csv", NOVEMBER)
        for bad in (
            {"files": [path], "extra": 1},
            {"files": path},
            {"files": [path], "answers": {"/other": {}}},
            {"files": [path], "answers": {path: {"unknown": 1}}},
            {"files": [path], "answers": {path: {"opening_eur": 1.5}}},
            {"files": [path], "answers": {path: {"period_start": "1.1.2026"}}},
        ):
            given = self.root / "bad.json"
            given.write_text(json.dumps(bad))
            with self.subTest(bad), self.assertRaises(ValueError):
                inbox.read_input(given)

    def test_accounts_carry_names(self):
        (self.ledger / "accounts.toml").write_text(
            f'[[accounts]]\nid = "g"\nname = "Main account"\nkind = "cash"\nledger = "{BANK}"\n'
        )
        self.run_inbox()
        names = {a["id"]: a["name"] for a in self.report["accounts"]}
        self.assertEqual(names[BANK], "Main account")
        self.assertEqual(names[PLATINUM], "Amex Platinum")


if __name__ == "__main__":
    unittest.main()
