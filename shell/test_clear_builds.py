"""shell/clear-builds in a temporary checkout."""

import fcntl
import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "clear-builds"


class ClearBuildsTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        work = Path(folder.name).resolve()
        self.state, self.repo = work / "state", work / "repo"
        subprocess.run(["git", "init", "-q", self.repo], check=True)
        self.script = self.repo / "shell/clear-builds"
        self.script.parent.mkdir()
        shutil.copy2(SCRIPT, self.script)
        (self.repo / ".gitignore").write_text(".build/\nnode_modules/\n")
        self.product = self.repo / "app/.build/DerivedData/product"
        self.receipt = self.repo / "app/.build/receipt"
        self.modules = self.repo / "node_modules/module"
        self.other = work / "other"
        for file in (self.product, self.receipt, self.modules, self.other / "x"):
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text("x")
        (self.repo / "app/.build/link").symlink_to(self.other)

    def clear(self, minimum):
        run = subprocess.run(
            [self.script, self.repo],
            env=os.environ
            | {"SJEL_MIN_FREE_GB": minimum, "SJEL_BUILD_STATE": str(self.state)},
            capture_output=True,
            text=True,
        )
        self.assertEqual(run.returncode, 0, run.stderr)
        return run.stderr

    def test_deletes_only_build_output(self):
        swift = self.product.parent.parent / "arm64-apple-macosx"
        swift.mkdir()
        self.assertIn("Deleted the builds", self.clear("1e9"))
        self.assertFalse(swift.exists())
        self.assertFalse(self.product.parent.exists())
        for kept in (self.receipt, self.modules, self.other / "x"):
            self.assertTrue(kept.exists(), kept)

    def manual(self, *args, check=True):
        return subprocess.run(
            [self.script, *args, self.repo],
            env=os.environ
            | {"HOME": str(self.repo.parent), "SJEL_BUILD_STATE": str(self.state)},
            capture_output=True,
            text=True,
            check=check,
        )

    def test_refuses_unrelated_repository(self):
        subprocess.run(["git", "init", "-q", self.other], check=True)
        run = subprocess.run(
            [self.script, "--all", "--clean", self.other],
            capture_output=True,
            text=True,
            env=os.environ | {"SJEL_BUILD_STATE": str(self.state)},
        )
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("checkout of this repository", run.stderr)

    def test_preview_then_clean_keeps_unknown_folders_and_links(self):
        for name in ("live", "snap", "review"):
            (self.product.parent.parent / name).mkdir()
        link = self.product.parent.parent / "SimDD"
        link.symlink_to(self.other)
        plan = self.manual("--preview")
        self.assertIn(str(self.product.parent), plan.stdout)
        self.assertNotIn("live", plan.stdout)
        self.assertTrue(self.product.exists())
        self.manual("--clean")
        self.assertFalse(self.product.exists())
        for name in ("live", "snap", "review", "SimDD"):
            self.assertTrue((self.product.parent.parent / name).is_dir())
        self.assertTrue((self.other / "x").exists())
        self.assertIn("0 generated", self.manual("--preview").stdout)

    def test_all_requires_explicit_mode_and_skips_active_dirty_and_guest(self):
        def git(*args):
            subprocess.run(
                ["git", "-C", self.repo, *args], check=True, capture_output=True
            )

        git("add", ".gitignore")
        git(
            "-c",
            "user.name=Test",
            "-c",
            "user.email=t@example.org",
            "commit",
            "-qm",
            "base",
        )
        lanes = self.repo / ".claude/worktrees"
        release = self.repo.parent / ".local/state/sjel/release/sjel"
        guest = self.repo.parent / "guest"
        for root in (lanes / "idle", lanes / "dirty", lanes / "active", release, guest):
            mode = ["-b", "feature"] if root.name == "active" else ["--detach"]
            git("worktree", "add", *mode, root, "HEAD")
            (root / ".build/out").mkdir(parents=True)
            (root / ".build/out/test").write_text("x")
        (lanes / "dirty/untracked").touch()
        self.assertNotEqual(self.manual("--all", check=False).returncode, 0)
        with (release.parent / "lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertNotEqual(
                self.manual("--all", "--clean", check=False).returncode, 0
            )
            self.assertTrue(self.product.exists())
        mac = release / "mac/Sjel/.build"
        phone = release / "ios/Sjel/.build"
        for project in (mac, phone):
            (project / "DerivedData").mkdir(parents=True)
        (phone / "last-iphone-app").write_text("last build")
        (mac / "built-app").write_text("pending-id\n/path/to/app")
        installed = self.repo.parent / "Applications/Sjel.app/Contents/Info.plist"
        installed.parent.mkdir(parents=True)
        installed.write_bytes(plistlib.dumps({"SjelBuildID": "older-id"}))
        plan = self.manual("--all", "--preview")
        self.assertIn("3 generated", plan.stdout)
        self.assertIn("Skipped", plan.stderr)
        self.manual("--all", "--clean")
        for root in (lanes / "idle", release):
            self.assertFalse((root / ".build/out").exists())
        for root in (lanes / "dirty", lanes / "active", guest):
            self.assertTrue((root / ".build/out/test").exists())
        self.assertFalse(self.product.exists())
        self.assertTrue((mac / "DerivedData").exists())
        installed.write_bytes(plistlib.dumps({"SjelBuildID": "pending-id"}))
        self.manual("--all", "--clean")
        self.assertFalse((mac / "DerivedData").exists())
        self.assertTrue((phone / "DerivedData").exists())
        self.assertTrue((mac / "built-app").is_file())

    @unittest.skipIf(os.geteuid() == 0, "root can delete read-only files")
    def test_partial_cleanup_reports_failure_and_continues(self):
        later = self.product.parent.parent / "SimDD"
        later.mkdir()
        self.product.parent.chmod(0o500)
        self.addCleanup(self.product.parent.chmod, 0o700)
        run = self.manual("--clean", check=False)
        self.assertEqual(run.returncode, 1)
        self.assertIn("Could not finish", run.stderr)
        self.assertFalse(later.exists())

    def test_keeps_builds_when_there_is_space(self):
        self.assertEqual(self.clear("0.000001"), "")
        self.assertTrue(self.product.exists())

    def test_keeps_builds_while_a_build_runs(self):
        self.state.mkdir()
        with (self.state / "slot").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertIn("a build runs", self.clear("1e9"))
            self.assertNotEqual(self.manual("--clean", check=False).returncode, 0)
        self.assertTrue(self.product.exists())


if __name__ == "__main__":
    unittest.main()
