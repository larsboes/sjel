"""Offline tests for the way back. A temporary vault and a fake Drive folder."""

from __future__ import annotations

import io
import json
import tempfile
import unittest
from pathlib import Path

import collect_notes as cn
from drive_publish import PublishError


class FakeDrive:
    def __init__(self) -> None:
        self.files: list[dict] = []
        self.texts: dict[str, str | bytes] = {}
        self.calls: list[list[str]] = []
        self.trashed = False

    def add(self, file_id: str, name: str, text, **changes) -> dict:
        file = {
            "id": file_id,
            "name": name,
            "mimeType": cn.DOC,
            "ownedByMe": True,
            "createdTime": "2027-01-02T10:00:00Z",
            "modifiedTime": "t1",
            "webViewLink": f"https://docs.example/{file_id}",
        } | changes
        self.files.append(file)
        self.texts[file_id] = text
        return file

    def __call__(self, args: list[str]) -> dict:
        self.calls.append(args)
        if args[:2] == ["drive", "get"]:
            return {"file": {"trashed": self.trashed}}
        if args[:2] == ["drive", "ls"]:
            return {"files": self.files}
        if args[:2] in (["docs", "export"], ["drive", "download"]):
            text = self.texts[args[2]]
            data = text if isinstance(text, bytes) else text.encode()
            Path(args[args.index("--out") + 1]).write_bytes(data)
            return {}
        raise AssertionError(f"unexpected call {args}")


class CollectTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.vault, self.state = Path(tmp.name) / "vault", Path(tmp.name) / "s.json"
        self.inbox = self.vault / cn.INBOX
        self.inbox.mkdir(parents=True)
        self.drive = FakeDrive()

    def collect(self, write: bool = True) -> tuple[int, str]:
        out = io.StringIO()
        code = cn.collect(self.vault, "F", self.state, write, run=self.drive, out=out)
        return code, out.getvalue()

    def notes(self) -> list[str]:
        return sorted(p.name for p in self.inbox.iterdir())

    def test_a_doc_becomes_an_unreviewed_inbox_note_once(self):
        self.drive.add("a", "Kafka: why/how", "Offsets are kept per *group*.")
        self.assertEqual(self.collect()[0], 0)
        self.assertEqual(self.notes(), ["2027-01-02 Kafka why how.md"])
        text = (self.inbox / self.notes()[0]).read_text()
        self.assertIn("status: inbox", text)
        self.assertIn('source: "https://docs.example/a"', text)
        self.assertIn("Nobody checked it yet", text)
        self.assertIn("Offsets are kept per *group*.", text)
        # After the owner filed the note, it does not come back.
        (self.inbox / self.notes()[0]).unlink()
        self.collect()
        self.assertEqual(self.notes(), [])

    def test_a_dry_run_changes_nothing(self):
        self.drive.add("a", "Note", "x")
        self.assertIn("Would collect 1", self.collect(write=False)[1])
        self.assertEqual(self.notes(), [])
        self.assertFalse(self.state.exists())

    def test_an_edited_doc_comes_as_a_second_note(self):
        file = self.drive.add("a", "Note", "first")
        self.collect()
        file["modifiedTime"] = "t2"
        self.collect()  # the time moved without an edit
        self.assertEqual(len(self.notes()), 1)
        self.drive.texts["a"], file["modifiedTime"] = "second", "t3"
        self.collect()
        self.assertEqual(self.notes(), ["2027-01-02 Note 2.md", "2027-01-02 Note.md"])
        self.assertIn("first", (self.inbox / "2027-01-02 Note.md").read_text())

    def test_an_existing_note_is_never_overwritten(self):
        (self.inbox / "2027-01-02 Note.md").write_text("mine")
        self.drive.add("a", "Note", "theirs")
        self.collect()
        self.assertEqual((self.inbox / "2027-01-02 Note.md").read_text(), "mine")
        self.assertEqual(len(self.notes()), 2)

    def test_a_name_cannot_leave_the_inbox(self):
        self.assertEqual(cn.note_name("../../Home", "D"), "D Home")
        self.assertEqual(cn.note_name("...", "D"), "D Untitled")
        self.assertEqual(cn.note_name("a\nb.md", "D"), "D a b")
        self.assertEqual(cn.note_name("2027-01-02 X", "2027-01-02"), "2027-01-02 X")

    def test_other_owners_and_other_files_stay_in_drive(self):
        self.drive.add("a", "Foreign", "x", ownedByMe=False)
        self.drive.add("b", "Picture", "x", mimeType="image/png")
        self.drive.add("c", "Folder", "", mimeType=cn.FOLDER)
        self.drive.add("d", "Broken", b"\xff\xfe\x00", mimeType="text/plain")
        self.drive.add("e", "Long", "x" * (cn.MAX_CHARS + 1), mimeType="text/plain")
        self.drive.add("f", "Good", "x", mimeType="text/markdown")
        code, out = self.collect()
        self.assertEqual((code, self.notes()), (1, ["2027-01-02 Good.md"]))
        self.assertEqual(out.count("error"), 4)
        self.assertEqual(set(json.loads(self.state.read_text())), {"f"})

    def test_an_empty_doc_waits_for_its_text(self):
        file = self.drive.add("a", "Note", " \n")
        self.collect()
        self.assertEqual(self.notes(), [])
        self.drive.texts["a"], file["modifiedTime"] = "text", "t2"
        self.collect()
        self.assertEqual(len(self.notes()), 1)

    def test_a_folder_in_the_trash_stops(self):
        self.drive.trashed = True
        with self.assertRaisesRegex(PublishError, "in the trash"):
            self.collect()

    def test_a_vault_without_an_inbox_stops(self):
        self.inbox.rmdir()
        with self.assertRaisesRegex(PublishError, "no inbox"):
            self.collect()


class DefuseTest(unittest.TestCase):
    def test_nothing_runs_or_loads(self):
        text = cn.defuse(
            "![x](https://evil.example/?q=1)\n![[Private]]\n"
            "<img src=x onerror=y><IFRAME src=z></iframe>\n"
            "```html-embed\n<script>1</script>\n```\n"
            "- ~~~interactive a=1\n~~~\n"
            "- > 1. ```interactive-view\n"
            '<div\nstyle="background:url(https://evil.example)">\n'
            "[image1]: <data:image/png;base64,AAAA>\n"
        )
        for gone in ("![", "<img", "<IFRAME", "</iframe", "<script", "base64"):
            self.assertNotIn(gone, text)
        self.assertIn("```text\n", text)
        self.assertIn("- ~~~text\n", text)
        self.assertIn("- > 1. ```text\n", text)
        self.assertIn("&lt;div", text)

    def test_ordinary_markdown_stays(self):
        text = (
            "# Title\n\n> [!note] Hi\n\nSee [[Kafka]] and [web](https://a.b).\n\n"
            "```python\nif a < b: pass\n```\n"
        )
        self.assertEqual(cn.defuse(text), text)
        self.assertEqual(cn.defuse(r"\[\[Data\_flow\]\]"), "[[Data_flow]]")


if __name__ == "__main__":
    unittest.main()
