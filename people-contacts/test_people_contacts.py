"""Synthetic records and a temporary export. No access to live People or Contacts."""

import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import people_contacts as pc


class PeopleContactsTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(mock.patch.object(pc, "STATE", root / "state"))
        self.out = self.enterContext(contextlib.redirect_stdout(io.StringIO()))
        self.person = {
            "name": "Ana Maria, Jr.",
            "id": "one",
            "revision": "r1",
            "fields": {
                "phones": ["+49 151 0000"],
                "emails": ["a@example.org"],
                "birthday": "1990-05-01",
                "summary": "Private prose",
            },
        }
        self.api = self.enterContext(
            mock.patch.object(pc, "records", return_value=[self.person])
        )

    def test_preview_removes_nothing_and_export_only_holds_contact_data(self):
        pc.export()
        card = (pc.STATE / "people.vcf").read_text()
        self.assertIn("FN:Ana Maria\\, Jr.", card)
        self.assertIn("N:Jr.;Ana Maria\\,;;;", card)
        self.assertIn("BDAY:1990-05-01", card)
        manifest = pc.STATE / "exported.json"
        self.assertNotIn("Private prose", manifest.read_text() + card)
        self.assertEqual(
            json.loads(manifest.read_text())["Ana Maria, Jr..md"]["id"], "one"
        )
        for path in pc.STATE.iterdir():
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.api.reset_mock()
        pc.strip(False)
        self.api.assert_called_once_with()
        self.assertNotIn("Ana", self.out.getvalue())

    def test_confirm_checks_identity_values_and_current_revision(self):
        pc.export()
        self.person["id"] = "other"
        self.api.reset_mock()
        pc.strip(True)
        self.api.assert_called_once_with()
        self.person.update(id="one", revision="r2")
        self.person["fields"]["emails"] = ["new@example.org"]
        self.api.side_effect = [[self.person], {"changed": 1, "batch": "undo"}]
        pc.strip(True)
        self.api.assert_called_with(
            [
                {
                    "id": "one",
                    "revision": "r2",
                    "values": {"remove_contact_fields": ["phones", "birthday"]},
                }
            ]
        )

    def test_old_manifest_cannot_authorize_cleanup(self):
        pc.STATE.mkdir()
        (pc.STATE / "exported.json").write_text('{"old.md": {"phones": ["123"]}}')
        with self.assertRaises(SystemExit):
            pc.strip(True)
        self.api.assert_not_called()

    def test_export_refuses_ambiguous_names_and_multiline_values(self):
        self.api.return_value = [self.person, {**self.person, "id": "two"}]
        with self.assertRaises(SystemExit):
            pc.export()
        self.person["fields"]["phones"] = ["123\n456"]
        with self.assertRaises(SystemExit):
            pc.export()
        self.assertFalse(pc.STATE.exists())


if __name__ == "__main__":
    unittest.main()
