"""shell/release against temporary repositories. The gate, the builds and the installs are recorded, not run."""

import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from datetime import date
from pathlib import Path
from unittest.mock import patch

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader(
    "release", str(Path(__file__).resolve().parent / "release")
)
release = importlib.util.module_from_spec(
    importlib.util.spec_from_loader("release", loader)
)
loader.exec_module(release)


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        work = Path(folder.name).resolve()
        self.origin, self.repo = work / "origin.git", work / "repo"
        self.checkout = work / "state/sjel"
        subprocess.run(
            ["git", "init", "-q", "--bare", "-b", "main", self.origin], check=True
        )
        subprocess.run(["git", "init", "-q", "-b", "main", self.repo], check=True)
        self.git("config", "user.name", "t")
        self.git("config", "user.email", "t@example.invalid")
        self.git("remote", "add", "origin", str(self.origin))
        self.commit("mac/Sjel/App.swift", "one")
        self.git("push", "-q", "-u", "origin", "main")
        self.steps, self.failing = [], ""
        self.red, self.later, self.waited = "", False, None

        def step(root, *command):
            if command[1] == "shell/verify-all":
                self.waited = os.environ.get("SJEL_WAIT")
                self.gate_path = os.environ["PATH"].split(os.pathsep)
            self.steps.append(" ".join(command[1:]))
            return not self.failing or self.failing not in self.steps[-1]

        self.real_red_main = release.red_main
        for name, value in {
            "CHECKOUT": self.checkout,
            "main_checkout": lambda: self.repo,
            "step": step,
            "clear_builds": lambda: self.steps.append("clear"),
            "red_main": lambda: self.red,
            "follows": lambda: self.later,
        }.items():
            patcher = patch.object(release, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def git(self, *args, root=None):
        return release.git(root or self.repo, *args)

    def commit(self, name, text):
        file = self.repo / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)
        self.git("add", name)
        self.git("commit", "-q", "-m", f"Change {name} to {text}")

    def run_release(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with (
            patch.dict(os.environ),
            contextlib.redirect_stdout(out),
            contextlib.redirect_stderr(err),
        ):
            status = release.main(list(argv))
        return status, out.getvalue(), err.getvalue()

    def tags(self, root=None):
        return self.git("tag", root=root).splitlines()

    def test_release_uses_the_pushed_commit_and_not_the_working_copy(self):
        (self.repo / "mac/Sjel/App.swift").write_text("unfinished")
        self.assertEqual(self.run_release()[0], 0)
        self.assertEqual((self.checkout / "mac/Sjel/App.swift").read_text(), "one")
        self.assertEqual(
            self.steps,
            [
                "shell/github-check --pushed",
                "shell/verify-all --release",
                "ios/Sjel/deploy.sh",
                "mac/Sjel/build.sh --install",
                "clear",
            ],
        )
        self.assertEqual(len(self.tags()), 1)
        self.assertEqual(self.tags(self.origin), self.tags())

        (self.checkout / "web/node_modules").mkdir(parents=True)
        self.steps.clear()
        release.prepare_checkout(self.repo, self.git("rev-parse", "HEAD"))
        self.assertEqual(self.steps, ["-C web bun install --frozen-lockfile"])
        shutil.rmtree(self.checkout / "web")
        self.steps.clear()

        # The same commit again: install only.
        self.steps.clear()
        self.assertEqual(self.run_release("--mac")[0], 0)
        self.assertEqual(self.steps, ["mac/Sjel/build.sh --install", "clear"])
        self.assertEqual(len(self.tags()), 1)

    def test_a_small_change_names_the_test_that_follows(self):
        self.later = True
        self.assertIn("--after", self.run_release()[1])
        self.assertIsNone(self.waited)
        self.assertNotIn("--after", self.run_release()[1], "the same tag again")

    def test_after_a_failure_on_main_the_complete_tests_come_first(self):
        self.red = "main failed"
        self.assertEqual(self.run_release()[0], 0)
        self.assertEqual(self.waited, "main failed")

    def test_the_newest_finished_run_decides_about_main(self):
        red_main = self.real_red_main

        def answer(*results, code=0):
            runs = [{"conclusion": r, "headSha": "0123456789ab"} for r in results]
            done = subprocess.CompletedProcess([], code, json.dumps(runs), "")
            with patch.object(release.subprocess, "run", return_value=done):
                return red_main()

        self.assertEqual(answer("cancelled", "success", "failure"), "")
        self.assertIn("012345678", answer("failure", "success"))
        self.assertTrue(answer())
        self.assertTrue(answer("success", code=1))

    def test_a_failed_gate_leaves_no_tag(self):
        self.failing = "verify-all"
        status, _, err = self.run_release()
        self.assertEqual(status, 1)
        self.assertIn("Nothing was tagged", err)
        self.assertEqual(
            (self.steps[-1], self.tags()), ("shell/verify-all --release", [])
        )

    def test_the_app_gate_finds_homebrew_before_system_python_and_sees_cargo(self):
        with patch.dict(os.environ, PATH="/usr/bin:/bin:/usr/sbin:/sbin"):
            self.assertEqual(self.run_release("--build")[0], 0)
        for folder in ("/opt/homebrew/bin", "/usr/local/bin"):
            self.assertLess(
                self.gate_path.index(folder), self.gate_path.index("/usr/bin")
            )
        self.assertIn(str(Path.home() / ".cargo/bin"), self.gate_path)

    def test_a_build_for_the_app_stays_in_the_checkout(self):
        self.assertEqual(self.run_release("--build")[0], 0)
        self.assertNotIn("clear", self.steps)

    def test_an_unreachable_iphone_does_not_stop_the_mac(self):
        self.failing = "deploy.sh"
        status, _, err = self.run_release()
        self.assertEqual(status, 1)
        self.assertIn("not installed on: iPhone and Watch.", err)
        self.assertIn("mac/Sjel/build.sh --install", self.steps)

    def test_unpushed_commits_are_refused(self):
        self.commit("mac/Sjel/App.swift", "two")
        status, _, err = self.run_release()
        self.assertEqual((status, self.steps), (1, []))
        self.assertIn("not pushed", err)

    def test_check_neither_tags_nor_installs(self):
        self.assertEqual(self.run_release("--check")[0], 0)
        self.assertEqual(self.tags(), [])
        self.assertFalse([s for s in self.steps if "--install" in s])
        self.assertIn("shell/verify-all --all", self.steps)
        self.assertIn("ios/Sjel/deploy.sh --build-only", self.steps)

    def test_pending_lists_only_app_changes(self):
        self.assertEqual(self.run_release("--pending"), (0, "", ""))
        self.git("tag", "-a", "v2026.01.02", "-m", "release")
        self.commit("finance/plan.py", "x")
        self.commit("mac/Sjel/README.md", "x")
        self.assertEqual(self.run_release("--pending")[1], "")
        self.commit("mac/Sjel/App.swift", "two")
        self.assertEqual(len(self.run_release("--pending")[1].splitlines()), 1)
        head = self.git("rev-parse", "HEAD")
        self.assertEqual(self.run_release("--pending", head)[1], "")

    def test_pending_filters_python_but_keeps_swift_package_resources(self):
        self.commit("mac/Sjel/project.yml", "path: ../../vault-intake")
        head = self.git("rev-parse", "HEAD")
        self.commit("vault-intake/Experiments/job.py", "one")
        self.assertEqual(self.run_release("--pending", head)[1], "")
        self.commit("vault-intake/Sources/Keywords.json", "two")
        self.assertEqual(len(self.run_release("--pending", head)[1].splitlines()), 1)

    def test_preview_does_not_prepare_build_tag_or_install(self):
        self.commit(
            "shell/verify-all",
            '[[ "$1" == --plan ]] || exit 1\necho -e "TEST\\tmac/Sjel\\nSAME\\trail\\nRUN\\tsecurity"',
        )
        self.git("push", "-q")
        head = self.git("rev-parse", "HEAD")
        status, out, err = self.run_release("--plan-json", "--mac")
        self.assertEqual(status, 0, err)
        plan = json.loads(out)
        self.assertEqual(plan["commit"], head)
        self.assertIn("Test (1): mac/Sjel", plan["details"])
        self.assertIn("Reuse checks (1): rail", plan["details"])
        self.assertIn("Run checks (1): security", plan["details"])
        self.assertFalse(self.checkout.parent.exists())
        self.assertEqual((self.steps, self.tags()), ([], []))
        self.commit("mac/Sjel/App.swift", "new")
        self.assertIn("not pushed", self.run_release("--plan")[2])
        self.git("push", "-q")
        status, _, err = self.run_release("--build", "--expect", head)
        self.assertEqual(status, 1)
        self.assertIn("commit changed", err)
        self.assertFalse(self.checkout.exists())
        self.assertEqual((self.steps, self.tags()), ([], []))

    def test_preview_of_tagged_commit_needs_no_gate(self):
        self.git("tag", "v2026.01.01")
        status, out, err = self.run_release("--plan", "--phone")
        self.assertEqual(status, 0, err)
        self.assertIn("Already tagged", out)
        self.assertNotIn("Mac", out)
        self.assertEqual(self.steps, [])

    def test_tag_names(self):
        day = date(2026, 1, 2)
        self.assertEqual(release.tag_name([], day), "v2026.01.02")
        self.assertEqual(release.tag_name(["v2026.01.02"], day), "v2026.01.02.2")
        self.assertEqual(
            release.tag_name(["v2026.01.02", "v2026.01.02.9", "v2026.01.02.10"], day),
            "v2026.01.02.11",
        )


if __name__ == "__main__":
    unittest.main()
