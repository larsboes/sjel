"""Where the ledger, the statements and the dashboard note live."""

import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from ledger_store import default_ledger_dir, note_path, records_dir
from scalable_fetch import default_out


class LocationTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.data, self.vault = self.root / "data", self.root / "vault"

    def environment(self, **values):
        clean = {k: v for k, v in os.environ.items() if not k.startswith("SJEL_")}
        return patch.dict(os.environ, clean | values, clear=True)

    def test_ledger_and_statements_are_outside_the_vault_and_the_note_is_in_it(self):
        with self.environment():
            ledger = default_ledger_dir()
            self.assertNotIn("Mobile Documents", str(ledger))
            self.assertEqual(records_dir(ledger), Path.home() / "Documents/Finance")
            self.assertIn("Mobile Documents", str(note_path(ledger)))

    def test_overrides(self):
        with self.environment(
            SJEL_FINANCE_DATA=str(self.data), SJEL_VAULT=str(self.vault)
        ):
            self.assertEqual(default_ledger_dir(), self.data)
            self.assertTrue(records_dir(self.data).is_relative_to(self.data))
            self.assertEqual(
                note_path(self.data), self.vault / "Areas/Finance/Ledger/Ledger.md"
            )
        with self.environment(
            SJEL_FINANCE_DATA=str(self.data), SJEL_DOCUMENTS=str(self.root)
        ):
            self.assertEqual(records_dir(self.data), self.root / "Finance")
            self.assertEqual(default_out(), self.root / "Finance/Statements/Scalable")

    def test_a_test_vault_never_falls_back_to_the_real_ledger(self):
        with self.environment(SJEL_VAULT=str(self.vault)):
            with self.assertRaisesRegex(ValueError, "SJEL_FINANCE_DATA"):
                default_ledger_dir()

    def test_a_separate_ledger_keeps_everything_beside_it(self):
        with self.environment(SJEL_VAULT=str(self.vault)):
            other = self.root / "Finance/Ledger"
            self.assertEqual(records_dir(other), other.parent)
            self.assertEqual(note_path(other), other / "Ledger.md")
