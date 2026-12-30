"""shell/auto-push with a bare repository as the other side."""

import importlib.machinery
import importlib.util
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

TOOL = Path(__file__).resolve().parent / "auto-push"
loader = importlib.machinery.SourceFileLoader("auto_push", str(TOOL))
auto_push = importlib.util.module_from_spec(
    importlib.util.spec_from_loader("auto_push", loader)
)
loader.exec_module(auto_push)
LATER = time.time() + 2 * auto_push.LATE_SECONDS


class AutoPushTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        clean = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        clean |= {"GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"}
        for role in ("AUTHOR", "COMMITTER"):
            clean |= {
                f"GIT_{role}_NAME": "Demo",
                f"GIT_{role}_EMAIL": "demo@example.com",
            }
        environment = patch.dict(os.environ, clean, clear=True)
        environment.start()
        self.addCleanup(environment.stop)
        self.other = self.root / "other.git"
        self.run_git(self.root, "init", "-q", "--bare", "-b", "main", self.other)
        self.repo = self.clone("notes")
        self.commit(self.repo, "first")
        self.run_git(self.repo, "push", "-q", "-u", "origin", "main")

    def run_git(self, folder, *args):
        return subprocess.run(
            ["git", "-C", folder, *args], check=True, capture_output=True, text=True
        ).stdout.strip()

    def clone(self, name):
        self.run_git(self.root, "clone", "-q", self.other, name)
        return self.root / name

    def commit(self, repo, name):
        (repo / name).write_text(name)
        self.run_git(repo, "add", name)
        self.run_git(repo, "commit", "-q", "-m", name)

    def keys(self, push=True, now=None):
        return [n["key"] for n in auto_push.problems(self.repo, push, now)]

    def same(self):
        return self.run_git(self.repo, "rev-parse", "HEAD") == self.run_git(
            self.other, "rev-parse", "main"
        )

    def test_pushes_commits_and_leaves_unfinished_files_alone(self):
        self.commit(self.repo, "second")
        (self.repo / "first").write_text("unfinished")
        self.assertEqual(self.keys(push=False), [])
        self.assertFalse(self.same(), "--check must not push")
        self.assertEqual(self.keys(), [])
        self.assertTrue(self.same())
        self.assertEqual(self.run_git(self.repo, "status", "--short"), "M first")

    def test_never_overwrites_new_commits_of_the_other_side(self):
        second = self.clone("second")
        self.commit(second, "theirs")
        self.run_git(second, "push", "-q")
        self.commit(self.repo, "ours")
        self.assertEqual(self.keys(), ["diverged"])
        self.assertEqual(self.run_git(self.other, "log", "-1", "--format=%s"), "theirs")

    def test_says_why_a_push_was_refused(self):
        hook = self.other / "hooks/pre-receive"
        hook.write_text("#!/bin/sh\necho 'No space here' >&2\nexit 1\n")
        hook.chmod(0o755)
        self.commit(self.repo, "second")
        (notice,) = auto_push.problems(self.repo, True)
        self.assertEqual(notice["key"], "refused")
        self.assertIn("No space here", notice["detail"])

    def test_an_unreachable_side_is_a_notice_only_after_a_day(self):
        self.commit(self.repo, "second")
        self.other.rename(self.root / "away.git")
        self.assertEqual(self.keys(), [])
        self.assertEqual(self.keys(now=LATER), ["waiting"])

    def test_names_files_that_nobody_touched_for_a_day(self):
        self.run_git(self.repo, "mv", "first", "renamed")
        (self.repo / "new folder").mkdir()
        (self.repo / "new folder/\u00fcber.md").write_text("new")
        self.assertEqual(self.keys(), [])
        (notice,) = auto_push.problems(self.repo, True, LATER)
        self.assertEqual(notice["key"], "uncommitted")
        self.assertEqual(notice["detail"], "new folder/\u00fcber.md\nrenamed")

    def test_does_nothing_during_a_rebase_and_needs_an_upstream(self):
        self.commit(self.repo, "second")
        self.run_git(self.repo, "checkout", "-q", "--detach")
        self.assertEqual(self.keys(), [])
        self.assertFalse(self.same())
        self.run_git(self.repo, "checkout", "-q", "-b", "side")
        self.assertEqual(self.keys(), ["no-upstream"])


if __name__ == "__main__":
    unittest.main()
