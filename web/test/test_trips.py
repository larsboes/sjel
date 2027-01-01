"""web/move-trips, web/export-trips, web/export-life, web/move-records, web/move-projects, web/record and web/send-scans with invented records and a stand-in for the app. Nothing here contacts a node."""

import argparse
import copy
import hashlib
import importlib.machinery
import importlib.util
import json
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
import urllib.error
import zlib
from contextlib import redirect_stderr, redirect_stdout
from io import BytesIO, StringIO
from pathlib import Path
from unittest import mock
from urllib.parse import quote

sys.dont_write_bytecode = True
WEB = Path(__file__).resolve().parent.parent
URL = "http://127.0.0.1:1"


def load(name):
    loader = importlib.machinery.SourceFileLoader(
        name.replace("-", "_"), str(WEB / name)
    )
    module = importlib.util.module_from_spec(
        importlib.util.spec_from_loader(loader.name, loader)
    )
    loader.exec_module(module)
    return module


PLACE = {"id": "p1", "name": "Invented Pier", "fields": {"kind": "sight"}}
TRIP = {"id": "t1", "name": "Invented Week", "text": "Private words", "days": []}
BUNDLE = {"trips": [TRIP], "places": [PLACE]}


class App:
    """The answers of the app that the commands read, and the writes that they send."""

    def __init__(self):
        self.owner, self.trips, self.places, self.writes = "vault", {}, {}, []

    def call(self, url, path, body=None):
        if body is not None:
            self.writes.append(path)
        if path == "/api/import":
            self.trips = {t["id"]: copy.deepcopy(t) for t in body["trips"]}
            self.places = {p["id"]: copy.deepcopy(p) for p in body["places"]}
            return {"counts": {"trips": {"added": 1}, "places": {"added": 1}}}
        if path == "/api/trips/owner":
            if body is not None:
                self.owner = body["owner"]
            return {
                "owner": self.owner,
                "imported": len(self.trips),
                "app_only": 3,
                "edited": 0,
                "note_newer": 0,
                "backup": "copy.sqlite",
            }
        return {"files": [{"name": "trips.json", "text": json.dumps(self.export())}]}

    def export(self):
        return {
            "trips": [
                {"id": id, "record": trip | {"extra": {}, "hash": "h", "position": 1}}
                for id, trip in self.trips.items()
            ]
            + [{"id": "made-here", "record": None}],
            "places": [
                {"id": id, "name": p["name"], **p["fields"]}
                for id, p in self.places.items()
            ],
        }


class MoveTests(unittest.TestCase):
    def setUp(self):
        self.app, self.vault = App(), copy.deepcopy(BUNDLE)
        self.move = load("move-trips")
        for patch in (
            mock.patch.object(self.move, "call", self.app.call),
            mock.patch.object(self.move, "read_vault", lambda: self.vault),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def run_main(self, *args):
        with redirect_stdout(StringIO()) as out, redirect_stderr(StringIO()) as err:
            code = self.move.main([*args])
        text = out.getvalue() + err.getvalue()
        for private in ("Invented", "Private"):
            self.assertNotIn(private, text)
        return code, text

    def test_the_whole_move_and_the_way_back(self):
        code, text = self.run_main(URL)
        self.assertEqual((code, "no, import first" in text), (0, True))
        self.assertEqual(self.run_main("compare", URL)[0], 1)
        self.assertEqual(self.run_main("import", URL, "--write")[0], 0)
        self.assertEqual(self.run_main("compare", URL)[0], 0)
        code, text = self.run_main("switch", URL, "--write")
        self.assertEqual((code, self.app.owner), (0, "app"))
        self.assertIn("copy.sqlite", text)
        self.assertEqual(self.run_main("switch", URL, "--write")[0], 2)
        self.assertEqual(self.run_main("back", URL, "--write")[0], 0)
        self.assertEqual(self.app.owner, "vault")

    def test_without_write_nothing_is_sent(self):
        self.app.call(URL, "/api/import", BUNDLE)
        self.app.writes.clear()
        for action in ("preview", "import", "compare", "switch"):
            self.assertEqual(self.run_main(action, URL)[0], 0)
        self.app.owner = "app"
        self.assertEqual(self.run_main("back", URL)[0], 0)
        self.assertEqual(self.app.writes, [])

    def test_any_difference_stops_the_switch(self):
        def text(vault):
            vault["trips"][0]["text"] = "New words"

        def place(vault):
            vault["places"][0]["fields"]["kind"] = "food"

        def added(vault):
            vault["trips"].append(TRIP | {"id": "t2"})

        def deleted(vault):
            vault["trips"].clear()

        for change in (text, place, added, deleted):
            with self.subTest(change.__name__):
                self.app.call(URL, "/api/import", BUNDLE)
                self.vault.update(copy.deepcopy(BUNDLE))
                change(self.vault)
                code, out = self.run_main("switch", URL, "--write")
                self.assertEqual((code, self.app.owner), (2, "vault"))
                self.assertIn("Nothing was changed", out)

    def test_an_unknown_error_does_not_show_its_text(self):
        with mock.patch.object(
            self.move, "read_vault", side_effect=KeyError("Private")
        ):
            code, text = self.run_main("compare", URL)
        self.assertEqual((code, "KeyError" in text), (2, True))


class ExportTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.export = load("export-trips")
        self.files = [
            {"name": "trips.json", "text": "{}"},
            {"name": "a.md", "text": "# A"},
        ]

    def run_main(self, out):
        answer = {"files": self.files, "totals": {"trips": 1}}
        with (
            mock.patch.object(self.export, "call", return_value=answer),
            redirect_stdout(StringIO()),
            redirect_stderr(StringIO()) as err,
        ):
            return self.export.main([URL, "--out", str(out)]), err.getvalue()

    def test_only_this_account_can_read_the_copy(self):
        out = self.root / "new/copy"
        self.assertEqual(self.run_main(out)[0], 0)
        self.assertEqual({f.name for f in out.iterdir()}, {"trips.json", "a.md"})
        self.assertEqual(stat.S_IMODE(out.stat().st_mode), 0o700)
        for file in out.iterdir():
            self.assertEqual(stat.S_IMODE(file.stat().st_mode), 0o600)

    def test_a_shared_or_an_old_folder_is_refused(self):
        for marker in (".git", ".obsidian"):
            (self.root / marker[1:] / marker).mkdir(parents=True)
            self.assertEqual(self.run_main(self.root / marker[1:] / "x")[0], 1)
        self.assertEqual(self.run_main(self.root)[0], 1)
        with mock.patch.object(self.export, "CLOUD", self.root):
            self.assertEqual(self.run_main(self.root / "x")[0], 1)

    def test_a_wrong_name_leaves_nothing(self):
        for name in ("../a.md", ".hidden"):
            self.files[1]["name"] = name
            self.assertEqual(self.run_main(self.root / "copy")[0], 1)
        self.assertEqual(list(self.root.iterdir()), [])


class LifeTests(unittest.TestCase):
    PICTURE = "ab" * 32

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.out = self.root / "life"
        self.tool = load("export-life")
        self.life = {
            "schema": 1,
            "goals": [{"id": "g", "name": "Invented Goal"}],
            "steps": [],
            "projects": [],
            "pins": [{"id": "p"}],
            "canvas": {"nodes": [], "edges": []},
            "pictures": [self.PICTURE],
        }
        self.downloads = 0

    def download(self, url, path):
        self.downloads += 1
        return b"picture"

    def run_main(self, out=None):
        with (
            mock.patch.object(self.tool, "call", return_value=self.life),
            mock.patch.object(self.tool, "download", self.download),
            redirect_stdout(StringIO()) as printed,
            redirect_stderr(StringIO()) as err,
        ):
            code = self.tool.main([URL, "--out", str(out or self.out)])
        return code, printed.getvalue() + err.getvalue()

    def commits(self):
        return len(self.tool.git(self.out, "log", "--format=%h").split())

    def test_a_commit_only_for_a_change_and_a_picture_is_loaded_once(self):
        code, printed = self.run_main()
        self.assertEqual((code, self.commits(), self.downloads), (0, 1, 1))
        self.assertNotIn("Invented", printed)
        self.assertEqual(stat.S_IMODE(self.out.stat().st_mode), 0o700)
        self.assertEqual(self.run_main()[0], 0)
        self.assertEqual((self.commits(), self.downloads), (1, 1))
        # A pin that went away leaves its picture and the old text in the history.
        self.life |= {"pins": [], "pictures": []}
        self.assertEqual(self.run_main()[0], 0)
        self.assertEqual(self.commits(), 2)
        self.assertTrue((self.out / f"pictures/{self.PICTURE}.jpg").exists())
        self.assertIn('"p"', self.tool.git(self.out, "show", "HEAD~1:pins.json"))

    def test_other_folders_and_a_remote_are_refused(self):
        (self.root / "notes").mkdir()
        (self.root / "notes/a.md").write_text("mine")
        self.assertEqual(self.run_main(self.root / "notes")[0], 1)
        self.assertEqual([f.name for f in (self.root / "notes").iterdir()], ["a.md"])
        (self.root / "repo/.git").mkdir(parents=True)
        self.assertEqual(self.run_main(self.root / "repo/life")[0], 1)
        with mock.patch.object(self.tool, "CLOUD", self.root):
            self.assertEqual(self.run_main()[0], 1)
        self.assertEqual(self.run_main()[0], 0)
        self.tool.git(self.out, "remote", "add", "origin", "https://example.com/x")
        self.assertEqual(self.run_main()[0], 1)

    def test_a_wrong_answer_changes_no_file(self):
        self.assertEqual(self.run_main()[0], 0)
        for wrong in ({"schema": 2}, {"pictures": ["../x"], "goals": []}):
            before = self.life
            self.life = before | wrong
            self.assertEqual(self.run_main()[0], 1)
            self.life = before
        # An older release does not know the projects.
        del self.life["projects"]
        self.life["goals"] = []
        code, printed = self.run_main()
        self.assertEqual((code, "projects" in printed), (1, True))
        self.assertIn("Invented", (self.out / "goals.json").read_text())


class RecordTests(unittest.TestCase):
    def setUp(self):
        self.tool = load("move-records")
        self.notes = {"h1": {"name": "Invented Friend", "fields": {}, "text": "x"}}
        self.app, self.owner, self.writes = {}, "vault", []
        for name, value in (("call", self.call), ("read_vault", self.read_vault)):
            change = mock.patch.object(self.tool, name, value)
            change.start()
            self.addCleanup(change.stop)

    def read_vault(self, kind):
        return {kind: [{"id": id, "links": [], **n} for id, n in self.notes.items()]}

    def call(self, url, path, body=None):
        if path == "/api/import":
            self.writes.append("import")
            self.app = {n["id"]: n for n in copy.deepcopy(body["people"])}
            return {"counts": {"people": {"added": len(self.app)}}}
        if path == "/api/records/people":
            return {"records": list(self.app.values())}
        self.assertEqual(path, "/api/records/people/owner")
        problem = None
        if body:
            if body["owner"] == "app" and self.app.keys() != self.notes.keys():
                problem = "The vault has 1 new people."
            elif body.get("write"):
                self.owner = body["owner"]
                self.writes.append(self.owner)
        return {
            "owner": self.owner,
            "records": len(self.app),
            "edited": 0,
            "problem": problem,
            "backup": "copy.sqlite",
        }

    def run_tool(self, *args):
        with redirect_stdout(StringIO()) as out, redirect_stderr(StringIO()) as err:
            code = self.tool.main(["people", URL, *args])
        text = out.getvalue() + err.getvalue()
        self.assertNotIn("Invented", text)
        return code, text

    def test_the_whole_move_and_the_way_back(self):
        self.assertEqual(self.run_tool()[0], 1)
        self.assertEqual(self.run_tool("--owner", "app")[0], 2)
        self.assertEqual((self.owner, self.writes), ("vault", []))
        self.assertEqual(self.run_tool("--import")[0], 0)
        self.assertEqual(self.run_tool("--owner", "app")[0], 0)
        self.assertEqual(self.run_tool("--import")[0], 2)
        self.assertEqual(self.run_tool("--owner", "vault")[0], 0)
        self.assertEqual(self.writes, ["import", "app", "vault"])

    def test_a_different_record_is_found(self):
        self.run_tool("--import")
        self.app["h1"]["text"] = "y"
        code, text = self.run_tool()
        self.assertEqual((code, "0 same, 1 different" in text), (1, True))


TASK = {
    "id": "t1",
    "name": "Invented task",
    "revision": "r1",
    "fields": {"goal": "g1"},
    "text": "",
}


class RecordCommandTests(unittest.TestCase):
    def setUp(self):
        self.record, self.sent = load("record"), []
        self.records = {
            "tasks": [
                TASK,
                TASK | {"id": "t2", "name": "Twin", "fields": {"status": "done"}},
                TASK | {"id": "t3", "name": "twin", "fields": {"labels": ["a", "b"]}},
            ],
            "goals": [TASK | {"id": "g1", "name": "Invented goal", "fields": {}}],
        }
        self.changes = [
            {
                "kind": "tasks",
                "name": "Invented task",
                "fields": [{"name": "goal", "before": "g1", "after": None}],
            }
        ]
        patch = mock.patch.object(self.record, "call", self.call)
        patch.start()
        self.addCleanup(patch.stop)

    def call(self, url, path, body=None, method=None):
        if isinstance(body, bytes):
            self.sent.append((path, method))
            return {"id": "p1"}
        if body is not None:
            self.sent.append((path, body))
            undo = (
                None if body.get("preview") else {"body": {"values": {"batch": "b1"}}}
            )
            return {"changes": self.changes, "undo": undo}
        if path == "/api/model":
            status = {"name": "status", "label": "State", "type": "choice"}
            status |= {"choices": ["open", "done"], "unset": "open"}
            goal = {"name": "goal", "label": "Goal", "type": "record", "of": "goals"}
            labels = {"name": "labels", "label": "Labels", "type": "words"}
            picture = {"name": "picture", "label": "Picture", "type": "picture"}
            return {
                "kinds": [
                    {"records": "tasks", "fields": [status, goal, labels]},
                    {"records": "goals", "fields": []},
                    {"records": "pins", "fields": [picture]},
                    {
                        "records": "reading",
                        "fields": [status, {"name": "url", "type": "address"}],
                        "onCreate": ["source", "feed_id", "entry_id", "commit_url"],
                    },
                    {"records": "people", "fields": []},
                    {"records": None, "fields": []},
                ]
            }
        return {"records": self.records[path.rsplit("/", 1)[1]]}

    def run_main(self, *args):
        with redirect_stdout(StringIO()) as out, redirect_stderr(StringIO()) as err:
            code = self.record.main([*args, "--url", URL])
        return code, out.getvalue(), err.getvalue()

    def test_a_change_names_the_revision_that_was_read_and_how_to_undo_it(self):
        code, out, _ = self.run_main(
            "set",
            "tasks",
            "invented TASK",
            "goal=Invented goal",
            "labels=a, b",
            "text=",
        )
        self.assertEqual(code, 0)
        values = {"goal": "g1", "labels": ["a", "b"], "text": ""}
        body = {"kind": "tasks", "id": "t1", "revision": "r1", "values": values}
        self.assertEqual(
            self.sent, [("/api/actions/change", body | {"preview": False})]
        )
        self.assertIn("goal: Invented goal → (none)", out)
        self.assertIn("web/record undo b1", out)

    def test_a_preview_says_that_nothing_was_saved(self):
        _, out, _ = self.run_main("set", "tasks", "t1", "goal=", "--preview")
        self.assertIs(self.sent[0][1]["preview"], True)
        self.assertIn("Nothing was saved", out)
        self.assertNotIn("undo", out)

    def test_a_new_record_has_the_given_id_or_a_new_one(self):
        code, out, _ = self.run_main("add", "tasks", "New", "goal=g1", "--id", "u1")
        body = {"id": "u1", "values": {"name": "New", "goal": "g1"}}
        body |= {"kind": "tasks", "preview": False}
        self.assertEqual((code, self.sent), (0, [("/api/actions/create", body)]))
        self.assertIn("web/record undo b1", out)
        self.run_main("add", "tasks", "New")
        self.assertRegex(self.sent[1][1]["id"], r"^[0-9a-f]{8}(-[0-9a-f]{4}){3}-")

    def test_a_picture_goes_first_and_only_when_it_is_saved(self):
        new = ("add", "pins", "Lamp", "picture=lamp.png")
        with mock.patch.object(self.record, "smaller", return_value=b"jpeg"):
            self.run_main(*new, "--preview")
            ((path, body),) = self.sent
            self.assertEqual(path, "/api/actions/create")
            self.assertEqual(body["values"], {"name": "Lamp"})
            self.sent.clear()
            self.run_main(*new)
        self.assertEqual(
            self.sent[:2],
            [("/api/life/pictures", None), ("/api/life/pictures/p1", "PUT")],
        )
        self.assertEqual(self.sent[2][1]["values"], {"name": "Lamp", "picture": "p1"})

    @unittest.skipUnless(sys.platform == "darwin", "ImageIO is a part of macOS")
    def test_a_transparent_picture_gets_a_white_ground(self):
        def chunk(name, data):
            check = struct.pack(">I", zlib.crc32(name + data))
            return struct.pack(">I", len(data)) + name + data + check

        size = struct.pack(">IIBBBBB", 16, 16, 8, 6, 0, 0, 0)
        rows = zlib.compress((b"\0" + bytes(4 * 16)) * 16)
        with tempfile.TemporaryDirectory() as folder:
            clear, flat = Path(folder) / "clear.png", Path(folder) / "flat.bmp"
            clear.write_bytes(
                b"\x89PNG\r\n\x1a\n"
                + chunk(b"IHDR", size)
                + chunk(b"IDAT", rows)
                + chunk(b"IEND", b"")
            )
            copy = Path(folder) / "copy.jpg"
            copy.write_bytes(self.record.smaller(clear, 1600))
            to_bmp = ["sips", "-s", "format", "bmp", str(copy), "--out", str(flat)]
            subprocess.run(to_bmp, capture_output=True, check=True)
            self.assertEqual(set(flat.read_bytes()[-12:]), {255})

    def test_a_file_that_is_no_picture_sends_nothing(self):
        code, _, err = self.run_main("add", "pins", "Lamp", f"picture={__file__}")
        self.assertEqual((code, self.sent), (2, []))
        self.assertIn("is not a picture", err)

    def test_an_unclear_request_sends_nothing(self):
        for args, reason in (
            (("tasks", "Twin", "status=done"), "t3"),
            (("tasks", "Invented", "status=done"), "Invented task"),
            (("tasks", "t1", "colour=red"), "status, goal"),
            (("tasks", "t1", "goal=Nobody"), "No goals record"),
            (("tasks", "t1", "status"), "<field>=<value>"),
            (("tasks", "t1", "status=done", "status=open"), "twice"),
            (("people", "t1", "status=done"), "People are not here"),
        ):
            with self.subTest(args=args):
                code, _, err = self.run_main("set", *args)
                self.assertEqual((code, self.sent), (2, []))
                self.assertIn(reason, err)

    def test_the_list_hides_closed_records_and_filters(self):
        for args, ids in (
            ((), ["t1", "t3"]),
            (("--all",), ["t1", "t2", "t3"]),
            (("status=done",), ["t2"]),
            (("goal=Invented goal",), ["t1"]),
            (("goal=",), ["t3"]),
            (("labels=b",), ["t3"]),
            (("labels=",), ["t1"]),
        ):
            with self.subTest(args=args):
                _, out, _ = self.run_main("list", "tasks", *args, "--json")
                self.assertEqual([r["id"] for r in json.loads(out)], ids)

    def test_reading_export_keeps_dismissed_links_and_their_sources(self):
        url = "https://sample.example/about"
        self.records["reading"] = [
            TASK
            | {
                "fields": {
                    "url": url,
                    "status": "dismissed",
                    "captures": [{"source": "Mac"}],
                }
            }
        ]
        self.assertEqual(self.run_main("add", "reading", "About", f"url={url}")[0], 0)
        self.assertEqual(self.sent[0][1]["values"], {"name": "About", "url": url})
        self.assertEqual(json.loads(self.run_main("list", "reading", "--json")[1]), [])
        exported = self.run_main("list", "reading", "--all", "--json")[1]
        self.assertEqual(json.loads(exported), self.records["reading"])

    def bookmark_fixture(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        vault = Path(root.name)
        self.library = vault / "Library"
        (self.library / "Tools").mkdir(parents=True)
        (self.library / "Research").mkdir()
        self.records["reading"] = [
            TASK
            | {
                "name": "../A [[title]]\n---\n![](file:///demo)",
                "fields": {"url": "https://example.org/a(b)[c]?n=2&v=1"},
            }
        ]
        self.checked = mock.Mock(return_value=subprocess.CompletedProcess([], 0))
        for patch in (
            mock.patch.dict(self.record.os.environ, SJEL_VAULT=str(vault)),
            mock.patch.object(sys, "platform", "darwin"),
            mock.patch.object(self.record, "VAULT_CHECK", Path(__file__)),
            mock.patch.object(self.record.shutil, "which", return_value="/usr/bin/bun"),
            mock.patch.object(subprocess, "run", self.checked),
        ):
            patch.start()
            self.addCleanup(patch.stop)
        return "bookmark", "t1", "--topic"

    def test_bookmark_previews_escapes_checks_and_reuses_one_note_across_topics(self):
        command = self.bookmark_fixture()
        code, out, _ = self.run_main(*command, "Tools")
        self.assertEqual(code, 0)
        self.assertIn("Preview", out)
        self.assertFalse(list(self.library.rglob("*.md")))
        self.checked.assert_not_called()
        self.checked.return_value.returncode = 1
        code, _, err = self.run_main(*command, "Tools", "--write")
        self.assertEqual(code, 2)
        self.assertIn("Could not verify", err)
        (path,) = self.library.rglob("*.md")
        self.assertEqual(path.parent, self.library / "Tools")
        text = path.read_text()
        self.assertIn("capture: bookmark", text)
        self.assertIn("https://example.org/a%28b%29%5Bc%5D?n=2&v=1", text)
        self.assertNotIn("[[title]]", text)
        self.assertNotIn("file:", text)
        self.checked.return_value.returncode = 0
        code, out, _ = self.run_main(*command, "Research", "--write", "--json")
        self.assertEqual(code, 0)
        self.assertEqual(
            json.loads(out)["path"], str(path.relative_to(self.library.parent))
        )
        self.assertEqual(self.checked.call_count, 2)
        self.assertEqual(list(self.library.rglob("*.md")), [path])
        self.records["reading"][0].update(
            name="A second note", fields={"url": "https://example.org/b"}
        )
        code, out, _ = self.run_main(*command, "Tools", "--write")
        self.assertEqual(code, 0)
        self.assertIn("Saved", out)
        self.assertTrue((path.parent / "A second note.md").is_file())
        self.assertFalse(self.sent)

    def test_bookmark_refuses_unsafe_topics_links_and_overwrites(self):
        command = self.bookmark_fixture()
        (self.library / "Alias").symlink_to(self.library / "Tools")
        for topic in ("../Library/Tools", "Alias", "/tmp", "Missing"):
            self.assertEqual(self.run_main(*command, topic, "--write")[0], 2)
        reading = self.records["reading"][0]
        reading.update(name="Notes", fields={"url": "file:///example"})
        self.assertEqual(self.run_main(*command, "Tools", "--write")[0], 2)
        reading["fields"]["url"] = "https://example.org/a"
        path = self.library / "Tools/Notes.md"
        path.write_text("[Other](https://example.org/another)")
        self.assertEqual(self.run_main(*command, "Tools", "--write")[0], 2)
        self.assertEqual(path.read_text(), "[Other](https://example.org/another)")
        (self.library / "Library.md").write_text("[Known](https://example.org/a)")
        code, out, _ = self.run_main(*command, "Tools", "--write")
        self.assertEqual(code, 0)
        self.assertIn("Already in Library", out)
        self.checked.assert_not_called()
        self.assertFalse(self.sent)

    def test_feed_sources_go_with_a_new_link_only(self):
        args = ["add", "--url", URL, "--json", "--id", "n1", "--", "reading", "- Title"]
        source = {
            "url": "https://github.com/example/app",
            "commit_url": "https://github.com/example/list/commit/" + "a" * 40,
            "source": "Feed",
            "feed_id": "blog",
            "entry_id": "abc",
        }
        with redirect_stdout(StringIO()):
            code = self.record.main([*args, *(f"{k}={v}" for k, v in source.items())])
        self.assertEqual(code, 0)
        self.assertEqual(self.sent[0][1]["values"], source | {"name": "- Title"})
        self.records["reading"] = [TASK]
        self.assertEqual(self.run_main("set", "reading", "t1", "source=Feed")[0], 2)
        self.assertEqual(len(self.sent), 1)

    def test_an_undo_without_an_effect_is_an_error(self):
        self.assertEqual(self.run_main("undo", "b1")[0], 0)
        self.assertEqual(
            self.sent,
            [("/api/actions/undo", {"values": {"batch": "b1"}, "preview": False})],
        )
        self.changes = []
        self.assertEqual(self.run_main("undo", "b1")[0], 2)


class ProjectTrialTests(unittest.TestCase):
    def setUp(self):
        self.move = load("move-projects")

    def plan(self, *notes, tasks=(), goals=(), known=()):
        headers = [
            {"id": id, "vault": "", "closed": False, "fields": {"type": "project"} | f}
            for id, f in notes
        ]
        return self.move.make_plan(headers, list(tasks), list(goals), list(known))

    def test_the_values_of_a_note_become_the_values_of_a_record(self):
        note = ("Work/My boat", {"status": "idea", "priority": 2, "next": " Paint "})
        goal = {"id": "g1", "fields": {"links": ["/projects/plan/Work/My%20boat"]}}
        plan, again = (self.plan(note, goals=[goal]) for _ in range(2))
        (one,) = plan.records
        self.assertEqual(one["name"], "My boat")
        self.assertEqual(
            one["values"],
            {"status": "later", "priority": "2", "next": "Paint", "goal": "g1"},
        )
        self.assertEqual(plan.questions, [])
        self.assertEqual(plan.kept, {"type": 1})
        self.assertEqual(plan.records, again.records)

    def test_each_value_that_does_not_fit_needs_an_answer(self):
        for fields, name in (
            ({"status": "someday maybe"}, "status"),
            ({"priority": 4}, "priority"),
            ({"due": "soon"}, "due"),
            ({"due": "2030-02-30"}, "due"),
            ({"next": ["a", "b"]}, "next"),
            ({"next": "x" * 501}, "next"),
        ):
            with self.subTest(fields=fields):
                plan = self.plan(("Work/Boat", fields))
                self.assertEqual(len(plan.questions), 1)
                self.assertIn(f"Work/Boat: {name}:", plan.questions[0])
                self.assertNotIn(name, plan.records[0]["values"])

    def test_an_answer_replaces_the_value_of_a_note(self):
        headers = [
            {
                "id": "Work/Boat",
                "vault": "",
                "closed": False,
                "fields": {"priority": 4, "next": "Sand"},
            }
        ]
        answered = self.move.with_answers(headers, ["Work/Boat:priority=3"])
        plan = self.move.make_plan(answered, [], [], [])
        self.assertEqual(plan.questions, [])
        self.assertEqual(plan.records[0]["values"], {"priority": "3", "next": "Sand"})
        self.assertEqual(headers[0]["fields"]["priority"], 4)
        for wrong in (
            "Work/Boat:priority",
            "priority=3",
            "Work/Boat:owner=me",
            "Work/Gone:priority=3",
        ):
            with self.subTest(wrong), self.assertRaises(self.move.Failed):
                self.move.with_answers(headers, [wrong])

    def test_a_name_belongs_to_one_project(self):
        tasks = [
            {"fields": {"project": name}} for name in ("Boat", "Shed", "Gone", None)
        ]
        two = (("A/Boat", {}), ("B/Boat", {}), ("A/Shed", {}))
        plan = self.plan(*two, tasks=tasks)
        self.assertEqual(len(plan.questions), 1)
        self.assertIn("A/Boat, B/Boat", plan.questions[0])
        self.assertEqual(plan.linked, 1)
        self.assertIn("Gone: no open project", plan.remarks[0])
        plan = self.plan(("A/Boat", {}), known=[{"id": "x", "name": "Boat"}])
        self.assertIn("a record in the app", plan.questions[0])

    def test_closed_and_moved_projects_stay(self):
        closed = {"id": "A/Old", "vault": "", "closed": True, "fields": {}}
        moved = {"id": "A/New", "vault": "", "closed": False, "fields": {"record": "x"}}
        plan = self.move.make_plan([closed, moved], [], [], [])
        self.assertEqual((plan.records, plan.closed, plan.moved), ([], 1, 1))

    def test_the_report_only_reads(self):
        asked = []

        def call(url, path, *body):
            asked.append((path, body))
            return {"kinds": [{"records": "tasks"}], "records": [], "steps": []}

        headers = [
            {
                "id": "A/Boat",
                "file": "f",
                "vault": "",
                "closed": False,
                "fields": {"priority": 4},
            }
        ]
        with (
            mock.patch.object(self.move, "call", call),
            mock.patch.object(self.move, "read_headers", lambda _: headers),
            mock.patch.object(self.move, "not_committed", lambda _: False),
            redirect_stdout(StringIO()) as out,
            redirect_stderr(StringIO()),
        ):
            self.assertEqual(self.move.main([URL]), 1)
            headers[0]["fields"] = {}
            self.assertEqual(self.move.main([URL]), 0)
        self.assertTrue(all(body == () for _, body in asked))
        self.assertIn("Release it before a move", out.getvalue())


class ProjectMoveTests(unittest.TestCase):
    """The move with real files and Git, against an app in memory."""

    BOAT = "---\ntype: project\nstatus: active\npriority: 1\nsummary: >\n  Two\n  lines\nnext: 'Paint: blue'\ncreated: 2030-01-01\n---\n\n# Boat\n"
    SHED = "---\ntype: project\nstatus: waiting\n---\nWood\n"

    def setUp(self):
        self.move = load("move-projects")
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.move.RECOVERY = self.folder / "recovery"
        self.setting = self.folder / "folders"
        self.setting.write_text(f"Work = {self.folder}\n")
        self.boat, self.shed = (self.folder / f"{n}.md" for n in ("Boat", "Shed"))
        self.boat.write_text(self.BOAT)
        self.shed.write_text(self.SHED)
        self.git("init", "-q")
        self.commit()
        self.records, self.steps, self.writes = {}, [], []
        patch = mock.patch.object(self.move, "call", self.call)
        patch.start()
        self.addCleanup(patch.stop)

    def git(self, *args):
        own = (
            "-c",
            "core.hooksPath=/dev/null",
            "-c",
            "user.name=a",
            "-c",
            "user.email=a@example.com",
        )
        subprocess.run(["git", "-C", str(self.folder), *own, *args], check=True)

    def commit(self):
        self.git("add", ".")
        self.git("commit", "-qm", "x", "--allow-empty")

    def call(self, url, path, body=None, method=None):
        if body is not None:
            self.writes.append(path)
        if path == "/api/model":
            return {"kinds": [{"records": "projects"}]}
        if path == "/api/backups":
            return {"backup": "copy.sqlite"}
        if path == "/api/projects/next":
            return {"steps": self.steps}
        if method == "DELETE":
            key = path.rsplit("/", 1)[-1]
            self.assertEqual(body, {"revision": self.records[key]["revision"]})
            del self.records[key]
        elif path == "/api/records/projects" and body:
            fields = body["values"]
            self.records[body["id"]] = body | {"fields": fields, "revision": "r"}
        elif path != "/api/records/projects":
            return {"records": []}
        return {"records": list(self.records.values())}

    def run_main(self, *args):
        with redirect_stdout(StringIO()) as out, redirect_stderr(StringIO()) as err:
            code = self.move.main([URL, "--folders", str(self.setting), *args])
        return code, out.getvalue() + err.getvalue()

    def test_there_and_back(self):
        self.assertEqual(self.run_main()[0], 0)
        self.assertEqual(self.writes, [])
        self.assertEqual(self.run_main("--write")[0], 0)
        self.assertEqual(self.writes[0], "/api/backups")
        id = self.move.id_of("Work/Boat")
        self.assertEqual(
            self.boat.read_text(),
            f"---\ntype: project\nrecord: {id}\ncreated: 2030-01-01\n---\n\n# Boat\n",
        )
        self.assertEqual(self.records[id]["fields"]["next"], "Paint: blue")
        self.commit()
        self.records[id]["fields"] |= {"status": "done", "next": "Sail"}
        self.assertEqual(self.run_main("--back", "--write")[0], 0)
        self.assertEqual(self.records, {})
        text = self.boat.read_text()
        for line in ("status: done", "priority: 1", "next: Sail"):
            self.assertIn(f"\n{line}\n", text)
        self.assertNotIn("record:", text)
        self.assertEqual(self.shed.read_text(), self.SHED)

    def test_only_one_part_moves(self):
        self.assertEqual(self.run_main("--only", "Work/Shed", "--write")[0], 0)
        self.assertEqual(self.boat.read_text(), self.BOAT)
        self.assertEqual(len(self.records), 1)
        self.assertEqual(self.run_main("--only", "Wo", "--write")[0], 2)

    def test_a_conflict_keeps_the_link_and_retry_uses_the_new_revision(self):
        self.assertEqual(self.run_main("--write")[0], 0)
        self.commit()
        before = self.boat.read_text()
        boat = self.records[self.move.id_of("Work/Boat")]

        def conflict(url, path, body=None, method=None):
            if method == "DELETE":
                boat["fields"]["next"] = "Sail"
                boat["revision"] = "newer"
                raise self.move.Failed("409")
            return self.call(url, path, body, method)

        with mock.patch.object(self.move, "call", conflict):
            self.assertEqual(self.run_main("--back", "--write")[0], 2)
        self.assertEqual(self.boat.read_text(), before)
        self.assertEqual(self.run_main("--back", "--write")[0], 0)
        self.assertIn("next: Sail", self.boat.read_text())
        self.assertEqual(self.records, {})

    def test_a_lost_delete_answer_is_recoverable_without_overwriting_edits(self):
        self.assertEqual(self.run_main("--write")[0], 0)
        self.commit()
        before = self.boat.read_text()
        args = ("--only", "Work/Boat", "--back", "--write")

        def lose_answer(url, path, body=None, method=None):
            result = self.call(url, path, body, method)
            if method == "DELETE":
                raise self.move.Failed("Lost reply")
            return result

        with mock.patch.object(self.move, "call", lose_answer):
            self.assertEqual(self.run_main(*args)[0], 2)
        self.assertEqual(self.boat.read_text(), before)
        self.assertEqual(len(self.records), 1)
        [file] = self.move.RECOVERY.iterdir()
        self.assertEqual(stat.S_IMODE(file.stat().st_mode), 0o600)
        with mock.patch.object(
            self.move, "choose_url", return_value="http://localhost:2"
        ):
            self.assertEqual(self.run_main(*args)[0], 2)
        self.boat.write_text(before + "Edited\n")
        self.assertEqual(self.run_main(*args)[0], 1)
        self.assertEqual(self.boat.read_text(), before + "Edited\n")
        self.commit()
        self.assertEqual(self.run_main(*args)[0], 0)
        self.assertIn("Paint: blue", self.boat.read_text())
        self.assertNotIn("record:", self.boat.read_text())
        self.assertTrue(self.boat.read_text().endswith("Edited\n"))
        self.assertEqual(len(self.records), 1)
        self.assertEqual(list(self.move.RECOVERY.iterdir()), [])

    def test_a_return_can_resume_between_deletion_and_the_header_write(self):
        self.assertEqual(self.run_main("--write")[0], 0)
        self.commit()
        before = self.boat.read_bytes()
        with mock.patch.object(
            self.move, "set_headers", side_effect=OSError("interrupted")
        ):
            self.assertEqual(self.run_main("--back", "--write")[0], 2)
        self.assertEqual(self.records, {})
        self.assertEqual(self.boat.read_bytes(), before)
        self.assertEqual(self.run_main("--back", "--write")[0], 0)
        self.assertIn("Paint: blue", self.boat.read_text())
        self.assertEqual(self.shed.read_text(), self.SHED)
        self.assertEqual(list(self.move.RECOVERY.iterdir()), [])

    def test_a_record_only_field_stops_the_whole_return_before_writes(self):
        self.assertEqual(self.run_main("--write")[0], 0)
        self.commit()
        self.writes.clear()
        before = [f.read_bytes() for f in (self.boat, self.shed)]
        shed = self.records[self.move.id_of("Work/Shed")]
        shed["fields"].update(repository="sample", links=["/projects/a"], extra=1)
        code, message = self.run_main("--back", "--write")
        self.assertEqual(code, 1)
        for field in ("repository", "links", "extra"):
            self.assertIn(field, message)
        self.assertEqual(self.writes, [])
        self.assertEqual([f.read_bytes() for f in (self.boat, self.shed)], before)

    def test_a_return_refuses_the_same_note_id_in_two_folders(self):
        self.assertEqual(self.run_main("--write")[0], 0)
        other = self.folder / "other"
        other.mkdir()
        (other / self.boat.name).write_text(self.BOAT)
        self.setting.write_text(self.setting.read_text() + f"Work = {other}\n")
        self.commit()
        self.writes.clear()
        code, message = self.run_main("--back", "--write")
        self.assertEqual(code, 1)
        self.assertIn("more than one folder", message)
        self.assertEqual(self.writes, [])

    def test_a_change_of_somebody_else_stops_the_move(self):
        self.steps = [{"note": "Work/Shed"}]
        code, text = self.run_main("--write")
        self.assertEqual(code, 1)
        self.assertIn("Work/Shed: a next step waits", text)
        self.steps = []
        self.boat.write_text(self.BOAT + "More\n")
        code, text = self.run_main("--write")
        self.assertEqual(code, 1)
        self.assertIn("Work/Boat: the note is not committed", text)
        self.assertEqual(self.writes, [])

    def test_a_value_that_the_app_changed_stops_before_the_notes(self):
        real = self.call

        def shorter(url, path, body=None, method=None):
            if path == "/api/records/projects" and body:
                body = copy.deepcopy(body)
                body["values"].pop("next", None)
            return real(url, path, body, method)

        with mock.patch.object(self.move, "call", shorter):
            code, text = self.run_main("--write")
        self.assertEqual(code, 2)
        self.assertIn("No note was changed", text)
        self.assertEqual(self.boat.read_text(), self.BOAT)
        # The next run finds the wrong record and does not take it for its own.
        self.assertEqual(self.run_main("--write")[0], 2)
        self.assertEqual(self.boat.read_text(), self.BOAT)

    def test_a_move_that_stopped_goes_on(self):
        real, seen = self.move.set_headers, []

        def half(setting, edits):
            seen.append(len(edits))
            return real(setting, edits[:1])

        with mock.patch.object(self.move, "set_headers", half):
            self.assertEqual(self.run_main("--write")[0], 1)
        self.commit()
        self.assertEqual(self.run_main("--write")[0], 0)
        self.assertEqual((seen, len(self.records)), ([2], 2))
        for note in (self.boat, self.shed):
            self.assertIn("record: ", note.read_text())


class ScanTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.vault = Path(folder.name)
        self.scans = load("send-scans")
        self.sent = []

    def scan(self, stamp, flat="Invented flat", **files):
        folder = self.vault / "Areas/Housing" / flat / "Scans" / stamp
        folder.mkdir(parents=True)
        for name, value in files.items():
            (folder / f"{name}.json").write_text(json.dumps(value))

    def splat(self, flat, stamp):
        folder = self.vault / "captures/Rooms" / flat / stamp
        folder.mkdir(parents=True)
        (folder / "photo.jpg").write_bytes(b"private")
        path = folder / "splat.ply"
        path.write_bytes(b"trained")
        return path

    def run_main(self, *args, fail=False, known=None):
        def call(url, path, body=None, method="GET"):
            self.sent.append((method, path, body))
            if path == self.scans.SPLATS:
                return {"splats": known or []}
            if fail:
                raise self.scans.Failed("The app answered 422: No.")
            return {"stored": True, "bytes": 4}

        with (
            mock.patch.object(self.scans, "call", call),
            mock.patch.dict(
                "os.environ",
                {
                    "SJEL_VAULT": str(self.vault),
                    "SJEL_CAPTURES": str(self.vault / "captures"),
                },
            ),
            redirect_stdout(StringIO()) as out,
            redirect_stderr(StringIO()) as err,
        ):
            code = self.scans.main([URL, *args])
        self.assertNotIn("Invented", out.getvalue() + err.getvalue())
        self.error = err.getvalue()
        return code, out.getvalue()

    def test_selected_scan_and_splat_share_the_vault_name(self):
        flat, stamp = "Invented Café", "2030-01-02_1234"
        decomposed = "Invented Cafe\u0301"
        for name, date in ((decomposed, stamp), (flat, "2030-01-03"), ("Other", stamp)):
            self.scan(date, name, objects={"objects": []}, room={"walls": [{}]})
        selected = self.splat(flat, stamp)
        self.splat(flat, "2030-01-03")
        self.splat("Other", stamp)
        args = ["--flat", flat, "--stamp", stamp]
        with mock.patch.object(
            self.scans, "compress", return_value=b"tiny"
        ) as compress:
            self.assertEqual(self.run_main(*args)[0], 0)
            self.assertEqual(self.sent, [])
            compress.assert_not_called()
            self.assertEqual(self.run_main(*args, "--write")[0], 0)
            compress.assert_called_once_with(selected)
        listed, plan, splat = self.sent
        self.assertEqual(listed, ("GET", self.scans.SPLATS, None))
        self.assertEqual(plan[:2], ("PUT", self.scans.SCANS))
        self.assertEqual(plan[2]["stamp"], stamp)
        self.assertEqual(plan[2]["plan"], {"walls": [{}]})
        source = hashlib.sha256(b"trained").hexdigest()
        url = (
            f"/api/rooms/splats/{quote(plan[2]['flat'])}/{stamp}?source={source}&start="
        )
        self.assertEqual(splat, ("PUT", url, b"tiny"))
        self.assertNotIn("private", str(self.sent))

        # A previous upload used the other spelling. Keep its exact key.
        self.sent.clear()
        known = [{"flat": flat, "stamp": stamp, "source": source, "start": ""}]
        with mock.patch.object(self.scans, "compress") as compress:
            code, text = self.run_main(
                "--flat", decomposed, "--stamp", stamp, "--write", known=known
            )
            self.assertEqual(code, 0)
            self.assertIn("already", text)
            compress.assert_not_called()
        self.assertEqual(len(self.sent), 2)
        self.assertEqual(self.sent[1][2]["flat"], flat)

    def test_missing_or_incomplete_selection_sends_nothing(self):
        flat, stamp = "Invented flat", "2030-01-01"
        self.scan(stamp, objects={"objects": []}, room={"walls": [{}]})
        self.scan("2030-01-02", objects={"objects": []})
        self.splat(flat, "2030-01-02")
        for args in (
            ["--flat", flat],
            ["--stamp", stamp],
            ["--flat", flat, "--stamp", stamp],
            ["--flat", flat, "--stamp", "2030-01-02"],
            ["--flat", "../Other", "--stamp", stamp],
            ["--flat", "*", "--stamp", stamp],
        ):
            self.assertNotEqual(self.run_main(*args, "--write")[0], 0)
            self.assertTrue(self.error)
        self.assertEqual(self.sent, [])

    def test_selected_splat_cannot_point_to_another_capture(self):
        flat, stamp = "Invented flat", "2030-01-01"
        self.scan(stamp, objects={"objects": []}, room={"walls": [{}]})
        other = self.splat("Other", stamp)
        folder = other.parent.parent.parent / flat / stamp
        folder.mkdir(parents=True)
        (folder / "splat.ply").symlink_to(other)
        code, _ = self.run_main("--flat", flat, "--stamp", stamp, "--write")
        self.assertNotEqual(code, 0)
        self.assertIn("symbolic links", self.error)
        self.assertEqual(self.sent, [])

    def test_a_refused_selected_plan_stops_the_splat(self):
        flat, stamp = "Invented flat", "2030-01-01"
        self.scan(stamp, objects={"objects": []}, room={"walls": [{}]})
        self.splat(flat, stamp)
        with mock.patch.object(self.scans, "compress") as compress:
            code, _ = self.run_main(
                "--flat", flat, "--stamp", stamp, "--write", fail=True
            )
            self.assertNotEqual(code, 0)
            self.assertIn("422", self.error)
            compress.assert_not_called()

    def points(self, folder, back):
        """A sofa of 2 by 1 m at x 3, z 4, turned by a quarter, with its back at one end of its depth."""
        rows = []
        for i in range(400):
            across, along = (i % 20) / 10 - 0.95, (i // 20) / 20 - 0.475
            height = 0.8 if along * back > 0.3 else 0.4
            # The depth of a piece that is turned by 90 degrees runs along -x.
            rows.append((3 - along, height, 4 + across, 200, 100, 50))
        head = "ply\nformat binary_little_endian 1.0\nelement vertex 400\n"
        head += "".join(f"property float {n}\n" for n in "xyz")
        head += "".join(f"property uchar {n}\n" for n in ("red", "green", "blue"))
        (folder / "points.ply").write_bytes(
            f"{head}end_header\n".encode()
            + b"".join(struct.pack("<fffBBB", *row) for row in rows)
        )
        one = [float(i % 5 == 0) for i in range(16)]
        (folder / "capture.json").write_text(json.dumps({"room_from_capture": one}))

    def test_the_points_tell_which_way_a_sofa_looks(self):
        flat, stamp = "Invented flat", "2030-01-01"
        turned = [0, 0, 1, 0, 0, 1, 0, 0, -1, 0, 0, 0, 3, 0.4, 4, 1]
        pieces = [
            {"id": n, "category": n, "source_id": "S", "dimensions_m": [2, 0.8, 1]}
            for n in ("sofa", "table")
        ]
        self.scan(
            stamp,
            objects={"objects": pieces},
            room={
                "walls": [{}],
                "objects": [{"identifier": "S", "transform": turned}],
            },
        )
        splat = self.splat(flat, stamp)
        args = ("--flat", flat, "--stamp", stamp, "--write")
        for back, front in ((-1, 1), (1, -1)):
            self.points(splat.parent, back)
            self.sent.clear()
            with mock.patch.object(self.scans, "compress", return_value=b"tiny"):
                code, text = self.run_main(*args)
            self.assertEqual(code, 0)
            self.assertIn("1 sofa turned", text)
            path = f"/api/rooms/fronts/{quote(flat)}/{stamp}"
            self.assertEqual(
                self.sent[-1], ("PUT", path, {"sofa": {"x": 0, "y": front}})
            )
        # A broken file says nothing about the sofa and stops nothing.
        (splat.parent / "points.ply").write_bytes(b"ply\nend_header\n")
        self.sent.clear()
        with mock.patch.object(self.scans, "compress", return_value=b"tiny"):
            self.assertEqual(self.run_main(*args)[0], 0)
        self.assertNotIn("fronts", str(self.sent))

    def test_empty_scan_does_not_block_a_structure_with_walls_in_rooms(self):
        objects = {"objects": []}
        self.scan("2030-01-01", objects=objects, room={"walls": [], "floors": []})
        self.scan(
            "2030-01-02",
            objects=objects,
            structure={"walls": [], "rooms": [{"walls": [{}]}]},
        )
        code, text = self.run_main("--write")
        self.assertEqual(code, 0)
        self.assertIn("2030-01-01: empty scan, skipped", text)
        self.assertEqual([body["stamp"] for _, _, body in self.sent], ["2030-01-02"])
        self.assertEqual(self.run_main("--write", fail=True)[0], 1)

    def test_a_scan_is_sent_with_the_plan_of_all_rooms(self):
        objects = {"units": "meters", "objects": [{"id": "a"}]}
        self.scan("2026-01-31_1830", objects=objects, room={"r": 1}, structure={"s": 1})
        self.scan("2026-02-01", room={"r": 1})
        self.scan("not a scan", objects=objects, room={"r": 1})
        code, text = self.run_main()
        self.assertEqual((code, self.sent), (0, []))
        self.assertIn("2026-02-01: no measured furniture", text)
        self.assertIn("2 scans", text)
        code, text = self.run_main("--write")
        [(method, path, body)] = self.sent
        self.assertEqual((code, method, path), (0, "PUT", "/api/rooms/scans"))
        self.assertEqual((body["flat"], body["plan"]), ("Invented flat", {"s": 1}))
        self.assertIn("1 objects, stored", text)

    def test_a_splat_is_sent_once_with_a_place_to_stand(self):
        folder = self.vault / "captures/Rooms/Invented flat/2026-01-31_1830"
        folder.mkdir(parents=True)
        (folder / "splat.ply").write_bytes(b"trained")

        # Two photos look the same way near each other, and a third one looks back.
        def pose(x, way):
            return [[way, 0, 0, x], [0, 1, 0, 1.5], [0, 0, way, 2], [0, 0, 0, 1]]

        frames = [{"transform_matrix": pose(*p)} for p in ((9, -1), (1, 1), (1.5, 1))]
        (folder / "transforms.json").write_text(json.dumps({"frames": frames}))
        # The capture is moved by one metre along x.
        room = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1, 0, 0, 1]
        (folder / "capture.json").write_text(json.dumps({"room_from_capture": room}))
        calls, known = [], []

        def call(_url, path, body=None, method=None):
            calls.append((method, path, body))
            return {"splats": known, "bytes": 4}

        def send():
            calls.clear()
            with (
                mock.patch.object(self.scans, "call", call),
                mock.patch.object(self.scans, "compress", lambda _: b"tiny"),
                redirect_stdout(StringIO()) as out,
            ):
                failed = self.scans.send_splats(
                    URL, self.vault, self.vault / "captures", True
                )
            self.assertNotIn("Invented", out.getvalue())
            return failed, out.getvalue()

        self.assertEqual(send()[0], 0)
        source = hashlib.sha256(b"trained").hexdigest()
        path = f"/api/rooms/splats/Invented%20flat/2026-01-31_1830?source={source}"
        start = "2.0000,1.5000,2.0000,0.0000,0.0000"
        self.assertEqual(calls[1], ("PUT", f"{path}&start={start}", b"tiny"))
        known.append(
            {
                "flat": "Invented flat",
                "stamp": "2026-01-31_1830",
                "source": source,
                "start": start,
            }
        )
        self.assertIn("has it already", send()[1])
        self.assertEqual(len(calls), 1)
        # Another start is sent again, although the training is the same.
        known[0]["start"] = ""
        self.assertIn("stored", send()[1])
        self.assertEqual(len(calls), 2)

        # The photo that looks back sees the furniture. A wall hides it again.
        def at(x, z):
            return [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, 0, z, 1]

        plan = {"walls": [], "objects": [{"transform": at(10, 5)}]}
        self.assertTrue(self.scans.find_start(folder, plan).startswith("10.0000,"))
        plan["walls"] = [{"transform": at(10, 3.5), "dimensions": [4, 2.5, 0]}]
        self.assertEqual(self.scans.find_start(folder, plan), start)
        # The plan of several rooms can have its parts only in the rooms.
        self.assertEqual(self.scans.find_start(folder, {"rooms": [plan]}), start)

    def test_a_refused_scan_gives_an_error(self):
        self.scan("2026-01-31", objects={"objects": []}, room={})
        code, text = self.run_main("--write", fail=True)
        self.assertEqual(code, 1)
        self.assertIn("answered 422", text)


class AddressTests(unittest.TestCase):
    def test_only_https_or_localhost(self):
        api = load("trips_api.py")
        self.assertEqual(api.base_url("https://a.example/x"), "https://a.example")
        self.assertEqual(api.base_url(URL), URL)
        for wrong in ("http://a.example", "a.example", "file:///x"):
            with self.assertRaises(argparse.ArgumentTypeError):
                api.base_url(wrong)

    def test_a_missing_record_is_not_a_missing_address(self):
        api = load("trips_api.py")
        for body, reason in (
            (b'{"error": "This change does not exist."}', "This change does not exist"),
            (b'{"message": "Not Found"}', "Release the web app first"),
        ):
            error = urllib.error.HTTPError(URL, 404, "Not Found", {}, BytesIO(body))
            with mock.patch.object(api.urllib.request, "build_opener") as opener:
                opener.return_value.open.side_effect = error
                with self.assertRaisesRegex(api.Failed, reason):
                    api.call(URL, "/api/x")


if __name__ == "__main__":
    unittest.main()
