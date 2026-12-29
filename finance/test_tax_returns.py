"""Synthetic checks for `finance tax-returns`."""

import contextlib
import io
import json
import tempfile
import unittest
from datetime import date
from pathlib import Path

from finance import main
from overview import Paint
from tax_returns import render, required_by, tax_returns, voluntary_until

TODAY = date(2026, 12, 29)
ONE = '[[returns]]\nyear = 2025\nduty = "voluntary"\nstate = "collecting"\n'
PAPER = '[[returns.documents]]\nname = "Wage certificate"\nstate = "missing"\n'


class TaxReturnsTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.file = Path(folder.name) / "tax-returns.toml"

    def read(self, content):
        self.file.write_text(content, encoding="utf-8")
        return tax_returns(self.file, TODAY)

    def test_deadlines_move_to_the_next_working_day(self):
        self.assertEqual(required_by(2025), date(2026, 7, 31))  # Friday
        self.assertEqual(required_by(2026), date(2027, 8, 2))  # 31 July is a Saturday
        self.assertEqual(voluntary_until(2024), date(2029, 1, 2))  # Sunday, then 1 Jan
        self.assertEqual(voluntary_until(2025), date(2029, 12, 31))
        self.assertEqual(voluntary_until(2023), date(2027, 12, 31))

    def test_the_duty_decides_which_deadline_counts(self):
        row = self.read(ONE)["returns"][0]
        self.assertEqual((row["due"], row["days_left"]), ("2029-12-31", 1098))
        row = self.read(ONE.replace("voluntary", "required"))["returns"][0]
        self.assertEqual((row["due"], row["days_left"]), ("2026-07-31", -151))
        report = self.read(ONE.replace("voluntary", "unknown"))
        self.assertEqual(report["returns"][0]["due"], "2026-07-31")
        self.assertIn("if required, was due 2026-07-31", render(report, Paint(False)))

    def test_open_years_come_first_and_a_filed_one_has_no_deadline(self):
        filed = ONE.replace("2025", "2023").replace("collecting", "filed")
        report = self.read(filed + "filed_on = 2024-05-02\n" + ONE + PAPER)
        self.assertEqual([row["year"] for row in report["returns"]], [2025, 2023])
        self.assertEqual([row["missing"] for row in report["returns"]], [1, 0])
        self.assertIsNone(report["returns"][1]["due"])
        shown = render(report, Paint(False))
        self.assertIn("filed 2024-05-02", shown)
        self.assertIn("missing: Wage certificate", shown)

    def test_a_wrong_entry_is_named(self):
        for content, error in (
            (ONE + ONE, "duplicate year"),
            (ONE.replace("2025", "2027"), "year must be"),
            (ONE.replace("collecting", "done"), "state must be one of"),
            (ONE.replace("voluntary", "yes"), "duty must be one of"),
            (ONE + "filed_on = 2026-01-02\n", "filed_on needs"),
            (ONE + PAPER.replace("missing", "lost"), "document 1: state must be"),
            (ONE + 'note = "x"\n', "note"),
        ):
            with self.subTest(error), self.assertRaisesRegex(ValueError, error):
                self.read(content)

    def test_no_file_is_an_empty_answer(self):
        # web/push-snapshots sends nothing when a command fails.
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            status = main(["tax-returns", "--file", str(self.file), "--json"])
        self.assertEqual((status, json.loads(output.getvalue())["returns"]), (0, []))


if __name__ == "__main__":
    unittest.main()
