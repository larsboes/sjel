"""Synthetic checks for categorize-suggest. Merchants, amounts and rules are invented."""

import csv
import re
from datetime import date
from decimal import Decimal as D

import categorize as c
from rules import ClassificationRule, load_rules_config
from ledger_store import LEDGER_CSV_COLUMNS, LedgerRow
from test_integrity import TemporaryLedger, cli

CARD = "liabilities:card:amex"
UNCAT = "expenses:uncategorized"


def row(n, description, category, amount="-10.00", day=None):
    return LedgerRow(
        day or date(2026, 1, 1 + n % 28),
        description,
        CARD,
        D(amount),
        "EUR",
        category,
        f"id-{n}",
    )


HISTORY = [
    row(1, "REWE 41400491 KOELN", "expenses:food:groceries"),
    row(2, "REWE 41400410 KOELN", "expenses:food:groceries"),
    row(3, "REWE CITY JENA", "expenses:food:groceries"),
    row(4, "BÄCKEREI MÜLLER JENA", "expenses:food:bakery"),
    row(
        5,
        "Bäckerei Müller · TR Card Transaction · CASH · CARD_TRANSACTION",
        "expenses:food:bakery",
    ),
    row(6, "SHOP ALPHA BERLIN", "expenses:shopping:online"),
    row(7, "SHOP ALPHA BERLIN", "expenses:household:furniture"),
    row(8, "RARE PLACE JENA", "expenses:leisure:events"),
    row(9, "SP GEARSHOP BERLIN", "expenses:shopping:gear"),
    row(10, "STADTBAHN JENA", "expenses:transport:local"),
    row(11, "Example Pay", "income:salary", "2000.00"),
]
TARGETS = [
    row(21, "REWE 99999 HAMBURG", UNCAT),
    row(22, "REWE MARKT 12345 MUENCHEN", UNCAT),
    row(23, "BAECKEREI MUELLER KOELN", UNCAT),
    row(24, "SHOP ALPHA HAMBURG", UNCAT),
    row(25, "RARE PLACE KOELN", UNCAT),
    row(26, "SP OTHERSHOP BERLIN", UNCAT),
    row(27, "PAYPAL *UNKNOWNFRIEND 4029357733", UNCAT),
    row(28, "PAYPAL *UNKNOWNFRIEND 4029357733", UNCAT),
    row(29, "Example Pay", "income:uncategorized", "2000.00"),
    row(30, "Example Pay", UNCAT, "-50.00"),
]


def write_ledger(directory, rows):
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / "2026.csv"
    with path.open("w", encoding="utf-8", newline="") as out:
        writer = csv.writer(out)
        writer.writerow(LEDGER_CSV_COLUMNS)
        for r in rows:
            writer.writerow(
                [
                    r.txn_date.isoformat(),
                    r.description,
                    r.account,
                    f"{r.amount:.2f}",
                    r.currency,
                    r.category,
                    r.source_id,
                ]
            )
    return path


class Normalization(TemporaryLedger):
    def test_noisy_descriptions_share_a_merchant_key(self):
        cases = {
            "PAYPAL *SHOPNAME 4029357733": "shopname",
            "SumUp *Cafe Blau": "cafe blau",
            "SUMUP  *Cafe Blau 12.03": "cafe blau",
            "REWE 41400491 BIELEFELD": "rewe bielefeld",
            "Bäckerei Müller · TR Card Transaction · CASH · CARD_TRANSACTION": "baeckerei mueller",
            "BAECKEREI MUELLER": "baeckerei mueller",
            "WWW.EXAMPLE.COM (N BERLIN": "example berlin",
            "Example GmbH DE89370400440532013000 2026-03-12": "example",
            "LSV Stadtwerke Jena": "stadtwerke jena",
            "Café Été Straße": "cafe ete strasse",
            "VISA MARKT SAGT DANKE 4711": "markt",
        }
        for raw, key in cases.items():
            with self.subTest(raw=raw):
                self.assertEqual(c.merchant_key(raw), key)

    def test_regex_matches_every_raw_spelling(self):
        pattern = c.key_regex({("bäckerei", "müller"), ("baeckerei", "mueller")})
        for text in (
            "BÄCKEREI MÜLLER JENA",
            "Baeckerei 0815 Mueller",
            "BAECKEREI GMBH MUELLER",
        ):
            self.assertRegex(text, re.compile(pattern, re.IGNORECASE))
        self.assertNotRegex(
            "BAECKEREI SCHMIDT MUELLER", re.compile(pattern, re.IGNORECASE)
        )
        self.assertRegex(
            "GROSSE STRASSE",
            re.compile(c.key_regex({("straße",), ("strasse",)}), re.IGNORECASE),
        )


class Suggestions(TemporaryLedger):
    def report(self, rules=(), **kwargs):
        return c.suggest(HISTORY + TARGETS, rules, **kwargs)

    def proposal(self, report, key):
        return next(p for p in report["proposals"] if p["key"] == key)

    def test_agreeing_history_gives_one_widened_rule(self):
        p = self.proposal(self.report(), "rewe")
        self.assertEqual(
            (p["category"], p["rows"], p["support"], p["confidence"]),
            ("expenses:food:groceries", 2, 3, "high"),
        )
        self.assertEqual(p["total_eur"], "-20.00")
        bakery = self.proposal(self.report(), "baeckerei")
        self.assertEqual(
            (bakery["support"], bakery["confidence"], bakery["history_agree"]),
            (2, "high", 2),
        )

    def test_conflicts_and_thin_evidence_are_not_emitted(self):
        report = self.report()
        self.assertEqual(
            report["conflicts"],
            [
                {
                    "key": "shop alpha",
                    "sign": "debit",
                    "rows": 1,
                    "total_eur": "-10.00",
                    "categories": {
                        "expenses:shopping:online": 1,
                        "expenses:household:furniture": 1,
                    },
                }
            ],
        )
        rare = self.proposal(report, "rare")
        self.assertEqual(
            (rare["confidence"], rare["reasons"]), ("review", ["support 1 < 2"])
        )
        self.assertEqual(
            self.proposal(self.report(min_support=1), "rare")["confidence"], "high"
        )
        self.assertNotIn("rare", c.rules_toml(report))

    def test_short_first_word_and_sign_need_their_own_evidence(self):
        report = self.report()
        keys = {p["key"] for p in report["proposals"]}
        self.assertNotIn("sp", keys)
        example = [p for p in report["proposals"] if p["key"] == "example"]
        self.assertEqual(
            [(p["sign"], p["rows"], p["category"]) for p in example],
            [("credit", 1, "income:salary")],
        )
        unresolved = {u["key"]: u for u in report["unresolved"]}
        self.assertEqual(unresolved["example pay"]["rows"], 2)
        self.assertEqual(unresolved["unknownfriend"]["rows"], 2)
        self.assertIn("sp othershop", unresolved)
        self.assertIn("# Unresolved: 2 rows", c.rules_toml(report))

    def test_existing_rules_take_matching_rows_out(self):
        rules = [
            ClassificationRule(
                match="REWE", account="Expenses:Food:Groceries", name="groceries"
            )
        ]
        report = self.report(rules)
        self.assertEqual(
            (report["uncategorized"], report["already_matched_by_rules"]), (10, 2)
        )
        self.assertNotIn("rewe", {p["key"] for p in report["proposals"]})
        self.assertEqual(report["rules_check"]["pending_uncategorized"], 2)

    def test_rules_check_reports_dead_shadowed_disagreeing_and_invalid(self):
        rules = [
            ClassificationRule(
                match="REWE", account="Expenses:Food:Groceries", name="groceries"
            ),
            ClassificationRule(
                match="REWE CITY", account="Expenses:Food:Groceries", name="city"
            ),
            ClassificationRule(match="NOWHERE", account="Expenses:Other", name="dead"),
            ClassificationRule(
                match="STADTBAHN", account="Expenses:Travel:Rail", name="rail"
            ),
            ClassificationRule(match="(", account="Expenses:Other", name="broken"),
        ]
        check = c.check_rules(HISTORY + TARGETS, rules)
        self.assertEqual(check["dead"], ["dead"])
        self.assertEqual(
            check["shadowed"], [{"name": "city", "matches": 1, "by": {"groceries": 1}}]
        )
        self.assertEqual(
            check["disagreeing"],
            [
                {
                    "name": "rail",
                    "account": "expenses:travel:rail",
                    "rows": 1,
                    "categories": {"expenses:transport:local": 1},
                }
            ],
        )
        self.assertEqual([r["name"] for r in check["invalid"]], ["broken"])


class CommandLine(TemporaryLedger):
    def test_emitted_rules_round_trip_through_recategorize_and_stay_read_only(self):
        path = write_ledger(self.ledger, HISTORY + TARGETS)
        before = path.read_bytes()
        rc, data = cli(
            "categorize-suggest", "--ledger-dir", self.ledger, "--emit-rules"
        )
        self.assertEqual(rc, 0)
        self.assertEqual(path.read_bytes(), before)
        self.assertNotIn("rule", data["proposals"][0])
        rules_path = self.root / "suggested.toml"
        rules_path.write_text(data["rules_toml"], encoding="utf-8")
        loaded = load_rules_config(rules_path).rules
        self.assertEqual(
            [r.match for r in loaded],
            [p["match"] for p in data["proposals"] if p["confidence"] == "high"],
        )
        self.assertEqual({r.sign for r in loaded}, {"debit"})
        rc, preview = cli(
            "recategorize", "--rules", rules_path, "--ledger-dir", self.ledger
        )
        self.assertEqual(preview["matched_count"], data["resolved_by_high_rules"])
        self.assertEqual(preview["matched_count"], 3)
        self.assertEqual(path.read_bytes(), before)

    def test_default_rules_file_in_ledger_dir_is_checked(self):
        write_ledger(self.ledger, HISTORY + TARGETS)
        (self.ledger / "rules.toml").write_text(
            '[[rules]]\nname = "dead"\nmatch = "NOWHERE"\naccount = "x"\n'
        )
        rc, data = cli(
            "categorize-suggest", "--ledger-dir", self.ledger, "--year", "2026"
        )
        self.assertEqual(rc, 0)
        self.assertEqual(data["rules_check"]["dead"], ["dead"])
        self.assertTrue(data["rules_file"].endswith("rules.toml"))
