from base64 import b64encode
from hashlib import sha256
import struct
import unittest

from unittest.mock import patch

from review_cells import added_word_spaces, conflicts, crop, difference, render


class ReviewTests(unittest.TestCase):
    def test_crop_flips_y_and_clamps_at_page_edges(self):
        self.assertEqual(
            crop([[0, 0.6], [0.2, 0.4]], 1000, 500),
            ["-x", "0", "-y", "0", "-W", "208", "-H", "208"],
        )
        self.assertEqual(crop([[0.5, 0], [0.5, 0.2]], 1000, 500)[-1], "108")
        with self.assertRaises(ValueError):
            crop([[0, 0], [0, 0]], 1000, 500)

    def test_only_disputes_have_options(self):
        table = {
            "kind": "table",
            "rows": [["Label", "12"]],
            "cells": [
                [
                    {"status": "agreement"},
                    {
                        "status": "conflict",
                        "native": [{"text": "-12"}],
                        "bounds": [[0, 0], [1, 1]],
                    },
                ]
            ],
        }
        pairs = list(conflicts([table, table]))
        self.assertEqual([item[0] for item in pairs], ["T1 R1C2", "T2 R1C2"])
        self.assertEqual(pairs[0][2:], ("-12", "12"))
        self.assertEqual(
            difference("-12", "12"), ["<mark>-</mark>12", "<mark>∅</mark>12"]
        )

        table["cells"][0][1]["status"] = "typography"
        self.assertEqual(list(conflicts([table])), [])
        self.assertEqual(len(list(conflicts([table], include_typography=True))), 1)

    def test_only_new_spaces_between_letters_are_candidates(self):
        self.assertTrue(added_word_spaces("one twoandthree", "one two and three"))
        for pdf, ocr in [
            ("12", "1 2"),
            ("-1", "- 1"),
            ("a b", "ab"),
            ("a bc", "ab c"),
            ("12kg", "12 kg"),
            ("1.20", "1. 20"),
            ("we're", "we' re"),
            ("AB", "a b"),
            ("A²", "A 2"),
            ("same", "same"),
        ]:
            self.assertFalse(added_word_spaces(pdf, ocr))

    @patch("review_cells.local")
    def test_require_both_full_cell_checks_before_skipping(self, run):
        def png(_):
            return bytes(16) + struct.pack(">II", 300, 500)

        bounds = [[0, 0.5], [1, 0.5]]
        item = ("R1C1", bounds, "fineart", "fine art")
        sign = ("R1C2", bounds, "-1", "1")

        def words():
            return [(0.2, 0.2, "ﬁne"), (0.7, 0.2, "art"), (0.7, 0.9, "outside")]

        run.return_value = b"fine art"
        self.assertIsNone(render(1, [item], png, read_words=words))
        mixed = render(1, [item, sign], png, read_words=words)
        self.assertNotIn("R1C1", mixed)
        self.assertIn('id="cell1" data-label="R1C2"', mixed)
        self.assertIn("R1C1", render(1, [item], png))
        run.reset_mock()
        self.assertIn("R1C1", render(1, [item], png, read_words=lambda: []))
        run.assert_not_called()
        run.return_value = b"fineart"
        self.assertIn("R1C1", render(1, [item], png, read_words=words))
        run.side_effect = FileNotFoundError
        self.assertIn("R1C1", render(1, [item], png, read_words=words))

    def test_source_data_is_not_markup_and_script_is_pinned(self):
        def png(_):
            return bytes(16) + struct.pack(">II", 300, 500)

        html = render(
            1, [("R1C2", [[0, 0], [1, 1]], "<script>alert(1)</script>", "1")], png
        )
        self.assertEqual(html.count("<script>"), 1)
        self.assertNotIn("<script>alert", html)
        self.assertEqual(html.count('type="radio"'), 4)
        script = html.split("<script>")[1].split("</script>")[0]
        self.assertIn(
            "sha256-" + b64encode(sha256(script.encode()).digest()).decode(), html
        )
        self.assertNotIn("localStorage", html)
        self.assertIn("default-src 'none'", html)
        with self.assertRaises(ValueError):
            render(1, [], png)
