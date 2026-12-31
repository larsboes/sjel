"""shell/github-check with a temporary repository, an invented GitHub and an invented Xcode."""

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

TOOL = Path(__file__).resolve().parent / "github-check"

GH = """#!/usr/bin/env python3
import json, os, sys
answers = json.loads(open(os.environ["ANSWERS"]).read())
if sys.argv[2] == "list":
    open(os.environ["ANSWERS"] + ".asked", "w").write(" ".join(sys.argv))
    print(json.dumps([
        {"databaseId": i, "workflowName": name, "status": "completed", "url": ""}
        for i, name in enumerate(answers)
    ]))
else:
    jobs = list(answers.values())[int(sys.argv[3])]
    print(json.dumps({"jobs": [{"name": n, "conclusion": c} for n, c in jobs.items()]}))
"""
GOOD = {
    "Apps": {"Mac app": "success", "iPhone app": "skipped"},
    "Check": {"Tests": "success"},
}


class GitHubCheckTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        self.repo = self.home / "repo"
        self.passed = self.home / "passed"
        subprocess.run(
            ["git", "init", "-q", "--bare", self.home / "origin.git"], check=True
        )
        subprocess.run(["git", "init", "-q", "-b", "main", self.repo], check=True)
        self.git("config", "user.name", "t")
        self.git("config", "user.email", "t@example.invalid")
        self.git("config", "core.hooksPath", "/dev/null")
        self.git("remote", "add", "origin", self.home / "origin.git")
        (self.repo / "shell").mkdir()
        (self.repo / ".github/workflows").mkdir(parents=True)
        shutil.copy(TOOL, self.repo / "shell/github-check")
        self.program(
            self.repo / "shell/affected",
            f'#!/bin/bash\nif [[ $1 == --waits ]]; then cat "{self.home}/reasons"; exit; fi\n'
            f'echo "{self.passed}/${{2//\\//-}}"\n',
        )
        (self.repo / ".github/workflows/apps.yml").write_text(
            "XCODE: /Applications/Xcode_27.3.app\n"
        )
        (self.home / "reasons").write_text("Alarm.swift is about alarms\n")
        self.commit("one")
        self.git("push", "-q", "origin", "main")
        self.git("switch", "-q", "-c", "agent/work")
        self.commit("two")
        self.program(self.home / "bin/gh", GH)
        self.xcode("27.3")

    def git(self, *args):
        return subprocess.run(
            ["git", "-C", self.repo, *args], check=True, capture_output=True, text=True
        ).stdout.strip()

    def commit(self, name):
        (self.repo / name).write_text(name)
        self.git("add", ".")
        self.git("commit", "-q", "-m", name)

    def program(self, path, text):
        path.parent.mkdir(exist_ok=True)
        path.write_text(text)
        path.chmod(0o755)

    def xcode(self, version):
        self.program(
            self.home / "bin/xcodebuild", f'#!/bin/bash\necho "Xcode {version}"\n'
        )

    def check(self, answers=GOOD, *options):
        (self.home / "answers").write_text(json.dumps(answers))
        run = subprocess.run(
            [self.repo / "shell/github-check", *options],
            capture_output=True,
            text=True,
            env={
                **os.environ,
                "PATH": f"{self.home}/bin:{os.environ['PATH']}",
                "ANSWERS": str(self.home / "answers"),
            },
        )
        self.assertNotIn("Traceback", run.stderr)
        return run.returncode, run.stdout + run.stderr

    def remembered(self):
        return (
            sorted(p.name for p in self.passed.iterdir())
            if self.passed.is_dir()
            else []
        )

    def test_only_a_suite_that_ran_and_passed_counts_here(self):
        code, out = self.check()
        self.assertEqual(code, 0, out)
        self.assertEqual(self.remembered(), ["mac-Sjel"])
        self.assertNotIn("check/", self.git("ls-remote", "--heads", "origin"))

    def test_a_failed_job_fails_the_check_and_keeps_the_others(self):
        jobs = {"Mac app": "success", "iPhone app": "failure"}
        code, out = self.check({**GOOD, "Apps": jobs})
        self.assertEqual(code, 1)
        self.assertIn("FAILURE   iPhone app", out)
        self.assertEqual(self.remembered(), ["mac-Sjel"])
        self.assertNotIn("check/", self.git("ls-remote", "--heads", "origin"))

    def test_a_release_takes_what_is_finished_on_main_without_a_wait(self):
        jobs = {"Mac app": "", "iPhone app": "success", "Swift packages": "success"}
        code, out = self.check({**GOOD, "Apps": jobs}, "--pushed")
        self.assertEqual(code, 1, "the rest runs here")
        self.assertIn("RUNNING   Mac app", out)
        packages = ["homelab", "learning", "rooms", "sjel-kit", "soundscape"]
        self.assertEqual(self.remembered(), sorted(["ios-Sjel", *packages]))
        self.assertEqual(self.git("ls-remote", "--heads", "origin", "check/*"), "")
        # main skips what passed on the check branch, so both count. A pull request does not.
        asked = (self.home / "answers.asked").read_text()
        self.assertNotIn("--branch", asked)
        self.assertIn("--event push", asked)

    def test_a_small_change_goes_to_main_first(self):
        (self.home / "reasons").write_text("")
        code, out = self.check()
        self.assertEqual(code, 0)
        self.assertIn("--after", out)
        self.assertFalse((self.home / "answers.asked").exists())
        self.assertIn("SUCCESS   Mac app", self.check(GOOD, "--always")[1])

    def test_the_result_on_main_comes_after_the_release(self):
        jobs = {"Mac app": "success", "iPhone app": "failure"}
        code, out = self.check({**GOOD, "Apps": jobs}, "--after")
        self.assertEqual(code, 1)
        self.assertIn("FAILURE   iPhone app", out)
        self.assertIn("--branch main", (self.home / "answers.asked").read_text())
        self.assertEqual(self.remembered(), ["mac-Sjel"])
        self.assertEqual(self.git("ls-remote", "--heads", "origin", "check/*"), "")

    def test_both_workflows_start_for_a_check_branch(self):
        for name in ("apps", "check"):
            file = TOOL.parent.parent / f".github/workflows/{name}.yml"
            self.assertIn('branches: [main, "check/**"]', file.read_text(), name)

    def test_a_run_without_jobs_is_no_pass(self):
        self.assertEqual(self.check({**GOOD, "Apps": {}})[0], 1)

    def test_another_xcode_does_not_count_here(self):
        self.xcode("28.0")
        self.assertEqual(self.check()[0], 0)
        self.assertEqual(self.remembered(), [])

    def test_it_refuses_open_changes_an_old_base_and_main(self):
        (self.repo / "open").write_text("x")
        self.assertIn("Commit these files", self.check()[1])
        (self.repo / "open").unlink()
        self.git("switch", "-q", "main")
        self.assertIn("on main already", self.check()[1])
        self.commit("three")
        self.git("push", "-q", "origin", "main")
        self.git("switch", "-q", "agent/work")
        self.assertIn("Rebase", self.check()[1])
        self.assertNotIn("check/", self.git("ls-remote", "--heads", "origin"))


if __name__ == "__main__":
    unittest.main()
