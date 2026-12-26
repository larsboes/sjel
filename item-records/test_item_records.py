import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import item_records

HERE = Path(__file__).parent
NOTE = """---
type: item
categories: ["[[Items]]"]
status: owned
brand: Acme
price_eur: 19.99
purchased_at: 2026-01-02
quick_dry: true
width_cm: 24
trip_types: [city, all]
sku:
cover: [[lamp.jpg]]
---
Text
"""


class ItemRecordsTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.vault = Path(temp.name) / "vault"
        self.records = Path(temp.name) / "Gear"
        self.items = self.vault / "Atlas/Items"
        self.items.mkdir(parents=True)
        (self.items / "Prüflampe.md").write_text(NOTE)
        (self.items / "Items.md").write_text("---\ntype: moc\n---\n")

    def run_tool(self, action, **extra):
        env = {
            **os.environ,
            "SJEL_VAULT": str(self.vault),
            "SJEL_ITEM_RECORDS": str(self.records),
            **extra,
        }
        return subprocess.run(
            [sys.executable, str(HERE / "item_records.py"), action],
            env=env,
            capture_output=True,
            text=True,
        )

    def test_the_layout_is_the_one_swift_writes(self):
        sample = (HERE / "sample.json").read_text()
        self.assertEqual(item_records.dump(json.loads(sample)), sample)

    def test_preview_writes_nothing(self):
        result = self.run_tool("preview")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("1 items, 9 values", result.stdout)
        self.assertFalse(self.records.exists())

    def test_create_keeps_the_note_and_existing_records(self):
        self.assertEqual(self.run_tool("create").returncode, 0)
        path = self.records / "Prüflampe.json"
        saved = json.loads(path.read_text())
        self.assertEqual(saved["fields"]["price_eur"], 19.99)
        self.assertEqual(saved["fields"]["purchased_at"], "2026-01-02")
        self.assertEqual(saved["fields"]["cover"], "[[lamp.jpg]]")
        self.assertNotIn("type", saved["fields"])
        self.assertEqual((self.items / "Prüflampe.md").read_text(), NOTE)
        saved["fields"]["brand"] = "Beta"
        path.write_text(json.dumps(saved))
        result = self.run_tool("create")
        self.assertEqual(result.returncode, 1)
        self.assertIn("brand: note 'Acme', record 'Beta'", result.stdout)
        self.assertEqual(json.loads(path.read_text())["fields"]["brand"], "Beta")
        self.assertEqual([p.name for p in self.records.iterdir()], ["Prüflampe.json"])

    def test_compare_names_what_is_missing_or_broken(self):
        self.run_tool("create")
        (self.records / "Prüflampe.json").write_text("{")
        (self.items / "Broken.md").write_text("---\ntype: [\n---\n")
        result = self.run_tool("compare")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Prüflampe: unreadable record", result.stdout)
        self.assertIn("Broken: ", result.stdout)

    def test_no_create_with_default_paths(self):
        for overrides in [
            {"SJEL_VAULT": "", "SJEL_ITEM_RECORDS": ""},
            {"SJEL_VAULT": ""},
        ]:
            result = self.run_tool("create", **overrides)
            self.assertEqual(result.returncode, 1)
            self.assertIn("Gear lives in Sjel", result.stderr)
        self.assertFalse(self.records.exists())

    def test_a_test_vault_needs_its_own_records(self):
        result = self.run_tool("create", SJEL_ITEM_RECORDS="")
        self.assertIn("set SJEL_ITEM_RECORDS", result.stderr)


if __name__ == "__main__":
    unittest.main()
