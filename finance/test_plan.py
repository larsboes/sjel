"""Synthetic checks for `finance plan`."""

import contextlib
import io
import json
import tempfile
import unittest
from datetime import date
from pathlib import Path

from finance import main
from ledger_store import LEDGER_CSV_COLUMNS
from plan import plan

TODAY = date(2026, 12, 22)
GIRO = "assets:bank:giro"
SALARY, FOOD = "income:salary", "expenses:food"

ACCOUNTS = f"""
[[accounts]]
id = "giro-main"
name = "Giro"
kind = "cash"
ledger = "{GIRO}"

[[accounts]]
id = "loan"
name = "Loan"
kind = "debt"
value_eur = -50.50
as_of = 2026-12-01

[[accounts]]
id = "depot"
name = "Depot"
kind = "securities"
missing = "No statement yet"
"""


def node(name, *extra, state="active", column=1):
    return "\n".join(
        [
            "[[nodes]]",
            f'id = "{name}"',
            f'name = "The {name}"',
            'role = "Role"',
            f'state = "{state}"',
            f"column = {column}",
            *extra,
            "",
        ]
    )


def link(*extra, start="job", to="giro", state="active"):
    return "\n".join(
        [
            "[[links]]",
            f'from = "{start}"',
            f'to = "{to}"',
            'label = "Flow"',
            f'state = "{state}"',
            *extra,
            "",
        ]
    )


def decision(name, *extra, state="open"):
    return "\n".join(
        [
            "[[decisions]]",
            f'id = "{name}"',
            f'title = "The {name}"',
            f'state = "{state}"',
            *extra,
            "",
        ]
    )


def option(name, *extra):
    return "\n".join(["[[decisions.options]]", f'name = "{name}"', *extra])


def source(*categories, ledger=GIRO):
    return f'ledger = "{ledger}"\ncategories = {json.dumps(categories)}'


JOB = node("job", column=0)
BANK = node("giro", 'accounts = ["giro-main"]')
MAP = JOB + BANK


class Plan(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.ledger = self.root / "Ledger"
        self.ledger.mkdir()
        self.accounts = self.root / "config" / "accounts.toml"
        self.accounts.parent.mkdir()
        self.accounts.write_text(ACCOUNTS, encoding="utf-8")
        self.plan = self.accounts.parent / "plan.toml"
        self.write_ledger(2025, ("2025-12-22", GIRO, "1.00", SALARY))
        self.write_ledger(
            2026,
            ("2026-01-05", GIRO, "100.00", SALARY),
            ("2026-02-05", GIRO, "-40.00", FOOD),
            ("2026-03-05", GIRO, "10.00", FOOD),
            ("2026-04-05", GIRO, "5.00", "income:salary:bonus"),
            ("2026-04-06", "assets:bank:other", "7.00", SALARY),
        )

    def write_ledger(self, year, *rows, currency="EUR"):
        lines = [",".join(LEDGER_CSV_COLUMNS)]
        for number, (day, name, amount, category) in enumerate(rows):
            lines.append(
                f"{day},Row,{name},{amount},{currency},{category},id-{year}-{number}"
            )
        text = "\n".join(lines) + "\n"
        (self.ledger / f"{year}.csv").write_text(text, encoding="utf-8")

    def run_report(self, *parts, today=TODAY):
        self.plan.write_text("\n".join(parts), encoding="utf-8")
        return plan(self.plan, self.accounts, self.ledger, today)

    def cli(self, *args):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = main(
                ["plan", "--accounts", str(self.accounts)]
                + ["--ledger-dir", str(self.ledger), *args]
            )
        return code, out.getvalue(), err.getvalue()

    def refused(self, message, *parts):
        with self.assertRaisesRegex(ValueError, message):
            self.run_report(*parts)

    def test_complete_report(self):
        report = self.run_report(
            MAP,
            link(source(SALARY)),
            decision(
                "bank",
                "due = 2026-12-30",
                'note = "Areas/Finance/Example.md"',
                option("Bank A", "recommended = true", 'pros = ["Free"]'),
                option("Bank B", 'cons = ["Fee"]'),
            ),
        )
        self.assertEqual(
            report,
            {
                "as_of": "2026-12-22",
                "from": "2025-12-23",
                "nodes": [
                    {
                        "id": "job",
                        "name": "The job",
                        "role": "Role",
                        "state": "active",
                        "column": 0,
                        "accounts": [],
                        "value_eur": None,
                    },
                    {
                        "id": "giro",
                        "name": "The giro",
                        "role": "Role",
                        "state": "active",
                        "column": 1,
                        "accounts": ["giro-main"],
                        "value_eur": "76.00",
                    },
                ],
                "links": [
                    {
                        "from": "job",
                        "to": "giro",
                        "label": "Flow",
                        "state": "active",
                        "year_eur": "100.00",
                        "count": 1,
                    }
                ],
                "decisions": [
                    {
                        "id": "bank",
                        "title": "The bank",
                        "state": "open",
                        "due": "2026-12-30",
                        "days_left": 8,
                        "choice": None,
                        "note": "Areas/Finance/Example.md",
                        "options": [
                            {
                                "name": "Bank A",
                                "recommended": True,
                                "pros": ["Free"],
                                "cons": [],
                            },
                            {
                                "name": "Bank B",
                                "recommended": False,
                                "pros": [],
                                "cons": ["Fee"],
                            },
                        ],
                    }
                ],
                "gaps": [],
            },
        )

    def test_node_sums_its_accounts_or_is_unknown(self):
        report = self.run_report(
            node("both", 'accounts = ["giro-main", "loan"]'),
            node("part", 'accounts = ["giro-main", "depot"]'),
            node("empty", "accounts = []"),
        )
        self.assertEqual(
            [row["value_eur"] for row in report["nodes"]], ["25.50", None, None]
        )
        self.assertEqual(
            report["gaps"],
            [{"text": "The part: value unknown. Depot: No statement yet"}],
        )

    def test_link_amounts(self):
        report = self.run_report(
            MAP,
            link(source(FOOD)),
            link(source("Income:Salary", FOOD, ledger=GIRO.upper())),
            link(source("expenses:none")),
            link(),
        )
        self.assertEqual(
            [(row["year_eur"], row["count"]) for row in report["links"]],
            [("30.00", 2), ("70.00", 3), ("0.00", 0), (None, None)],
        )

    def test_window_includes_its_first_day_and_today(self):
        rows = [
            (day, "assets:bank:other", "1.00", SALARY)
            for day in ("2026-12-21", "2026-12-22", "2026-12-23")
        ]
        self.write_ledger(2026, *rows)
        self.write_ledger(
            2025,
            ("2025-12-22", "assets:bank:other", "10.00", SALARY),
            ("2025-12-23", "assets:bank:other", "100.00", SALARY),
        )
        report = self.run_report(
            JOB, node("giro"), link(source(SALARY, ledger="assets:bank:other"))
        )
        self.assertEqual(report["links"][0]["year_eur"], "102.00")
        self.assertEqual(report["links"][0]["count"], 3)

    def test_decision_order_and_overdue_gap(self):
        report = self.run_report(
            decision("done", "due = 2026-01-01", 'choice = "A"', state="decided"),
            decision("later-b", "due = 2027-05-01", state="later"),
            decision("later-a", "due = 2026-12-01", state="later"),
            decision("undated"),
            decision("soon", "due = 2026-12-22"),
            decision("overdue", "due = 2026-12-20"),
        )
        self.assertEqual(
            [(row["id"], row["days_left"]) for row in report["decisions"]],
            [
                ("overdue", -2),
                ("soon", 0),
                ("undated", None),
                ("later-b", 130),
                ("later-a", -21),
                ("done", -355),
            ],
        )
        self.assertEqual(
            report["gaps"],
            [{"text": "The overdue: the decision was due on 2026-12-20."}],
        )

    def test_accounts_and_ledger_are_read_only_when_used(self):
        self.accounts.unlink()
        (self.ledger / "2026.csv").write_text("broken", encoding="utf-8")
        report = self.run_report(JOB, node("giro"), link(), decision("bank"))
        self.assertEqual(report["gaps"], [])

    def test_refuses_wrong_nodes(self):
        for message, part in (
            ("unknown fields: extra", "extra = 1\n" + JOB),
            ("Node 1: unknown fields: colour", node("a", 'colour = "red"')),
            ("Node 1: missing fields: column", JOB.replace("column = 0", "")),
            ("a: duplicate id in nodes", node("a") + node("a")),
            ("state must be one of active, closing, planned", node("a", state="open")),
            ("column must be a whole number from 0 to 4", node("a", column=5)),
            ("column must be a whole number", node("a", column="true")),
            ("unknown account id nope", node("a", 'accounts = ["nope"]')),
            ("more than once", node("a", 'accounts = ["loan", "loan"]')),
        ):
            with self.subTest(message):
                self.refused(message, part)

    def test_refuses_wrong_links(self):
        for message, part in (
            ("Link 1: unknown fields: amount", link("amount = 1")),
            ("Link 1: unknown node nope", link(to="nope")),
            ("Link 1: unknown node nope", link(start="nope")),
            ("must be different nodes", link(start="giro")),
            ("state must be one of active, ending", link(state="closing")),
            ("ledger and categories together", link(f'ledger = "{GIRO}"')),
            ("ledger and categories together", link(f'categories = ["{FOOD}"]')),
            ("categories must not be empty", link(source())),
        ):
            with self.subTest(message):
                self.refused(message, MAP, part)

    def test_refuses_wrong_decisions(self):
        two = [option(name, "recommended = true") for name in "AB"]
        for message, part in (
            ("Decision 1: unknown fields: when", decision("a", "when = 1")),
            ("a: duplicate id in decisions", decision("a") + decision("a")),
            ("state must be one of open, later", decision("a", state="closed")),
            ("due must be a date", decision("a", 'due = "2026-12-30"')),
            ("due must be a date", decision("a", "due = 2026-12-30T10:00:00")),
            ("needs a choice", decision("a", state="decided")),
            ("at most one option", decision("a", *two)),
            ("option 1: unknown fields: pro", decision("a", option("A", "pro = 1"))),
            ("true or false", decision("a", option("A", "recommended = 1"))),
            ("inside the vault", decision("a", 'note = "/tmp/a.md"')),
            ("inside the vault", decision("a", 'note = "Areas/../../a.md"')),
            ("inside the vault", decision("a", 'note = "~/a.md"')),
        ):
            with self.subTest(message):
                self.refused(message, part)

    def test_refuses_other_currencies(self):
        self.write_ledger(2026, ("2026-01-05", GIRO, "1.00", SALARY), currency="USD")
        self.refused("non-EUR", JOB, node("giro"), link(source(SALARY)))

    def test_missing_plan_says_where_to_create_it(self):
        code, out, err = self.cli("--json")
        report = json.loads(out)
        self.assertEqual((code, err), (0, ""))
        self.assertEqual(
            set(report), {"as_of", "from", "nodes", "links", "decisions", "gaps"}
        )
        for key in ("nodes", "links", "decisions"):
            self.assertEqual(report[key], [])
        self.assertEqual(
            report["gaps"], [{"text": f"No plan file. Create {self.plan}."}]
        )

    def test_cli_text_and_errors(self):
        other = self.root / "other.toml"
        other.write_text(
            MAP
            + link(source("expenses:none"))
            + decision(
                "bank",
                "due = 2020-01-01",
                option("Bank A", "recommended = true", 'pros = ["Free"]'),
                option("Bank B", 'cons = ["Fee"]'),
            ),
            encoding="utf-8",
        )
        before = {p: p.read_bytes() for p in self.root.rglob("*") if p.is_file()}
        code, out, err = self.cli("--plan", str(other))
        self.assertEqual((code, err), (0, ""))
        for part in (
            "76.00",
            "0.00",
            "2020-01-01",
            "Bank A (recommended)",
            "    + Free",
            "    - Fee",
            "Gaps",
        ):
            self.assertIn(part, out)
        after = {p: p.read_bytes() for p in self.root.rglob("*") if p.is_file()}
        self.assertEqual(after, before)

        other.write_text(node("a", state="open"), encoding="utf-8")
        code, out, err = self.cli("--plan", str(other), "--json")
        self.assertEqual((code, out), (2, ""))
        self.assertIn("error: a: state must be one of", err)


if __name__ == "__main__":
    unittest.main()
