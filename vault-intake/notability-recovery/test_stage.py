import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import stage


def record(original, sha, note, title="", text="", searchable=None):
    return {
        "original": original,
        "sha256": sha,
        "title": title,
        "text": text,
        "searchable": searchable,
        "topic": "Needs review",
        "sources": [{"note": note}],
    }


class StageTest(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.home = Path(t.name).resolve()
        self.review = self.home / "review"
        self.review.mkdir()
        self.vault = self.home / "Vault"
        (self.vault / stage.STAGING.parent).mkdir(parents=True)

    def manifest(self, records):
        p = self.review / "manifest.json"
        p.write_text(
            json.dumps(
                {
                    "schema": 1,
                    "assets": records,
                    "notebooks": [{"note": r["sources"][0]["note"]} for r in records],
                }
            )
        )
        return p

    def fixture(self, name, body):
        p = self.review / name
        p.write_bytes(body)
        return hashlib.sha256(body).hexdigest()

    def test_only_eligible_pdfs_and_existing_hashes_are_reused(self):
        body = b"%PDF-1.7\nfixture"
        checksum = self.fixture("original.pdf", body)
        doc = record("original.pdf", checksum, "A.note", "Chapter review")
        media = record("raw.jpg", "not used", "B.note")
        gated = record("restricted.pdf", "not used", "C.note", "Zugangsdaten")
        rows, pending, reasons = stage.read_group(
            "School/Science", self.manifest([doc, media, gated])
        )
        self.assertEqual(pending, ["B", "C"])
        self.assertEqual(
            reasons, {"no verified PDF variant": 1, "document-access review": 1}
        )
        existing = self.vault / "Archive/current.pdf"
        existing.parent.mkdir()
        existing.write_bytes(body)
        stage.plan(self.vault, rows)
        self.assertEqual(
            (rows[0].action, rows[0].vault_path), ("link", "Archive/current.pdf")
        )
        self.assertFalse((self.vault / stage.STAGING).exists())

    def test_apply_copies_pdfs_and_connects_subject_index(self):
        body = b"%PDF-1.7\nfixture"
        checksum = self.fixture("original.pdf", body)
        group = "School/Science"
        a, pending, held = stage.read_group(
            group,
            self.manifest(
                [record("original.pdf", checksum, "A.note", "Chapter review")]
            ),
        )
        stage.plan(self.vault, a)
        stage.apply(self.vault, a, {group: (pending, held)})
        self.assertEqual((self.vault / a[0].vault_path).read_bytes(), body)
        self.assertIn(
            "Notability - Science",
            (self.vault / stage.STAGING / (stage.HUB + ".md")).read_text(),
        )
        with self.assertRaises(ValueError):
            stage.apply(self.vault, a, {group: (pending, held)})

    def test_searchable_variant_must_be_a_pdf_and_pass_the_text_gate(self):
        self.fixture("fake.jpg", b"%PDF-like")
        bad = record("photo.jpg", "a", "A.note", "Exercise one", searchable="fake.jpg")
        with self.assertRaisesRegex(ValueError, "PDF documents only"):
            stage.read_group("School/Science", self.manifest([bad]))
        self.fixture("scan.pdf", b"%PDF-1.7\nfixture")
        bad["searchable"] = "scan.pdf"
        with patch.object(stage, "command", return_value=b"bad layer"):
            with self.assertRaisesRegex(ValueError, "text check"):
                stage.read_group("School/Science", self.manifest([bad]))


if __name__ == "__main__":
    unittest.main()
