"""Where the ledger, the statements and the dashboard note live."""

import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from ledger_store import default_ledger_dir, note_path, records_dir


class LocationTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.data, self.vault = self.root / "data", self.root / "vault"

    def environment(self, **values):
        clean = {k: v for k, v in os.environ.items() if not k.startswith("SJEL_")}
        return patch.dict(os.environ, clean | values, clear=True)

    def test_main_ledger_is_outside_the_vault_and_statements_stay_in_it(self):
        with self.environment():
            ledger = default_ledger_dir()
            self.assertNotIn("Mobile Documents", str(ledger))
            self.assertEqual(records_dir(ledger).parts[-2:], ("Areas", "Finance"))
            self.assertIn("Mobile Documents", str(note_path(ledger)))

    def test_overrides(self):
        with self.environment(
            SJEL_FINANCE_DATA=str(self.data), SJEL_VAULT=str(self.vault)
        ):
            self.assertEqual(default_ledger_dir(), self.data)
            finance = self.vault / "Areas/Finance"
            self.assertEqual(records_dir(self.data), finance)
            self.assertEqual(note_path(self.data), finance / "Ledger/Ledger.md")

    def test_a_test_vault_never_falls_back_to_the_real_ledger(self):
        with self.environment(SJEL_VAULT=str(self.vault)):
            with self.assertRaisesRegex(ValueError, "SJEL_FINANCE_DATA"):
                default_ledger_dir()

    def test_a_separate_ledger_keeps_everything_beside_it(self):
        with self.environment(SJEL_VAULT=str(self.vault)):
            other = self.root / "Finance/Ledger"
            self.assertEqual(records_dir(other), other.parent)
            self.assertEqual(note_path(other), other / "Ledger.md")
