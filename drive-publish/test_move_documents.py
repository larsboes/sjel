"""Offline tests for moving documents. Temporary vaults and a fake Drive that reads the synced folder."""

from __future__ import annotations

import io
import json
import shutil
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import drive_publish as dp
import move_documents as md

LEASE = "Areas/Home/2031/2031-04-01 Lease (signed).pdf"
HUB = """---
type: record
datei: "[[Areas/Home/2031/2031-04-01 Lease (signed).pdf]]"
---

- [[Areas/Home/2031/2031-04-01 Lease (signed).pdf#page=3|Lease]], and [[Guide.pdf]].
- [the guide](<Undated/Guide.pdf>), [again](Undated/Guide.pdf#page=2)
- | [[Guide.pdf\\|Table link]] |
- ![[plan.png]] and [[Areas/Home/Home|Home]] and [web](https://example.org/Guide.pdf)
"""


class FakeDrive:
    """Lists the synced folder. An ID is the path, and `late` names have not arrived."""

    def __init__(self, documents: Path) -> None:
        self.documents = documents
        self.late: set[str] = set()

    def __call__(self, args: list[str]) -> dict:
        parent = args[args.index("--parent") + 1]
        folder = self.documents / parent.removeprefix("root").removeprefix(":")
        files = []
        for path in sorted(folder.iterdir()):
            if path.name in self.late:
                continue
            entry = {
                "name": path.name,
                "id": f"root:{path.relative_to(self.documents)}",
            }
            if path.is_file():
                entry["md5Checksum"] = md.digest(path, "md5")
            files.append(entry)
        return {"files": files}


class MoveDocuments(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.vault, self.documents = root / "Vault", root / "Documents"
        self.plans, self.state = root / "plans", root / "state"
        self.trashed: list[str] = []
        for folder in (self.documents, self.plans):
            folder.mkdir()
        self.write(LEASE, "lease")
        self.write("Areas/Home/Undated/Guide.pdf", "guide")
        self.write("Areas/Home/Assets/plan.png", "picture")
        self.write("Areas/Home/Home.md", HUB)
        (self.plans / "Plan.md").write_text(
            "[Lease](obsidian://open?vault=Vault&file=Areas%2FHome%2F2031%2F2031-04-01%20Lease%20%28signed%29.pdf)\n"
            "[Other](obsidian://open?vault=Old&file=Areas%2FHome%2FUndated%2FGuide.pdf)\n"
        )
        config = root / "config.json"
        config.write_text(
            json.dumps(
                {"documents_folder_id": "root", "link_folders": [str(self.plans)]}
            )
        )
        for module in (dp, md):
            patcher = patch.object(module, "CONFIG", config)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.drive = FakeDrive(self.documents)

    def write(self, name: str, text: str) -> None:
        path = self.vault / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def trash(self, path: Path) -> None:
        self.trashed += sorted(p.name for p in path.rglob("*") if p.is_file())
        shutil.rmtree(path)

    def run_it(self, *more: str) -> tuple[int, str]:
        args = dp.build_parser().parse_args(
            [
                "documents",
                "Areas/Home",
                f"--vault={self.vault}",
                f"--documents={self.documents}",
                f"--state-dir={self.state}",
                *more,
            ]
        )
        out = io.StringIO()
        code = md.cmd_documents(args, self.drive, out, self.trash, lambda _: None)
        return code, out.getvalue()

    def test_a_dry_run_changes_nothing(self) -> None:
        code, text = self.run_it()
        self.assertEqual(code, 0)
        self.assertIn("2 documents go to", text)
        self.assertIn("plan.png: the note Home shows it", text)
        self.assertEqual(list(self.documents.iterdir()), [])
        self.assertEqual((self.vault / "Areas/Home/Home.md").read_text(), HUB)

    def test_moves_the_originals_and_leads_every_link_to_drive(self) -> None:
        code, _ = self.run_it("--write")
        self.assertEqual(code, 0)
        self.assertEqual(
            (self.documents / "Home/2031/2031-04-01 Lease (signed).pdf").read_text(),
            "lease",
        )
        self.assertEqual(len(self.trashed), 2)
        self.assertFalse((self.vault / "Areas/Home/2031").exists())
        self.assertTrue((self.vault / "Areas/Home/Assets/plan.png").exists())
        lease = md.drive_url("root:Home/2031/2031-04-01 Lease (signed).pdf")
        guide = md.drive_url("root:Home/Undated/Guide.pdf")
        text = (self.vault / "Areas/Home/Home.md").read_text()
        self.assertIn(f'datei: "{lease}"\n', text)
        self.assertIn(
            f'- [Lease]({lease} "Home/2031/2031-04-01 Lease (signed).pdf") (page 3), and [Guide]({guide} ',
            text,
        )
        self.assertIn(f"[the guide]({guide} ", text)
        self.assertIn('"Home/Undated/Guide.pdf") (page 2)', text)
        self.assertIn(f"| [Table link]({guide} ", text)
        self.assertIn(
            "![[plan.png]] and [[Areas/Home/Home|Home]] and [web](https://example.org/Guide.pdf)",
            text,
        )
        plan = (self.plans / "Plan.md").read_text()
        self.assertIn(f"[Lease]({lease} ", plan)
        self.assertIn("vault=Old", plan)
        kept = list((self.state / "documents-before").rglob("Home.md"))
        self.assertEqual([p.read_text() for p in kept], [HUB])

    def test_keeps_everything_until_drive_has_each_file(self) -> None:
        self.drive.late = {"Guide.pdf"}
        code, text = self.run_it("--write")
        self.assertEqual(code, 1)
        self.assertIn("Drive holds 1 of 2", text)
        self.assertEqual(self.trashed, [])
        self.assertEqual((self.vault / "Areas/Home/Home.md").read_text(), HUB)
        self.drive.late = set()
        self.assertEqual(self.run_it("--write")[0], 0)
        self.assertEqual(len(self.trashed), 2)

    def test_says_where_the_originals_are_when_the_trash_refuses(self) -> None:
        with patch.object(self, "trash", side_effect=OSError):
            code, text = self.run_it("--write")
        self.assertEqual(code, 0)
        self.assertIn("The originals are in", text)
        self.assertEqual(
            [p.read_text() for p in self.state.glob(f"Home from*/{LEASE}")], ["lease"]
        )

    def test_stops_when_another_file_has_the_place(self) -> None:
        place = self.documents / "Home/Undated/Guide.pdf"
        place.parent.mkdir(parents=True)
        place.write_text("something else")
        with self.assertRaises(dp.PublishError):
            self.run_it("--write")
        self.assertEqual(place.read_text(), "something else")
        self.assertEqual(self.trashed, [])

    def test_stops_when_a_name_means_several_files(self) -> None:
        self.write("Library/Guide.pdf", "another guide")
        self.assertIn("unclear Home.md", self.run_it()[1])
        with self.assertRaises(dp.PublishError):
            self.run_it("--write")
        self.assertEqual(self.trashed, [])

    def test_keeps_a_table_that_a_block_in_a_note_uses(self) -> None:
        self.write("Areas/Home/Costs/2031.csv", "month,cost")
        self.write("Areas/Home/Assets/tool.html", "<p>")
        self.write(
            "Areas/Home/Costs.md",
            "> ```chart\n> data: ./Costs/2031.csv\n> ```\n\n"
            "```page\nfile: Areas/Home/Assets/tool.html\n```\n",
        )
        _, text = self.run_it()
        self.assertIn("2031.csv: the note Costs uses it", text)
        self.assertIn("tool.html: the note Costs uses it", text)
        self.assertIn("2 documents go to", text)

    def test_skips_what_a_pattern_names_and_what_a_canvas_shows(self) -> None:
        self.write("Board.canvas", json.dumps({"nodes": [{"file": LEASE}]}))
        _, text = self.run_it("--skip=*/Undated/*")
        self.assertIn("the canvas Board.canvas shows it", text)
        self.assertIn("Guide.pdf: skipped by --skip", text)
        self.assertIn("0 documents go to", text)


if __name__ == "__main__":
    unittest.main()
