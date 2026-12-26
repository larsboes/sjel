"""Offline tests for drive-publish. Temporary vaults, a temporary exclude list and a fake gog."""

from __future__ import annotations

import io
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import drive_publish as dp

NOTE = """---
type: place
icon: LiLandmark
trips:
  - "[[Atlas/Events/Trips/Testville/Testville|Testville]]"
coordinates: [51.5, -0.1]
---

# Museum

> [!info]- Opening hours
> Daily [[Atlas/Places/Bridge#Access|from the bridge]].

> [!trip-leg|out] Out · Sat
> Train to [[Testville]].

![[photo.jpg]]
![[Testville Places.base#Stops]]
%% private aside %%
```base
views: []
```
"""


class FakeGog:
    def __init__(self) -> None:
        self.docs: dict[str, dict] = {}
        self.calls: list[list[str]] = []
        self.clock = 0
        self.created = 0
        self.fail_next_write = False

    def __call__(self, args: list[str]) -> dict:
        self.calls.append(args)
        if args[:2] == ["docs", "create"]:
            self.created += 1
            doc_id = f"doc{self.created}"
            self.docs[doc_id] = {
                "name": args[2],
                "text": Path(args[args.index("--file") + 1]).read_text(),
            }
            self._touch(doc_id)
            return {"file": {"id": doc_id}}
        if args[:2] == ["docs", "write"]:
            self.docs[args[2]]["text"] = Path(
                args[args.index("--file") + 1]
            ).read_text()
            self._touch(args[2])
            if (
                self.fail_next_write
            ):  # the write lands in Drive, but the response times out
                self.fail_next_write = False
                raise dp.PublishError(
                    "gog docs write: timeout awaiting response headers"
                )
            return {}
        if args[:2] == ["drive", "get"]:
            if args[2] not in self.docs:
                raise dp.PublishError("not found")
            return {
                "file": {
                    "name": self.docs[args[2]]["name"],
                    "modifiedTime": self.docs[args[2]]["modified"],
                }
            }
        if args[:2] == ["docs", "cat"]:
            if args[2] not in self.docs:
                raise dp.PublishError("not found")
            return {"text": self.docs[args[2]]["text"]}
        if args[:2] == ["drive", "rename"]:
            self.docs[args[2]]["name"] = args[3]
            self._touch(args[2])
            return {}
        raise AssertionError(f"unexpected gog call {args}")

    def _touch(self, doc_id: str) -> None:
        self.clock += 1
        self.docs[doc_id]["modified"] = f"t{self.clock}"


class Env:
    def __init__(self, tmp: Path) -> None:
        self.vault = tmp / "vault"
        self.state = tmp / "state"
        git_dir = tmp / "history.git"
        subprocess.run(["git", "init", "-q", "--bare", str(git_dir)], check=True)
        (git_dir / "info").mkdir(exist_ok=True)
        (git_dir / "info" / "exclude").write_text("_private/\nAtlas/Places/Secret.md\n")
        self.scope = tmp / "scope.toml"
        self.scope.write_text(
            f'folder_id = "F1"\nexclude_git_dir = "{git_dir}"\ninclude = ["Atlas/Places/"]\n'
        )
        self.write("Atlas/Places/Museum.md", NOTE)

    def write(self, rel: str, text: str) -> None:
        (self.vault / rel).parent.mkdir(parents=True, exist_ok=True)
        (self.vault / rel).write_text(text)

    def run(self, gog: FakeGog, *extra: str) -> tuple[int, str]:
        out = io.StringIO()
        args = dp.build_parser().parse_args(
            [
                "--vault",
                str(self.vault),
                "--state-dir",
                str(self.state),
                "--scope",
                str(self.scope),
                *extra,
            ]
        )
        return dp.cmd_publish(args, run=gog, out=out), out.getvalue()

    def state_data(self) -> dict:
        return json.loads((self.state / "docs.json").read_text())


class RenderTest(unittest.TestCase):
    def test_obsidian_syntax_becomes_plain_markdown(self):
        md = dp.render("Atlas/Places/Museum.md", NOTE)
        self.assertTrue(
            md.startswith("# Museum\n\nVault note: Atlas/Places/Museum.md.")
        )
        self.assertIn("- trips: Testville", md)
        self.assertIn("- coordinates: 51.5, -0.1", md)
        self.assertNotIn("icon", md)
        self.assertIn("> **Info:** Opening hours", md)
        self.assertIn("Daily from the bridge.", md)
        self.assertIn("> **Out · Sat**", md)
        self.assertIn("Train to Testville.", md)
        self.assertIn("(Obsidian view: Testville Places › Stops)", md)
        for gone in ("photo.jpg", "private aside", "[[", "[!", "views: []"):
            self.assertNotIn(gone, md)

    def test_title_heading_added_when_missing(self):
        self.assertTrue(dp.render("A/Plain.md", "Just text.\n").startswith("# Plain\n"))

    def test_link_text(self):
        self.assertEqual(dp.link_text("A/B/Note#Part", None), "Note › Part")
        self.assertEqual(dp.link_text("Note#^block", None), "Note › block")
        self.assertEqual(dp.link_text("Note", "Alias"), "Alias")

    def test_shared_names_get_the_folder(self):
        titles = dp.doc_titles(["A/X/Notes.md", "A/Y/Notes.md", "A/Solo.md"])
        self.assertEqual(
            titles,
            {
                "A/X/Notes.md": "Notes (X)",
                "A/Y/Notes.md": "Notes (Y)",
                "A/Solo.md": "Solo",
            },
        )


class ScopeTest(unittest.TestCase):
    def test_default_scope_excludes_old_records(self):
        scope = Path(__file__).with_name("scope.toml")
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / "drive-publish.json"
            config.write_text('{"folder_id":"F"}')
            with patch.object(dp, "CONFIG", config):
                self.assertEqual(list(dp.load_scope(scope).include), ["Knowledge/"])

    def test_exclude_list_and_scope_apply(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = Env(Path(tmp))
            env.write("Atlas/Places/Secret.md", "x")
            env.write("Atlas/Places/.hidden/Note.md", "x")
            env.write("Atlas/People/Someone.md", "x")
            env.write("Atlas/Places/photo.jpg", "x")
            self.assertEqual(
                dp.scoped_notes(env.vault, dp.load_scope(env.scope)),
                ["Atlas/Places/Museum.md"],
            )

    def test_folder_comes_from_the_config(self):
        with tempfile.TemporaryDirectory() as tmp:
            scope, config = Path(tmp) / "scope.toml", Path(tmp) / "drive-publish.json"
            scope.write_text('exclude_git_dir = "x"\ninclude = ["Atlas/Places/"]\n')
            with patch.object(dp, "CONFIG", config):
                with self.assertRaisesRegex(dp.PublishError, "no Drive folder: copy"):
                    dp.load_scope(scope)
                config.write_text("{}")
                with self.assertRaisesRegex(dp.PublishError, "set folder_id in"):
                    dp.load_scope(scope)
                config.write_text('{"folder_id": "F2"}')
                self.assertEqual(dp.load_scope(scope).folder_id, "F2")

    def test_scope_rejects_paths_outside_the_vault(self):
        with tempfile.TemporaryDirectory() as tmp:
            scope = Path(tmp) / "scope.toml"
            scope.write_text(
                'folder_id = "F"\nexclude_git_dir = "x"\ninclude = ["../Elsewhere/"]\n'
            )
            with self.assertRaises(dp.PublishError):
                dp.load_scope(scope)


class PublishTest(unittest.TestCase):
    def test_a_silent_gog_failure_names_its_exit_code(self):
        silent = subprocess.CompletedProcess([], 3, "", "\n")
        with (
            patch.object(dp.subprocess, "run", return_value=silent),
            self.assertRaisesRegex(dp.PublishError, "gog docs create: exit code 3"),
        ):
            dp.gog(["docs", "create"])

    def test_dry_run_calls_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            env, gog = Env(Path(tmp)), FakeGog()
            code, out = env.run(gog)
            self.assertEqual((code, gog.calls), (0, []))
            self.assertIn("create  Atlas/Places/Museum.md", out)
            self.assertFalse((env.state / "docs.json").exists())

    def test_create_then_unchanged_then_update(self):
        with tempfile.TemporaryDirectory() as tmp:
            env, gog = Env(Path(tmp)), FakeGog()
            env.run(gog, "--write")
            self.assertEqual(gog.docs["doc1"]["name"], "Museum")
            self.assertEqual(
                env.state_data()["Atlas/Places/Museum.md"]["doc_id"], "doc1"
            )

            calls = len(gog.calls)
            code, out = env.run(gog, "--write")
            self.assertEqual((code, len(gog.calls)), (0, calls))
            self.assertIn("1 ok", out)

            env.write("Atlas/Places/Museum.md", NOTE.replace("Daily", "Weekdays"))
            env.run(gog, "--write")
            self.assertEqual(len(gog.docs), 1)
            self.assertIn("Weekdays", gog.docs["doc1"]["text"])

    def test_doc_edited_in_drive_is_skipped(self):
        with tempfile.TemporaryDirectory() as tmp:
            env, gog = Env(Path(tmp)), FakeGog()
            env.run(gog, "--write")
            gog.docs["doc1"]["text"] = "edited on the phone"
            gog._touch("doc1")
            env.write("Atlas/Places/Museum.md", NOTE.replace("Daily", "Weekdays"))
            code, out = env.run(gog, "--write")
            self.assertEqual(code, 1)
            self.assertIn("edited in Drive", out)
            self.assertEqual(gog.docs["doc1"]["text"], "edited on the phone")

    def test_modified_time_drift_alone_is_not_an_edit(self):
        with tempfile.TemporaryDirectory() as tmp:
            env, gog = Env(Path(tmp)), FakeGog()
            env.run(gog, "--write")
            gog._touch(
                "doc1"
            )  # Drive post-processing moves modifiedTime, text unchanged
            env.write("Atlas/Places/Museum.md", NOTE.replace("Daily", "Weekdays"))
            code, _ = env.run(gog, "--write")
            self.assertEqual(code, 0)
            self.assertIn("Weekdays", gog.docs["doc1"]["text"])

    def test_timed_out_write_is_retried_not_reported_as_an_edit(self):
        with tempfile.TemporaryDirectory() as tmp:
            env, gog = Env(Path(tmp)), FakeGog()
            env.write("Atlas/Places/Other.md", "# Other\n")
            env.run(gog, "--write")
            env.write("Atlas/Places/Museum.md", NOTE.replace("Daily", "Weekdays"))
            env.write("Atlas/Places/Other.md", "# Other\n\nChanged.\n")
            gog.fail_next_write = True
            code, out = env.run(gog, "--write")
            self.assertEqual(code, 1)
            self.assertIn("1 failed", out)
            self.assertIn(
                "Changed.", gog.docs["doc2"]["text"]
            )  # the run went on after the failure
            code, out = env.run(gog, "--write")
            self.assertEqual(code, 0)
            self.assertNotIn("edited in Drive", out)

    def test_doc_deleted_in_drive_is_recreated(self):
        with tempfile.TemporaryDirectory() as tmp:
            env, gog = Env(Path(tmp)), FakeGog()
            env.run(gog, "--write")
            del gog.docs["doc1"]
            env.write("Atlas/Places/Museum.md", NOTE.replace("Daily", "Weekdays"))
            env.run(gog, "--write")
            self.assertEqual(
                env.state_data()["Atlas/Places/Museum.md"]["doc_id"], "doc2"
            )

    def test_removed_note_is_reported_not_deleted(self):
        with tempfile.TemporaryDirectory() as tmp:
            env, gog = Env(Path(tmp)), FakeGog()
            env.run(gog, "--write")
            (env.vault / "Atlas/Places/Museum.md").unlink()
            code, out = env.run(gog, "--write")
            self.assertEqual(code, 0)
            self.assertIn("stale   Atlas/Places/Museum.md", out)
            self.assertIn("doc1", gog.docs)


if __name__ == "__main__":
    unittest.main()
