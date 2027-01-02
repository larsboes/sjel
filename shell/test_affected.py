import contextlib
import importlib.machinery
import importlib.util
import io
import os
import re
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
loader = importlib.machinery.SourceFileLoader("affected", str(HERE / "affected"))
spec = importlib.util.spec_from_loader("affected", loader)
affected = importlib.util.module_from_spec(spec)
loader.exec_module(affected)

ROOT = HERE.parent


def reach(*changed: str) -> set[str]:
    return set(affected.affected(ROOT, list(changed)))


class Affected(unittest.TestCase):
    def test_quick_stops_at_the_owner(self):
        self.assertEqual(
            affected.quick(["sjel-kit/Sources/View.swift"], False), ["sjel-kit"]
        )
        self.assertEqual(affected.quick(["ios/Sjel/View.swift"], False), ["ios/Sjel"])
        self.assertEqual(affected.quick(["docs/Design.md"], False), [])
        self.assertEqual(affected.quick(["web/src/Page.svelte"], True), ["web/quick"])
        self.assertEqual(
            affected.quick(["web/src/Page.svelte", "web/test/server.test.ts"], True),
            ["web"],
        )
        self.assertIn("web/scripts", affected.quick(["web/send-scans"], True))
        self.assertNotIn("web", affected.quick(["web/send-scans"], True))
        self.assertNotIn("web", affected.quick(["rail/service.py"], True))
        self.assertEqual(reach("Package.swift"), affected.PACKAGES)

    def test_a_shared_package_reaches_everything_built_from_it(self):
        self.assertEqual(
            reach("sjel-kit/Sources/SjelKit/SjelTokens.swift"),
            {
                "sjel-kit",
                "soundscape",
                "photo-review",
                "rooms",
                "homelab",
                "mac/Sjel",
                "ios/Sjel",
                "ios/flows",
                "record-contract",
            },
        )

    def test_an_app_reaches_only_itself(self):
        self.assertEqual(
            reach("ios/Sjel/Sources/App/TodayView.swift"), {"ios/Sjel", "ios/flows"}
        )
        self.assertEqual(reach("mac/Sjel/build.py"), {"mac/Sjel"})

    def test_python_experiments_do_not_reach_swift_but_resources_do(self):
        self.assertEqual(reach("vault-intake/Experiments/new_job.py"), set())
        for path in (
            "Sources/VaultIntakeKit/FilingKeywords.json",
            "Package.swift",
            "new.input",
        ):
            self.assertEqual(
                reach(f"vault-intake/{path}"), {"mac/Sjel", "vault-intake"}
            )

    def test_a_script_that_the_mac_tests_run_reaches_the_mac(self):
        self.assertEqual(reach("security/remediate.py"), {"mac/Sjel"})

    def test_the_web_app_reaches_the_contract_with_the_record_store(self):
        for path in (
            "web/src/hooks.server.ts",
            "web/src/routes/api/records/[kind]/+server.ts",
            "web/src/routes/api/calendar/hours/+server.ts",
            "web/src/routes/api/search/+server.ts",
        ):
            with self.subTest(path=path):
                self.assertEqual(reach(path), {"record-contract"})

    def test_the_contract_follows_the_imports_of_the_web_app(self):
        self.assertEqual(reach("web/src/lib/server/database.ts"), {"record-contract"})
        self.assertEqual(
            reach(
                "web/src/routes/tools/view.ts",
                "web/unlock-node",
            ),
            set(),
        )
        for name in [*affected.STARTS["record-contract"], *affected.WEB_BUILD]:
            self.assertTrue((ROOT / name).exists(), name)

    def test_an_import_without_a_file_counts_the_whole_web_app(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            (root / "web").mkdir()
            start = root / "web/start.ts"
            (root / "web/part.ts").write_text("export const a = 1;")
            start.write_text("import { a } from './part.js';")
            self.assertEqual(
                affected.imported(root, ["web/start.ts"]),
                {"web/start.ts", "web/part.ts"},
            )
            start.write_text("import { b } from './gone.js';")
            self.assertEqual(affected.imported(root, ["web/start.ts"]), {"web"})

    def test_a_web_page_reaches_no_swift(self):
        self.assertEqual(
            reach(
                "web/src/routes/rooms/+page.svelte",
                "web/src/routes/+page.server.ts",
                "web/src/app.css",
                "web/src/lib/server/map/map.test.ts",
            ),
            set(),
        )

    def test_a_web_file_that_the_swift_tests_read_reaches_them(self):
        self.assertIn("sjel-kit", reach("web/src/lib/screens/map.html"))
        self.assertIn("sjel-kit", reach("web/src/routes/api/today/today-v1.json"))

    def test_prose_and_unrelated_tools_reach_nothing(self):
        self.assertEqual(
            reach("docs/Vision.md", "ios/Sjel/README.md", "rail/rail.py"), set()
        )

    def test_a_folder_with_the_same_start_is_another_folder(self):
        self.assertEqual(reach("rooms-old/file.swift"), set())

    def test_the_gate_or_an_unknown_base_reaches_everything(self):
        self.assertEqual(reach("shell/verify-all"), set(affected.SUITES))
        self.assertEqual(affected.affected(ROOT, None), list(affected.SUITES))

    def test_only_the_full_run_has_the_flows(self):
        def printed(*argv):
            output = io.StringIO()
            changed = mock.patch.object(affected, "changed_files", lambda *_: None)
            passed = mock.patch.object(affected, "has_passed", lambda *_, **__: False)
            tools = mock.patch.object(affected, "tool_versions", return_value="test")
            with changed, passed, tools, contextlib.redirect_stdout(output):
                self.assertEqual(affected.main(list(argv)), 0)
            return output.getvalue().split()

        self.assertEqual(printed("--all"), list(affected.SUITES))
        self.assertEqual(printed("--pending", "--all"), list(affected.SUITES))
        rest = [suite for suite in affected.SUITES if suite != "ios/flows"]
        for mode in ("--changed", "--release"):
            self.assertEqual(printed(mode), rest)
            self.assertEqual(printed("--pending", mode), rest)

    def test_every_repo_folder_in_the_mac_tests_is_declared(self):
        text = "".join(p.read_text() for p in (ROOT / "mac/Sjel/Tests").glob("*.swift"))
        folders = set(re.findall(r'TestPaths\.repo\.appending\(path: "([^"/]+)/', text))
        self.assertTrue(folders)
        self.assertLessEqual(folders, set(affected.READS["mac/Sjel"]))

    def test_changes_include_commits_edits_new_and_moved_files(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)

            def git(*args):
                identity = ["-c", "user.name=t", "-c", "user.email=t@example.com"]
                subprocess.run(
                    ["git", "-C", folder, *identity, *args],
                    check=True,
                    capture_output=True,
                )

            git("init", "-b", "main")
            self.assertIsNone(affected.changed_files(root))
            for name in ("edited", "moved", "same"):
                (root / name).write_text(name)
            git("add", ".")
            git("commit", "-m", "a")
            git("update-ref", "refs/remotes/origin/main", "HEAD")
            (root / "committed").write_text("x")
            git("mv", "moved", "target")
            git("add", ".")
            git("commit", "-m", "b")
            (root / "edited").write_text("y")
            (root / "new ü").write_text("z")
            self.assertEqual(
                sorted(affected.changed_files(root)),
                ["committed", "edited", "moved", "new ü", "target"],
            )
            git("add", ".")
            git("commit", "-m", "c")
            git("tag", "v1")
            (root / "later").write_text("z")
            self.assertEqual(affected.changed_files(root, "v1"), ["later"])
            self.assertIsNone(affected.changed_files(root, "v0"))


class Remembered(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name) / "repo"
        subprocess.run(["git", "init", "-q", self.root], check=True)
        for name in ("rooms/Room.swift", "rooms/README.md", "rail/rail.py"):
            self.write(name, "1")
        for name, value in {
            "PASSED": Path(folder.name) / "passed",
            "tool_versions": lambda: self.tools,
        }.items():
            patcher = mock.patch.object(affected, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.tools = "Xcode 1"

    def write(self, name, text):
        file = self.root / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)

    def passed(self):
        return affected.has_passed(self.root, "rooms")

    def test_the_same_files_count_and_any_change_does_not(self):
        self.assertFalse(self.passed())
        self.assertEqual(affected.record(self.root, "rooms", ["true"]), 0)
        self.write("rooms/README.md", "2")
        self.write("rail/rail.py", "2")
        self.assertTrue(self.passed())
        self.write("rooms/New.swift", "1")
        self.assertFalse(self.passed())
        (self.root / "rooms/New.swift").unlink()
        self.assertTrue(self.passed())
        self.write("rooms/Room.swift", "2")
        self.assertFalse(self.passed())

    def test_only_the_reading_check_counts_python_in_the_build_fingerprint(self):
        path = "vault-intake/Experiments/search.py"
        self.write("mac/Sjel/project.yml", "path: ../../vault-intake")
        self.write(path, "old")
        before = affected.contents(self.root, set())
        self.write(path, "new")
        after = affected.contents(self.root, set())
        for suite in ("mac/Sjel", "vault-intake", "vault-intake/reading"):
            changed = affected.mark(
                self.root, suite, self.tools, before
            ) != affected.mark(self.root, suite, self.tools, after)
            self.assertEqual(changed, suite == "vault-intake/reading")
        self.assertEqual(affected.differences(self.root, before, ["mac/Sjel"]), [])
        self.assertEqual(affected.differences(self.root, before, []), [path])

    def test_web_checks_count_only_their_own_files_and_shared_inputs(self):
        app = {"web", "web + smoke", "web/quick"}
        scripts = {"web/scripts"}
        shared = app | scripts
        for path, want in {
            "web/README.md": set(),
            "web/src/README.md": shared,
            "web/src/routes/+page.svelte": app,
            "web/src/app.css": app,
            "web/static/icon.png": app,
            "web/test/flows-browser.js": app,
            "web/test/server.test.ts": app,
            "web/film_index.py": scripts,
            "web/trips_api.py": scripts,
            "web/note_links.py": scripts,
            "web/room_points.py": scripts,
            "web/render-room": scripts,
            "web/send-films": scripts,
            "web/test/test_new.py": scripts,
            "web/src/lib/server/shape.ts": shared,
            "web/src/lib/server/shape.test.ts": app,
            "web/load-trips": shared,
            "web/smoke": shared,
            "web/samples/trips-2027.json": shared,
            "web/new-command": shared,
            "web/src-other/data": shared,
            "rail/service.py": shared,
            "shell/affected": shared,
        }.items():
            before = {}
            after = {path: "new"}
            changed = {
                name
                for name in shared
                if affected.mark(self.root, name, self.tools, before)
                != affected.mark(self.root, name, self.tools, after)
            }
            self.assertEqual(changed, want, path)
            if path not in affected.GATE:
                # GitHub uses --files to decide whether to build the web app.
                output = io.StringIO()
                with (
                    mock.patch.object(affected, "changed_files", return_value=[path]),
                    contextlib.redirect_stdout(output),
                ):
                    self.assertEqual(affected.main(["--files", "web"]), 0)
                self.assertEqual(
                    output.getvalue().splitlines(),
                    [path] if "web" in want else [],
                    path,
                )

    def test_standalone_results_travel_between_checkouts_but_never_clear_the_gate(self):
        self.assertEqual(affected.record(self.root, "rooms", ["true"], single=True), 0)
        other = self.root.parent / "second"
        subprocess.run(["git", "init", "-q", other], check=True)
        (other / "rooms").mkdir()
        (other / "rooms/Room.swift").write_text("1")
        self.assertTrue(affected.has_passed(other, "rooms", "--quick"))
        for mode in ("--changed", "--release"):
            self.assertFalse(affected.has_passed(other, "rooms", mode))
        (other / "Package.swift").write_text("new")
        self.assertFalse(affected.has_passed(other, "rooms", "--quick"))
        affected.record(self.root, "rooms", ["false"])
        self.assertFalse(affected.has_passed(self.root, "rooms", "--quick"))

    def test_a_failed_repeat_invalidates_a_recent_pass(self):
        affected.record(self.root, "rooms", ["true"])
        affected.record(self.root, "rooms", ["true", "--changed"])
        self.assertTrue(self.passed())
        self.assertEqual(affected.record(self.root, "rooms", ["false"]), 1)
        self.assertFalse(affected.has_passed(self.root, "rooms", "--release"))

    def test_a_part_of_the_flows_counts_only_for_a_change(self):
        for part in ("--changed", "--since-release"):
            affected.record(self.root, "rooms", ["true", part])
            self.assertFalse(self.passed())
            self.assertTrue(affected.has_passed(self.root, "rooms", "--release"))
        self.assertTrue(affected.has_passed(self.root, "rooms", "--changed"))
        self.write("rooms/Room.swift", "2")
        self.assertFalse(affected.has_passed(self.root, "rooms", "--changed"))
        affected.record(self.root, "rooms", ["true"])
        self.assertTrue(affected.has_passed(self.root, "rooms", "--changed"))

    def test_other_tools_or_an_old_result_do_not_count(self):
        affected.record(self.root, "rooms", ["true"])
        self.tools = "Xcode 2"
        self.assertFalse(self.passed())
        self.tools = "Xcode 1"
        file = affected.mark(self.root, "rooms", self.tools)
        old = time.time() - affected.PASSED_SECONDS - 1
        os.utime(file, (old, old))
        self.assertFalse(self.passed())

    def test_a_failure_or_a_change_during_the_run_is_not_remembered(self):
        self.assertEqual(affected.record(self.root, "rooms", ["false"]), 1)
        self.assertFalse(self.passed())
        edit = ["sh", "-c", "echo 2 > rooms/Room.swift"]
        self.assertEqual(affected.record(self.root, "rooms", edit), 0)
        self.assertFalse(self.passed())

    def test_a_light_check_counts_its_prose_and_the_programs(self):
        def same():
            return affected.same_checks(self.root, affected.contents(self.root, set()))

        self.programs = "uv 1"
        patches = {
            "CHECKS": {"rail": ["rail"], "all": ["rail", "rooms"]},
            "UNCONFINED": {"rail", "all"},
            "program_versions": lambda: self.programs,
        }
        for name, value in patches.items():
            patcher = mock.patch.object(affected, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.assertEqual(same(), [])
        for name in ("rail", "all"):
            self.assertEqual(affected.record(self.root, name, ["true"]), 0)
        self.assertEqual(same(), ["rail", "all"])
        self.write("rooms/README.md", "2")
        self.assertEqual(same(), ["rail"])
        self.programs = "uv 2"
        self.assertEqual(same(), [])

    def test_a_snapshot_names_each_file_that_changed_since(self):
        self.write("rail/old.py", "1")
        before = affected.contents(self.root, set())
        self.assertEqual(affected.differences(self.root, before, []), [])
        self.write("rail/rail.py", "2")
        (self.root / "rail/old.py").unlink()
        self.write("rooms/README.md", "2")
        self.write("rooms/New.swift", "1")
        changed = ["rail/old.py", "rail/rail.py", "rooms/New.swift", "rooms/README.md"]
        self.assertEqual(affected.differences(self.root, before, []), changed)
        self.assertEqual(
            affected.differences(self.root, before, ["rooms"]), ["rooms/New.swift"]
        )

    def test_only_a_suite_without_a_result_is_pending(self):
        def pending(mode):
            output = io.StringIO()
            with (
                mock.patch.object(affected, "ROOT", self.root),
                mock.patch.object(affected, "SUITES", {"rooms": "rooms"}),
                contextlib.redirect_stdout(output),
            ):
                self.assertEqual(affected.main(["--pending", mode]), 0)
            return output.getvalue()

        self.assertEqual(pending("--changed"), "rooms\n")
        affected.record(self.root, "rooms", ["true"])
        self.assertEqual(pending("--changed"), "")
        self.assertEqual(pending("--release"), "")
        self.assertEqual(pending("--all"), "rooms\n")


class Waits(unittest.TestCase):
    """What must pass before a release, in a repository with one commit on main."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "t")
        self.git("config", "user.email", "t@example.invalid")
        for app in affected.FOLLOW:
            self.write(f"{app}/project.yml", "name: Sjel")
        self.write("ios/Sjel/Sources/Transit/Board.swift", "let title = 1\n")
        self.git("add", ".")
        self.git("commit", "-q", "-m", "one")
        self.git("tag", "base")

    def git(self, *args):
        subprocess.run(["git", "-C", self.root, *args], check=True, capture_output=True)

    def write(self, name, text):
        file = self.root / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)

    def waits(self):
        return affected.waits(self.root, "base")

    def test_a_small_change_of_a_screen_does_not_wait(self):
        self.write("ios/Sjel/Sources/Transit/Board.swift", "let title = 2\n")
        self.write("ios/Sjel/tests/BoardTests.swift", "file.write(to: place)\n" * 900)
        self.write("web/src/Page.svelte", "text")
        self.assertEqual(self.waits(), [])

    def test_sleep_alarms_and_stored_data_wait(self):
        for name in (
            "ios/Sjel/Sources/Sleep/SleepView.swift",
            "ios/Sjel/Watch/WristAlarm.swift",
            "ios/Sjel/Sources/Capture/CaptureStore.swift",
            "mac/Sjel/Sjel.entitlements",
        ):
            self.write(name, "text\n")
            self.assertEqual(len(self.waits()), 1, name)
            (self.root / name).unlink()
        board = "ios/Sjel/Sources/Transit/Board.swift"
        for line in (
            "try FileManager.default.removeItem(at: file)",
            "try data.write(to: file)",
            "try await books.change(.tasks, edits)",
            "def check_no_night(allow):",
        ):
            self.write(board, f"let title = 1\n{line}\n")
            self.assertIn(line, "".join(self.waits()))
        # Also a line that goes away, and a file that goes away.
        self.git("commit", "-q", "-a", "-m", "two")
        self.git("tag", "-f", "base")
        self.write(board, "let title = 1\n")
        self.assertIn("check_no_night", "".join(self.waits()))
        (self.root / board).unlink()
        self.assertIn("check_no_night", "".join(self.waits()))

    def test_a_large_change_a_changed_gate_and_no_base_wait(self):
        board = "ios/Sjel/Sources/Transit/Board.swift"
        self.write(board, "let a = 1\n" * (affected.SMALL_LINES + 1))
        self.assertIn("changed lines", self.waits()[0])
        self.write(board, "let title = 1\n")
        self.write("shell/verify-all", "text")
        self.assertIn("shell/verify-all", self.waits()[0])
        self.assertTrue(affected.waits(self.root, affected.last_release(self.root)))
        with mock.patch.dict(os.environ, SJEL_WAIT="main failed"):
            self.assertEqual(self.waits(), ["main failed"])

    def test_a_release_compares_with_the_release_before(self):
        self.git("tag", "-a", "v2026.12.01", "-m", "one")
        self.write("ios/Sjel/Sources/Transit/Board.swift", "let title = 2\n")
        self.git("commit", "-q", "-a", "-m", "two")
        self.assertEqual(affected.last_release(self.root), "v2026.12.01")
        self.assertEqual(affected.following(self.root, "--release"), affected.FOLLOW)
        self.assertEqual(affected.following(self.root, "--all"), set())

    def test_the_named_files_exist(self):
        for pattern in affected.WAITS:
            if "*" not in pattern:
                self.assertTrue((ROOT / pattern).is_file(), pattern)
            elif pattern.endswith("/*"):
                self.assertTrue((ROOT / pattern[:-2]).is_dir(), pattern)


class Lists(unittest.TestCase):
    def test_every_list_belongs_to_a_check_and_names_real_files(self):
        gate = (HERE / "verify-all").read_text()
        for name, paths in affected.CHECKS.items():
            with self.subTest(name):
                self.assertRegex(gate, rf'(run_check|check_tool) "{re.escape(name)}"')
                for path in paths:
                    self.assertTrue((ROOT / path).exists(), path)
        self.assertLessEqual(affected.UNCONFINED, set(affected.CHECKS))
        self.assertLessEqual(set(affected.EXCLUDE), set(affected.CHECKS))


@unittest.skipUnless(affected.can_confine(), "no sandbox-exec, or inside a sandbox")
class Confined(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve() / "repo"
        for name in ("rail/a", "rail/secret", "rail/build/b", "other/c", "shell/d"):
            file = self.root / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text("text")
        (self.root / ".gitignore").write_text("secret\nbuild/\n")
        subprocess.run(["git", "init", "-q", self.root], check=True)
        for name, value in {
            "PASSED": Path(folder.name) / "passed",
            "CHECKS": {"rail": ["rail", "shell/d"]},
        }.items():
            patcher = mock.patch.object(affected, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def reads(self, path):
        """If a check can read this file, and if its result is remembered."""
        with contextlib.redirect_stdout(io.StringIO()):
            command = ["sh", "-c", f"cat '{path}' >/dev/null 2>&1"]
            status = affected.record(self.root, "rail", command)
        passed = affected.has_passed(self.root, "rail")
        for mark in affected.PASSED.glob("*"):
            mark.unlink()
        return status == 0, passed

    def test_a_check_reads_only_what_its_list_names(self):
        for path in ("rail/a", "rail/build/b", "shell/d", "/etc/hosts"):
            self.assertEqual(self.reads(path), (True, True), path)
        for path in ("other/c", "rail/secret", ".gitignore", ".git/HEAD"):
            self.assertEqual(self.reads(path), (False, False), path)

    def test_a_web_check_can_read_only_the_files_it_counts(self):
        paths = [
            "web/src/app.css",
            "web/test/flows-browser.js",
            "web/test/test_new.py",
            "web/send-films",
            "web/smoke",
            "web/load-trips",
        ]
        for path in paths:
            file = self.root / path
            file.parent.mkdir(parents=True, exist_ok=True)
            file.touch()
        with mock.patch.object(
            affected, "CHECKS", {"web": ["web"], "web/scripts": ["web"]}
        ):
            for name in affected.CHECKS:
                inputs = affected.suite_contents(self.root, name)
                sandbox = affected.confinement(self.root, name)
                for path in paths:
                    run = subprocess.run(
                        [*sandbox, "cat", path], cwd=self.root, capture_output=True
                    )
                    self.assertEqual(run.returncode == 0, path in inputs, (name, path))

    def test_a_linked_worktree_does_not_read_the_main_checkout(self):
        identity = ["-c", "user.name=t", "-c", "user.email=t@example.com"]
        for command in (
            ["add", "."],
            [*identity, "commit", "-q", "-m", "a"],
            ["worktree", "add", "-q", ".claude/lane"],
        ):
            subprocess.run(["git", "-C", self.root, *command], check=True)
        main, self.root = self.root, self.root / ".claude/lane"
        self.assertEqual(self.reads("rail/a"), (True, True))
        self.assertEqual(self.reads(main / "rail/a"), (False, False))

    def test_without_a_sandbox_the_result_does_not_count(self):
        with mock.patch.object(affected, "can_confine", lambda: False):
            self.assertEqual(self.reads("other/c"), (True, False))


if __name__ == "__main__":
    unittest.main()
