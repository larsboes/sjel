from contextlib import redirect_stdout, redirect_stderr
from hashlib import sha256
import io
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import collection


class CollectionTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name).resolve()
        self.root = self.base / "source"
        self.root.mkdir()
        self.other = self.base / "Backup" / "Archive"
        self.other.mkdir(parents=True)
        self.output = self.base / "inventory.jsonl"
        self.args = ["--root", f"first={self.root}", "--root", f"second={self.other}"]

    def scan(self, *args, expected=0):
        with redirect_stdout(io.StringIO()) as summary:
            status = collection.main([*self.args, "--output", str(self.output), *args])
        self.assertEqual(status, expected)
        rows = [json.loads(line) for line in self.output.read_text().splitlines()]
        return rows, json.loads(summary.getvalue())

    def test_hash_once_and_recheck_changes(self):
        path = self.root / "paper.PDF"
        path.write_bytes(b"one")
        os.link(path, self.other / "a\tcopy.pdf")
        rows, summary = self.scan()
        self.assertEqual(summary, {"hashed": 1, "reused": 1, "ready": 2})
        self.assertEqual([row["root"] for row in rows], ["first", "second"])
        self.assertEqual(rows[1]["path"], "a\tcopy.pdf")
        self.assertEqual(rows[1]["bytes"], 3)
        self.assertEqual(rows[0]["sha256"], sha256(b"one").hexdigest())
        self.assertEqual(self.output.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.scan()[1], {"reused": 2, "ready": 2})
        path.write_bytes(b"two")
        self.assertEqual(self.scan()[0][0]["sha256"], sha256(b"two").hexdigest())
        path.unlink()
        self.assertEqual(len(self.scan()[0]), 1)

    def test_boundaries_and_new_hold_on_resume(self):
        for folder in (
            "Backup",
            "People",
            "Credentials",
            "_Secrets",
            "confidential",
            "Omit",
            "Wait",
        ):
            nested = self.root / folder
            nested.mkdir()
            (nested / "hidden.pdf").touch()
        (self.root / "Paßwort.pdf").touch()
        (self.root / "source.PDF").touch()
        (self.root / "link.pdf").symlink_to(self.root / "source.PDF")
        (self.root / "dir").symlink_to(self.other)
        (self.root / ".missing.pdf.icloud").touch()
        for suffix in ("docx", "png", "csv", "exe"):
            (self.root / f"sample.{suffix}").touch()
        rows, counts = self.scan("--exclude", "omit", "--hold", "FIRST/Wait")
        self.assertEqual(counts["protected"], 5)
        self.assertEqual(counts["skipped"], 5)
        self.assertEqual(counts["held"], 1)
        self.assertEqual(counts["ready"], 4)
        self.assertTrue(all("/" not in row["path"] for row in rows))
        rows, _ = self.scan("--hold", "first/*.pdf")
        self.assertFalse(
            any(row["sha256"] for row in rows if row["path"].endswith(".PDF"))
        )

    def test_dataless_and_file_replaced_after_hash(self):
        path = self.root / "test.pdf"
        path.touch()
        with patch("collection.is_dataless", return_value=True):
            self.assertEqual(self.scan()[0][0]["reason"], "dataless")
        original = collection.compare.fingerprint

        def replace(path, info):
            result = original(path, info)
            path.write_bytes(b"changed")
            return result

        with patch("collection.compare.fingerprint", replace):
            rows, counts = self.scan(expected=1)
        self.assertEqual(counts["error"], 1)
        self.assertEqual(rows[0]["sha256"], "")

    def test_interrupt_and_resume(self):
        for name in ("a.pdf", "b.pdf"):
            (self.root / name).touch()
        original = collection.compare.fingerprint

        def interrupt(path, info):
            if path.name == "b.pdf":
                raise KeyboardInterrupt
            return original(path, info)

        with (
            patch("collection.compare.fingerprint", interrupt),
            self.assertRaises(KeyboardInterrupt),
        ):
            self.scan()
        self.assertFalse(self.output.exists())
        partial = self.base / "inventory.jsonl.partial"
        with partial.open("a") as log:
            log.write('{"vers')
        self.assertEqual(self.scan()[1], {"reused": 1, "hashed": 1, "ready": 2})
        self.assertFalse(partial.exists())

    def test_refuse_unsafe_inputs_and_destinations(self):
        link = self.base / "link"
        link.symlink_to(self.root)
        for option in (
            "other",
            f"FIRST={self.other}",
            f"alias={link}",
            f"overlap={self.root}",
            f"x={self.base}/People",
        ):
            with (
                self.subTest(option=option),
                redirect_stderr(io.StringIO()),
                self.assertRaises(SystemExit),
            ):
                self.scan("--root", option)
        unrelated = self.base / "unrelated"
        unrelated.write_text("unchanged")
        unrelated.chmod(0o600)
        hardlink = self.base / "hardlink.partial"
        os.link(unrelated, hardlink)
        for target in (
            self.root / "manifest",
            unrelated,
            self.base / "hardlink",
            link / "manifest",
        ):
            with (
                self.subTest(target=target),
                redirect_stderr(io.StringIO()),
                self.assertRaises(SystemExit),
            ):
                self.scan("--output", str(target))
        self.assertEqual(unrelated.read_text(), "unchanged")

    def test_existing_unrelated_checkpoint_survives(self):
        partial = self.base / "inventory.jsonl.partial"
        partial.write_text("unrelated")
        partial.chmod(0o600)
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            self.scan()
        self.assertEqual(partial.read_text(), "unrelated")
        self.assertFalse(self.output.exists())
