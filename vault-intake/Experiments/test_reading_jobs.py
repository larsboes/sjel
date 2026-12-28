from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import json
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch

import reading_jobs as jobs
import search_pdfs as search


class ReadingJobs(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name).resolve()
        self.cache = self.base / "cache"
        self.path = self.base / "synthetic input.pdf"
        self.path.write_bytes(b"fixture")
        self.reader = self.base / "reader"
        self.reader.write_bytes(b"reader-v1")
        self.binary = jobs.digest(self.reader.read_bytes())
        self.extracts = 0
        self.rendered = []
        self.version = "test"
        for name, value in [("READER", self.reader), ("local", self.reader_call)]:
            p = patch.object(jobs, name, value)
            p.start()
            self.addCleanup(p.stop)

    def reader_call(self, args, data=None):
        if args[0] == "pdftoppm":
            self.assertEqual(args[args.index("-f") + 1], args[args.index("-l") + 1])
            self.rendered.append(args[args.index("-f") + 1])
            self.assertEqual(data, b"fixture")
            return b"\xff\xd8example\xff\xd9"
        source = args[-1]
        info = {
            "source": source.as_uri(),
            "bytes": source.stat().st_size,
            "sha256": jobs.digest(source.read_bytes()),
            "pageCount": 3,
            "system": self.version,
            "languages": ["de-DE", "en-US"],
            "visionRevision": "revision1",
        }
        if "--snapshot" in args:
            return jobs.encode(info)
        self.assertIn("--json", args)
        self.extracts += 1
        pages = [int(args[args.index("--page") + 1])] if "--page" in args else [1, 2, 3]
        body = "</script><img src=x onerror=alert(1)>"
        table = {
            "method": "vision",
            "kind": "table",
            "rows": [["12"]],
            "cells": [[{"status": "conflict"}]],
        }
        blocks = [
            {"method": "embedded", "kind": "paragraph", "text": body, "rows": []},
            table,
        ]
        doc = {
            "source": source.as_uri(),
            "sha256": info["sha256"],
            "pages": [
                {"number": n, "blocks": blocks if n != 3 else [], "warnings": []}
                for n in pages
            ],
        }
        md = "\n".join(f"## [Page {n}](<{info['source']}#page={n}>)" for n in pages)
        return jobs.encode({"document": doc, "markdown": md})

    def call(self, *args):
        self.log = StringIO()
        with redirect_stdout(self.log), redirect_stderr(self.log):
            return jobs.main([str(a) for a in args], root=self.cache)

    def entry(self):
        return next(p for p in self.cache.iterdir() if len(p.name) == 64)

    def test_search_run_skips_exclusions_resumes_and_expires(self):
        (self.base / ".obsidian").mkdir()
        settings = self.base / ".obsidian/app.json"
        settings.write_text('{"userIgnoreFilters":["Areas/Ignore/"]}')
        for name in (
            "Areas/Ignore/x",
            "Areas/Identity/x",
            "Areas/_private/x",
            "Areas/Secrets/x",
            "Archive/x",
            "Projects/.hidden/x",
            "Resources/Library/ok",
            "Projects/y",
        ):
            path = self.base / (name + ".PDF")
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"synthetic")
        (self.base / "Areas/link").symlink_to(self.base / "Projects")
        (self.base / "Projects/link.pdf").symlink_to(self.path)
        self.assertEqual([p.stem for p in search.files(self.base)], ["y", "ok"])
        with patch.object(search, "idle_on_power", side_effect=[True, False]):
            self.assertEqual(
                search.run(self.base, self.cache, time.monotonic() + 60), 2
            )
        self.assertEqual(self.extracts, 1)
        with patch.object(search, "idle_on_power", return_value=True):
            self.assertEqual(
                search.run(self.base, self.cache, time.monotonic() + 60), 0
            )
        self.assertEqual(self.extracts, 2)
        folder = self.entry()
        marker = json.loads((folder / jobs.SEARCH).read_bytes())
        self.assertEqual(
            marker["reading"], jobs.digest((folder / "reading.json").read_bytes())
        )
        self.assertNotIn(str(self.base), str(marker))
        self.assertEqual(jobs.expire(self.cache, time.time() + jobs.LIFETIME + 1), 2)
        self.assertEqual(list(self.cache.iterdir()), [])
        settings.write_text('{"userIgnoreFilters":["/pattern/"]}')
        with self.assertRaises(jobs.Refused):
            list(search.files(self.base))

    def test_search_paces_after_failure_and_rechecks_activity(self):
        with (
            patch.object(search, "files", return_value=[self.path, self.path]),
            patch.object(search, "prepare", side_effect=jobs.Refused) as prepare,
            patch.object(search, "idle_on_power", side_effect=[True, False]),
            patch.object(search, "cpu_seconds", side_effect=[0, 2, 2]),
            patch.object(time, "monotonic", side_effect=[0, 0, 0, 0, 3, 20]),
            patch.object(time, "sleep") as sleep,
        ):
            self.assertEqual(search.run(self.base, self.cache, 60, 10), 2)
            sleep.assert_called_once_with(17)
            prepare.assert_called_once()

    def test_search_cooldown_stops_at_deadline(self):
        with (
            patch.object(search, "files", return_value=[self.path, self.path]),
            patch.object(search, "prepare", return_value=(False, 1)) as prepare,
            patch.object(search, "idle_on_power", return_value=True),
            patch.object(search, "cpu_seconds", side_effect=[0, 1, 1]),
            patch.object(time, "monotonic", side_effect=[0, 0, 0, 0, 2, 5]),
            patch.object(time, "sleep") as sleep,
        ):
            self.assertEqual(search.run(self.base, self.cache, 5, 5), 2)
            sleep.assert_called_once_with(3)
            prepare.assert_called_once()

    def test_explicit_scope_and_cache_hits(self):
        self.assertEqual(self.call("run", "--page", 2, self.path), 0)
        folder = self.entry()
        self.assertEqual({p.name for p in folder.iterdir()}, jobs.FILES)
        self.assertEqual(folder.stat().st_mode & 0o777, 0o700)
        for file in folder.iterdir():
            self.assertEqual(file.stat().st_mode & 0o777, 0o600)
        receipt = (folder / "receipt.json").read_bytes()
        self.assertEqual(self.call("run", "--page", 2, self.path), 0)
        self.assertIn("hits=1", self.log.getvalue())
        self.assertEqual(self.call("verify", "--page", 2, self.path), 0)
        self.assertEqual(self.extracts, 1)
        self.assertEqual((folder / "receipt.json").read_bytes(), receipt)
        self.assertEqual(self.call("verify", self.path), 1)
        self.assertEqual(self.extracts, 1)
        self.assertNotIn(self.path.name, self.log.getvalue())
        self.assertEqual(self.call("run", self.path), 0)
        self.assertEqual(self.call("run", "--vision", self.path), 0)
        self.version = "other"
        self.assertEqual(self.call("run", self.path), 0)
        self.reader.write_bytes(b"new")
        self.assertEqual(self.call("run", self.path), 0)
        self.path.write_bytes(b"new file")
        self.assertEqual(self.call("run", self.path), 0)
        self.assertEqual(self.extracts, 6)

    def test_invalid_or_overlapping_arguments(self):
        for args in [
            (),
            (self.path, self.path),
            (self.path, "--page", 1, self.path),
            ("--page", 0, self.path),
            ("--page", "x", self.path),
        ]:
            with self.assertRaises(jobs.Refused):
                self.call("run", *args)
        self.assertEqual(self.extracts, 0)

    def test_no_partial_publication_after_failure(self):
        with patch("reading_jobs.os.fsync", side_effect=OSError):
            self.assertEqual(self.call("run", self.path), 1)
        self.assertEqual(list(self.cache.iterdir()), [])
        self.assertEqual(self.call("run", self.path, self.base / "missing.pdf"), 1)
        self.assertIn("failed=1", self.log.getvalue())
        self.assertEqual(self.call("verify", self.path), 0)
        self.assertEqual(self.call("review", self.path, self.base / "missing.pdf"), 1)
        self.assertEqual(self.rendered, [])

    def test_changed_during_extraction(self):
        def changed(args, data=None):
            value = self.reader_call(args, data)
            if "--json" in args:
                self.path.write_bytes(b"new")
            return value

        with patch.object(jobs, "local", changed):
            self.assertEqual(self.call("run", self.path), 1)
        self.assertFalse(list(self.cache.iterdir()))

    def test_no_silent_repair_of_tampered_jobs(self):
        self.call("run", self.path)
        folder = self.entry()
        for name in jobs.FILES:
            target = folder / name
            original = target.read_bytes()
            target.write_bytes(b"{}")
            self.assertEqual(self.call("run", self.path), 1, name)
            self.assertEqual(target.read_bytes(), b"{}")
            target.write_bytes(original)
        self.assertEqual(self.extracts, 1)
        (folder / "reading.md").chmod(0o644)
        self.assertEqual(self.call("verify", self.path), 1)

    def test_rejects_mismatched_page_or_link(self):
        plan = jobs.manifest(self.path, 2, False, self.binary)
        raw = json.loads(
            self.reader_call([self.reader, "--json", "--page", "2", self.path])
        )
        doc = raw["document"]
        with self.assertRaises(jobs.Refused):
            jobs.validate(plan, doc, raw["markdown"].replace("page=2", "page=1"))
        doc["pages"][0]["number"] = 1
        with self.assertRaises(jobs.Refused):
            jobs.validate(plan, doc, raw["markdown"])

    def test_scoped_preview_escapes_text_and_does_not_extend_expiry(self):
        self.call("run", "--page", 2, self.path)
        folder = self.entry()
        tasks = json.loads((folder / "proposals.json").read_bytes())
        self.assertEqual(tasks["pages"][0]["tables"][0]["conflicts"], [[1, 1]])
        self.assertIsNone(tasks["pages"][0]["decision"])
        self.assertEqual(self.call("review", "--page", 2, self.path), 0)
        view = Path(self.log.getvalue().splitlines()[-1])
        self.assertEqual(self.rendered, ["2"])
        self.assertEqual(self.extracts, 1)
        html = view.read_text()
        self.assertNotIn("</script><img", html)
        self.assertNotIn(self.path.as_uri(), html)
        self.assertNotIn("@DATA@", html)
        self.assertIn("default-src 'none'", html)
        self.assertEqual(view.stat().st_mode & 0o777, 0o600)
        created = json.loads((folder / "receipt.json").read_bytes())["created"]
        self.assertEqual(jobs.expire(self.cache, created + jobs.LIFETIME - 1), 0)
        self.assertEqual(jobs.expire(self.cache, created + jobs.LIFETIME + 1), 2)
        self.assertEqual(self.path.read_bytes(), b"fixture")

    def test_no_review_after_source_mutation(self):
        self.call("run", self.path)

        def changed(args, data=None):
            value = self.reader_call(args, data)
            if args[0] == "pdftoppm":
                self.path.write_bytes(b"changed")
            return value

        with patch.object(jobs, "local", changed), self.assertRaises(jobs.Refused):
            self.call("review", self.path)
        self.assertFalse(list(self.cache.glob("view-*")))

    def test_cleanup_is_scoped_and_rejects_links(self):
        self.call("run", self.path)
        outside = self.cache / "other"
        outside.mkdir()
        (outside / "keep").write_text("keep")
        stage = self.cache / "work-12345678"
        stage.mkdir(mode=0o700)
        self.assertEqual(jobs.expire(self.cache, time.time()), 1)
        folder = self.entry()
        unexpected = folder / "other"
        unexpected.write_text("keep")
        future = time.time() + jobs.LIFETIME + 60
        with self.assertRaises(jobs.Refused):
            jobs.expire(self.cache, future)
        self.assertTrue((folder / "reading.md").exists())
        unexpected.unlink()
        (folder / "reading.md").unlink()
        (folder / "reading.md").symlink_to(self.path)
        self.assertEqual(self.call("verify", self.path), 1)
        with self.assertRaises(jobs.Refused):
            jobs.expire(self.cache, future)
        self.assertEqual(self.path.read_bytes(), b"fixture")
        self.assertTrue((outside / "keep").exists())

    def test_exclusive_cache_and_symlinked_root(self):
        with jobs.locked(self.cache):
            with self.assertRaises(BlockingIOError), jobs.locked(self.cache):
                self.fail("concurrent lock acquired")
        link = self.base / "link"
        link.symlink_to(self.cache)
        with self.assertRaises(jobs.Refused), jobs.locked(link):
            self.fail("symlinked cache opened")
