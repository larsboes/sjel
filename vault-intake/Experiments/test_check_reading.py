import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from check_reading import agreement, audit, check, grid_edges


class ReadingChecks(unittest.TestCase):
    def setUp(self):
        # A visible three-row grid. Its last value is intentionally empty.
        self.grid = {
            "kind": "table",
            "method": "vision",
            "bounds": [[0.1, 0.2], [0.8, 0.6]],
            "rows": [["Item", "Amount"], ["Total", "-12"], ["Due", ""]],
        }
        self.words = [
            (25, 30, "Item"),
            (75, 30, "Amount"),
            (25, 50, "Total"),
            (75, 50, "-12"),
            (25, 70, "Due"),
        ]
        self.pixels = bytes(
            int(x in (10, 50, 90) or y in (20, 40, 60, 80))
            for y in range(100)
            for x in range(100)
        )

    def report(self, *extra):
        return audit([self.grid, *extra], self.words, (100, 100, self.pixels))

    def test_exact_grid_and_empty_cell(self):
        result = self.report()
        self.assertEqual(result["cells"], 6)
        self.assertEqual(result["exact"], 6)
        self.assertEqual(result["blank_agreements"], 1)
        self.assertEqual(result["overlap_blocks"], 0)

    def test_wrong_column_and_false_fill(self):
        self.grid["rows"][1].reverse()
        self.grid["rows"][2][1] = "12"
        result = self.report()
        self.assertEqual(result["ordered"], 3)
        self.assertEqual(result["blank_agreements"], 0)
        self.assertEqual(result["unexpected_fills"], 1)

    def test_wrapping_punctuation_and_conflicting_amounts(self):
        self.words.append((25, 55, "paid:"))
        self.grid["rows"][1][0] = "Total\npaid:"
        self.assertEqual(self.report()["exact"], 6)
        self.grid["rows"][1][0] = "Total paid"
        self.assertEqual(self.report()["ordered"], 6)
        self.assertEqual(self.report()["exact"], 5)
        self.grid["rows"][1][1] = "-21"
        self.assertEqual(self.report()["ordered"], 5)
        self.assertEqual(self.report()["exact"], 4)

    def test_sign_error_is_not_an_exact_match(self):
        self.grid["rows"][1][1] = "12"
        result = self.report()
        self.assertEqual(result["ordered"], 6)
        self.assertEqual(result["exact"], 5)

    def test_repeated_text_only_counts_inside_the_table(self):
        line = {
            "method": "embedded",
            "kind": "paragraph",
            "text": "Total",
            "bounds": [[0.2, 0.47], [0.1, 0.06]],
        }
        outside = dict(line, bounds=[[0.2, 0.01], [0.1, 0.06]])
        other = dict(line, text="Different")
        result = self.report(line, outside, other)
        self.assertEqual(result["overlap_blocks"], 2)
        self.assertEqual(result["repeated_blocks"], 1)

    def test_audit_checks_conflicts_and_rejects_reused_lines(self):
        empty = {"status": "ocrOnly", "native": []}
        conflict = {"status": "conflict", "native": [{"index": 2}]}
        agreed = {"status": "agreement", "native": [{"index": 1}]}
        style = {"status": "typography", "native": [{"index": 3}]}
        self.grid["cells"] = [[style, empty], [agreed, conflict], [empty, empty]]
        self.grid["rows"][1][1] = "12"
        counts = self.report()
        self.assertEqual(counts["linked_lines"], 3)
        self.assertEqual(counts["cell_typography"], 1)
        self.assertEqual(counts["cell_agreements"], 1)
        self.assertEqual(counts["cell_conflicts"], 1)
        self.assertEqual(counts["confirmed_conflicts"], 1)
        self.grid["cells"][2][0] = agreed
        with self.assertRaises(ValueError):
            self.report()

    def test_unruled_and_unverified_are_not_matches(self):
        self.assertEqual(
            audit([self.grid], self.words, (100, 100, bytes(10000)))["checked_grids"], 0
        )
        self.assertEqual(
            audit([self.grid], [], (100, 100, self.pixels))["checked_grids"], 0
        )
        self.assertIsNone(grid_edges([1] * 12, 0, 11, 3))
        self.assertIsNone(grid_edges([0, 1, 0, 1, 0, 1, 0, 1, 0], 1, 7, 2))

    def test_agreement_counts_each_occurrence_once(self):
        line = {"method": "vision", "kind": "paragraph", "text": "Total Total"}
        result = agreement([self.grid, line], self.words, "TOTAL item 12")
        self.assertEqual(result["reading_tokens"], 7)
        self.assertEqual(result["shared_tokens"], 3)
        self.assertEqual(result["standalone_ocr_tokens"], 2)
        self.assertEqual(result["also_native"], 1)

    @patch("check_reading.local")
    def test_stop_before_poppler_on_wrong_source_page_link_or_fingerprint(self, run):
        with TemporaryDirectory() as folder:
            pdf = Path(folder) / "fixture.pdf"
            pdf.write_bytes(b"synthetic")
            url = pdf.as_uri()
            for source, number, anchor in [
                (url + "x", 1, 1),
                (url, 2, 1),
                (url, 1, 2),
                (url, 1, 1),  # correct link but stale fingerprint
            ]:
                run.reset_mock()
                run.return_value = json.dumps(
                    {
                        "document": {
                            "source": source,
                            "sha256": "stale",
                            "pages": [{"number": number}],
                        },
                        "markdown": f"## [Page 1](<{source}#page={anchor}>)",
                    }
                )
                with self.assertRaises(ValueError):
                    check(pdf, 1)
                run.assert_called_once()

    def test_blank_control(self):
        result = audit([], [], (100, 100, bytes(10000)))
        self.assertEqual(result["dark_pixels"], 0)
        self.assertEqual(result["blocks"], 0)
        self.assertEqual(result["cells"], 0)
