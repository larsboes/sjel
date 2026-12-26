from contextlib import redirect_stderr, redirect_stdout
import csv
from hashlib import sha256
import io
import os
from pathlib import Path
import tarfile
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import inventory


class InventoryTest(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.source, self.vault = self.root / "source", self.root / "Vault"
        self.report, self.cache = self.root / "report.tsv", self.root / "vault.json"
        self.source.mkdir()
        self.vault.mkdir()

    def put(self, root, name, data):
        target = root / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data.encode() if isinstance(data, str) else data)
        return target

    def cli(self, *, source=None, output=None, cache=None):
        return [
            "--source",
            str(source or self.source),
            "--vault",
            str(self.vault),
            "--output",
            str(output or self.report),
            "--cache",
            str(cache or self.cache),
        ]

    def scan(self, args=None):
        with redirect_stdout(io.StringIO()) as summary:
            inventory.main(args or self.cli())
        with self.report.open(encoding="utf-8", newline="") as file:
            rows = list(csv.DictReader(file, delimiter="\t"))
        return rows, summary.getvalue()

    def test_all_dispositions_and_missing_summary(self):
        expectations = []
        for src, vault, body, filed, expected in (
            ("old.bin", "Assets/file.bin", b"original", b"original", "exact"),
            (
                "Old.md",
                "New.md",
                "\ufeff---\r\ntitle: Old\r\n---\r\nRead [[Shelf/Facts#Part|this page]] and [[A/B]].",
                "---\n---\nRead this page\n\n and B.",
                "same-text",
            ),
            (
                "old/Extract.md",
                "Other/Extract.md",
                "Notes from the north side.",
                "Overview: Notes from the north side. More details follow.",
                "contained",
            ),
            (
                "La\u0308nder.md",
                "Länder.MD",
                "These are the observations from our northern field visit.",
                "These are the observations from our northerly field visit.",
                "near",
            ),
            ("Past/Z.txt", "Z.txt", b"lost", b"else", "missing"),
            (
                "Past/name\twith\nwhitespace.txt",
                "another.txt",
                b"fragment",
                b"unknown",
                "missing",
            ),
            ("Other/leaf.TXT", "diff.txt", b"x", b"y", "missing"),
            ("LICENSE", "policy", b"ab", b"cd", "missing"),
        ):
            self.put(self.source, src, body)
            self.put(self.vault, vault, filed)
            data = body.encode() if isinstance(body, str) else body
            expectations.append(
                (src, vault if expected != "missing" else "", data, expected)
            )
        self.put(self.source, "holder/.draft.icloud", "offline")
        rows, summary = self.scan()
        self.assertEqual(len(rows), len(expectations) + 1)
        by_name = {row["relative path"]: row for row in rows}
        for src, target, data, disposition in expectations:
            with self.subTest(path=src):
                row = by_name[src]
                self.assertEqual(row["disposition"], disposition)
                self.assertEqual(row["vault match"], target)
                self.assertEqual(row["sha256"], sha256(data).hexdigest())
                self.assertEqual(row["bytes"], str(len(data)))
                if disposition in {"contained", "near"}:
                    self.assertRegex(row["evidence"], r"^ratio=0\.\d{4}$")
        self.assertEqual(by_name["holder/.draft.icloud"]["disposition"], "skipped")
        self.assertIn(
            "Files: exact=1, same-text=1, contained=1, near=1, missing=4, skipped=1",
            summary,
        )
        self.assertIn("Missing bytes: 15", summary)
        self.assertIn("'Past' '.txt': 12", summary)
        self.assertIn("'Other' '.txt': 1", summary)
        self.assertIn("'(root)' '(no extension)': 2", summary)

    def test_near_requires_ordered_similarity_and_containment_wins(self):
        self.put(self.source, "Order.md", "abcdefghijklmnopqrstuv")
        self.put(self.vault, "Order.md", "vutsrqponmlkjihgfedcba")
        self.put(self.source, "Priority.md", "The road into town was still flooded.")
        self.put(self.vault, "A/Priority.md", "The road into town was still flooding.")
        self.put(
            self.vault,
            "B/Priority.md",
            "Earlier in the day: The road into town was still flooded. Later: open.",
        )
        rows, _ = self.scan()
        by_name = {row["relative path"]: row for row in rows}
        self.assertEqual(by_name["Order.md"]["disposition"], "missing")
        self.assertEqual(by_name["Priority.md"]["disposition"], "contained")
        self.assertEqual(by_name["Priority.md"]["vault match"], "B/Priority.md")

    def test_excluded_paths_are_not_read_or_indexed(self):
        blocked = (
            "Credentials",
            "nested/credentials",
            "Resources/Inbox/_Credentials",
            "Resources/Inbox/Credentials",
            ".git",
            ".obsidian",
            ".trash",
            "node_modules",
            "Caches",
            "Backups",
            "Test.photoslibrary",
        )
        protected_dirs = {
            root / name for root in (self.source, self.vault) for name in blocked
        }
        excluded = set()
        for name in blocked:
            for root in (self.source, self.vault):
                excluded.add(self.put(root, f"{name}/data", b"excluded bytes"))
        for root in (self.source, self.vault):
            excluded.add(self.put(root, ".placeholder.icloud", b"excluded bytes"))
        self.put(self.source, "ordinary.bin", b"excluded bytes")
        (self.source / "shortcut").symlink_to(
            self.vault / "Resources/Inbox/Credentials", target_is_directory=True
        )

        def checked_open(path, *args):
            self.assertNotIn(Path(path), excluded)
            return open(path, *args)

        scandir = os.scandir

        def checked_scan(path):
            self.assertNotIn(Path(path), protected_dirs)
            return scandir(path)

        with (
            patch("inventory.open", create=True, side_effect=checked_open),
            patch("inventory.os.scandir", checked_scan),
        ):
            rows, summary = self.scan()
        self.assertIn("0 hashed, 0 reused", summary)
        by_name = {row["relative path"]: row for row in rows}
        for name in blocked:
            self.assertNotIn(f"{name}/data", by_name)
            row = by_name[name]
            self.assertEqual(
                (row["disposition"], row["sha256"], row["bytes"]), ("skipped", "", "0")
            )
            self.assertTrue(row["evidence"])
        self.assertEqual(
            by_name["Resources/Inbox/Credentials"]["evidence"], "credentials path"
        )
        self.assertEqual(
            by_name[".placeholder.icloud"]["evidence"], "iCloud placeholder"
        )
        self.assertEqual(by_name["shortcut"]["evidence"], "symlink")
        self.assertEqual(by_name["ordinary.bin"]["disposition"], "missing")

    def test_refuses_outputs_and_cache_under_input_roots(self):
        alias = self.root / "alias"
        alias.symlink_to(self.vault, target_is_directory=True)
        for args in (
            self.cli(output=self.vault / "report.tsv"),
            self.cli(output=self.source / "report.tsv"),
            self.cli(output=alias / "report.tsv"),
            self.cli(cache=alias / "nested" / "hashes.json"),
        ):
            with (
                self.subTest(args=args),
                redirect_stderr(io.StringIO()) as stderr,
                self.assertRaises(SystemExit) as ex,
            ):
                inventory.main(args)
            self.assertEqual(ex.exception.code, 2)
            self.assertIn("must be outside the source and vault", stderr.getvalue())
        self.assertEqual(list(self.vault.iterdir()), [])
        self.assertEqual(list(self.source.iterdir()), [])
        self.assertFalse(self.report.exists())
        self.assertFalse(self.cache.exists())

    def test_tar_streams_members_without_extracting(self):
        archive = self.root / "source.tar.gz"
        self.put(self.vault, "file.bin", b"file")
        self.put(self.vault, "Filed.md", "Read this article.")
        with tarfile.open(archive, "w:gz") as tar:
            for name, data in (
                ("bundle/file.bin", b"file"),
                ("bundle/Credentials/key", b"file"),
                ("../unexpected", b"file"),
                ("bundle/.pending.icloud", b"file"),
                ("bundle/Old.md", b"Read [[Article|this article]]."),
                ("bundle/file.bin", b"not the same"),
            ):
                info = tarfile.TarInfo(name)
                info.size = len(data)
                tar.addfile(info, io.BytesIO(data))
            link = tarfile.TarInfo("bundle/link")
            link.type, link.linkname = tarfile.SYMTYPE, "/file.bin"
            tar.addfile(link)
        with (
            patch.object(tarfile.TarFile, "extract", side_effect=AssertionError),
            patch.object(tarfile.TarFile, "extractall", side_effect=AssertionError),
            patch.object(
                tarfile.TarFile,
                "extractfile",
                autospec=True,
                side_effect=tarfile.TarFile.extractfile,
            ) as opened,
        ):
            rows, _ = self.scan(self.cli(source=archive))
        self.assertEqual(
            [(row["relative path"], row["disposition"]) for row in rows],
            [
                ("bundle/file.bin", "exact"),
                ("bundle/Credentials/key", "skipped"),
                ("../unexpected", "skipped"),
                ("bundle/.pending.icloud", "skipped"),
                ("bundle/Old.md", "same-text"),
                ("bundle/file.bin", "missing"),
                ("bundle/link", "skipped"),
            ],
        )
        self.assertEqual(
            [call.args[1].name for call in opened.call_args_list],
            ["bundle/file.bin", "bundle/Old.md", "bundle/file.bin"],
        )
        self.assertEqual(rows[4]["vault match"], "Filed.md")
        self.assertFalse((self.root / "bundle").exists())

    def test_default_vault_from_environment_and_default_cache(self):
        self.put(self.vault, "file.bin", b"file")
        self.put(self.source, "copy.bin", b"file")
        args = ["--source", str(self.source), "--output", str(self.report)]
        with (
            patch.dict(os.environ, SJEL_VAULT=str(self.vault)),
            patch("inventory.DEFAULT_CACHE_DIR", self.root / "default-cache"),
        ):
            rows, _ = self.scan(args)
            self.assertEqual(rows[0]["vault match"], "file.bin")
            _, stats = self.scan(args)
        self.assertIn("0 hashed, 1 reused", stats)

    def test_cache_reuses_hashes_and_invalidates_on_size_mtime_and_removal(self):
        self.put(self.source, "copy.bin", b"one")
        self.put(self.source, "old.md", "---\ntitle: Old\n---\nDifferent location.")
        changed = self.put(self.vault, "file.bin", b"one")
        moved = self.put(self.vault, "file.md", "Different location.")
        cold, stats = self.scan()
        self.assertIn("2 hashed, 0 reused", stats)

        def source_only(path, *args):
            self.assertTrue(Path(path).is_relative_to(self.source))
            return open(path, *args)

        with patch("inventory.open", create=True, side_effect=source_only):
            warm, stats = self.scan()
        self.assertEqual(cold, warm)
        self.assertIn("0 hashed, 2 reused", stats)

        original = changed.stat()
        changed.write_bytes(b"two")
        os.utime(
            changed, ns=(original.st_atime_ns, original.st_mtime_ns + 2_000_000_000)
        )
        rows, stats = self.scan()
        self.assertIn("1 hashed, 1 reused", stats)
        self.assertEqual([row["disposition"] for row in rows], ["missing", "same-text"])

        before = changed.stat()
        changed.write_bytes(b"longer")
        os.utime(changed, ns=(before.st_atime_ns, before.st_mtime_ns))
        _, stats = self.scan()
        self.assertIn("1 hashed, 1 reused", stats)

        moved.unlink()
        rows, stats = self.scan()
        self.assertIn("0 hashed, 1 reused", stats)
        self.assertEqual([row["disposition"] for row in rows], ["missing", "missing"])


if __name__ == "__main__":
    unittest.main()
