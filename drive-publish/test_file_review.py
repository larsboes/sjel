"""Reviewed copy and Drive link checks with local fixtures only."""

import io
import json
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

import file_review as review


class ReviewedFiles(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.docs = self.root / "Documents"
        self.docs.mkdir()
        self.source = self.root / "scan.pdf"
        self.source.write_bytes(b"fixture")
        self.target = self.docs / "Home" / "contract.pdf"
        self.plan = self.root / "plan.json"
        self.report = self.root / "map.json"
        self.item = dict(
            source=str(self.source),
            target="Home/contract.pdf",
            sha256=review.digest(self.source),
            reviewed=True,
        )
        self.run_drive = self.enterContext(patch.object(review.subprocess, "run"))
        self.enterContext(patch.object(review, "config_folder_id", return_value="root"))

    def invoke(self, *args, rows=None):
        self.plan.write_text(json.dumps(rows or [self.item]))
        with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            return review.main([str(self.plan), "--documents", str(self.docs), *args])

    def test_preview_copy_replay(self):
        self.assertEqual(self.invoke(), 0)
        self.assertFalse(self.target.parent.exists())
        self.assertEqual(self.invoke("--write"), 0)
        self.assertEqual(self.target.read_bytes(), self.source.read_bytes())
        self.assertFalse(self.target.samefile(self.source))
        inode = self.target.stat().st_ino
        self.assertEqual(self.invoke("--write"), 0)
        self.assertEqual(self.target.stat().st_ino, inode)
        self.run_drive.assert_not_called()

    def test_private_plan(self):
        self.plan_for_original()
        self.root.chmod(0o755)
        self.plan.chmod(0o644)
        self.assertEqual(self.invoke("--write"), 1)
        self.plan.chmod(0o600)
        self.assertEqual(self.invoke(), 0)
        self.plan = self.docs / "plan.json"
        self.plan_for_original().chmod(0o600)
        self.assertEqual(self.invoke("--write"), 1)
        self.assertFalse(self.target.exists())

    def identity_item(self):
        source = self.root / "Identity" / "Fu\u0308hrungszeugnis.pdf"
        source.parent.mkdir()
        source.write_bytes(b"%PDF-1.7\nsynthetic fixture\n%%EOF\n")
        return self.item | dict(
            source=str(source),
            sha256=review.digest(source),
            identity_approved=True,
            target="Identity/2031/Führungszeugnis.pdf",
        )

    def test_identity_requires_separate_approval(self):
        item = self.identity_item()
        target = self.docs / item["target"]
        self.assertEqual(self.invoke("--write", rows=[item]), 1)
        self.assertEqual(self.invoke("--approved-identity", rows=[item]), 0)
        self.assertFalse(target.exists())
        for _ in range(2):
            self.assertEqual(
                self.invoke("--approved-identity", "--write", rows=[item]), 0
            )
        self.assertEqual(target.read_bytes(), Path(item["source"]).read_bytes())
        self.run_drive.assert_not_called()

    def test_identity_preflight_rejects_mixed_plans_and_restricted_paths(self):
        item = self.identity_item()
        second = item | {"target": "Identity/Reisepass.pdf"}
        missing = second.copy()
        del missing["identity_approved"]
        for other in (
            self.item,
            missing,
            second | {"reviewed": False},
            second | {"identity_approved": 1},
            second | {"identity_approved": False},
            second | {"target": "Travel/Passport.pdf"},
            second | {"target": "Identity/Passport.png"},
            second | {"target": "Identity/../Passport.pdf"},
            second | {"target": "Identity/PIN-Brief.pdf"},
            second | {"target": "Identity/Personalausweis-Aktivierungscode.pdf"},
            second | {"target": "Identity/Passwo\u0308rter.pdf"},
            second | {"target": "Identity/_private/pass.pdf"},
            second | {"source": str(self.source), "sha256": review.digest(self.source)},
        ):
            with self.subTest(other=other):
                self.assertEqual(
                    self.invoke("--approved-identity", "--write", rows=[item, other]), 1
                )
                self.assertFalse((self.docs / "Identity").exists())

    def test_identity_rejects_restricted_source_before_read(self):
        item = self.identity_item()
        for name in ("Credentials/scan.pdf", "People/card.pdf", "PIN.pdf", "scan.txt"):
            path = self.root / name
            path.parent.mkdir(exist_ok=True)
            path.write_bytes(Path(item["source"]).read_bytes())
            with self.subTest(name=name), patch.object(review, "digest") as digest:
                self.assertEqual(
                    self.invoke(
                        "--approved-identity",
                        "--write",
                        rows=[item | {"source": str(path)}],
                    ),
                    1,
                )
                digest.assert_not_called()

    def test_conflicting_approvals_fail(self):
        item = self.identity_item()
        self.plan.write_text(
            '[{"identity_approved":false,' + json.dumps(item)[1:] + "]"
        )
        with self.assertRaisesRegex(review.PublishError, "duplicate fields"):
            review.review(self.plan, self.docs, approved_identity=True)

    def test_preflight_every_item(self):
        for changed in (
            {"target": "Other/receipt.pdf", "reviewed": 1},
            {"target": "Other/receipt.pdf", "sha256": "0" * 64},
            {"target": "Home/CONTRACT.pdf"},
            {"target": "Home/contract.pdf/extra"},
            {"target": "../file.pdf"},
            {"target": "Home/../../file.pdf"},
            {"target": str(self.root / "file.pdf")},
            {"target": "Identity/pass.pdf"},
            {"target": "Travel/Passport.pdf"},
            {"target": "Records/Reisepass.pdf"},
            {"target": "Home/PIN.pdf"},
            {"target": "Home/.hidden/scan.pdf"},
        ):
            with self.subTest(changed=changed):
                self.assertEqual(
                    self.invoke("--write", rows=[self.item, self.item | changed]), 1
                )
                self.assertFalse(self.target.parent.exists())

    def test_restricted_source(self):
        for folder in [
            "Credentials",
            "_Credentials",
            "confidential",
            "identity",
            "Secrets",
        ]:
            restricted = self.root / folder / "scan.pdf"
            restricted.parent.mkdir()
            restricted.write_bytes(self.source.read_bytes())
            with patch.object(review, "digest") as digest:
                self.assertEqual(
                    self.invoke(
                        "--write", rows=[self.item | {"source": str(restricted)}]
                    ),
                    1,
                )
                digest.assert_not_called()

    def test_collision(self):
        self.target.parent.mkdir()
        self.target.write_bytes(b"keep me")
        self.assertEqual(self.invoke("--write"), 1)
        self.assertEqual(self.target.read_bytes(), b"keep me")

    def test_links_and_stale_review(self):
        alias = self.root / "link.pdf"
        alias.symlink_to(self.source)
        self.assertEqual(
            self.invoke("--write", rows=[self.item | {"source": str(alias)}]), 1
        )
        copies = review.review(self.plan_for_original(), self.docs)
        self.source.write_bytes(b"changed")
        with self.assertRaises(review.PublishError):
            review.copy_file(copies[0], self.docs)
        self.assertFalse(self.target.exists())
        self.source.write_bytes(b"fixture")
        self.target.parent.symlink_to(self.root)
        self.assertEqual(self.invoke("--write"), 1)
        self.assertFalse((self.root / self.target.name).exists())

    def plan_for_original(self):
        self.plan.write_text(json.dumps([self.item]))
        return self.plan

    def fake_drive(self, *, duplicate=False, size="7", contents=b"fixture"):
        self.downloads = []

        def run(args, **kwargs):
            self.assertEqual(args[:2], ["gwscli", "drive"])
            if args[2] == "download_file_content":
                self.assertEqual(args[4], "doc")
                path = Path(args[-1])
                self.downloads.append(path)
                path.write_bytes(contents)
                return subprocess.CompletedProcess(args, 0)
            self.assertEqual(args[2], "search_files")
            self.assertIn("--excludeContentSnippets", args)
            query = args[args.index("--query") + 1]
            if "'root'" in query:
                page = {
                    "files": [dict(id="folder", title="Home", mimeType=review.FOLDER)]
                }
            else:
                self.assertIn("'folder'", query)
                file = dict(
                    id="doc",
                    title="contract.pdf",
                    fileSize=size,
                    mimeType="application/pdf",
                )
                if "--pageToken" not in args:
                    page = {"files": [file], "nextPageToken": "more"}
                else:
                    page = {"files": [file | dict(id="other" if duplicate else "doc")]}
            return subprocess.CompletedProcess(args, 0, json.dumps(page).encode())

        self.run_drive.side_effect = run

    def test_verified_map(self):
        self.fake_drive()
        args = ["--verify-drive", str(self.report), "--verify-bytes"]
        self.assertEqual(self.invoke("--write", *args), 0)
        self.assertEqual(len(self.downloads), 1)
        self.assertFalse(self.downloads[0].exists())
        self.assertEqual(self.report.stat().st_mode & 0o777, 0o600)
        entry = json.loads(self.report.read_text())[self.item["target"]]
        self.assertEqual(entry["url"], review.drive_url("doc"))
        self.assertEqual(entry["verified"], "path and SHA-256")
        self.assertEqual(self.invoke(*args), 1)

    def test_size_alone(self):
        self.fake_drive()
        self.assertEqual(self.invoke("--write", "--verify-drive", str(self.report)), 0)
        self.assertFalse(self.downloads)
        entry = json.loads(self.report.read_text())[self.item["target"]]
        self.assertEqual(entry["verified"], "path and size")

    def test_no_map_on_mismatch(self):
        for fault in [dict(duplicate=True), dict(size="6"), dict(contents=b"another")]:
            with self.subTest(fault=fault):
                self.fake_drive(**fault)
                self.assertEqual(
                    self.invoke(
                        "--write", "--verify-drive", str(self.report), "--verify-bytes"
                    ),
                    1,
                )
                self.assertFalse(self.report.exists())
                self.assertEqual(self.target.read_bytes(), self.source.read_bytes())
                self.assertFalse(any(path.exists() for path in self.downloads))
