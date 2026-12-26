"""Live end-to-end check of the autopilot on a throwaway repository.

Opt-in, because it needs the network, bun, git and the scanners: SJEL_LIVE_E2E=1.
`uv run --locked python -m unittest test_e2e_autopilot -v`

It pins `minimist` 1.2.5 (GHSA-xvch-5gv4-984h, fixed in 1.2.6) under a `^1.2.5` range, so an
in-range update fixes it. All state stays in a temporary folder: repository, reports, pins,
remediation log, lockfile backups. Nothing in ~/Developer, ~/.local/state or the vault is touched.
"""

from __future__ import annotations

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import autopilot
import remediate
from projects_overview import build_projects_overview

HERE = Path(__file__).resolve().parent
PACKAGE, VULN, VULNERABLE = "minimist", "GHSA-xvch-5gv4-984h", "1.2.5"


def git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(repo), *args], check=True, capture_output=True, text=True
    ).stdout.strip()


def locked_version(repo: Path) -> str:
    lock = (repo / "bun.lock").read_text()
    marker = f'"{PACKAGE}@'
    return lock[lock.index(marker) + len(marker) :].split('"', 1)[0]


@unittest.skipUnless(
    os.environ.get("SJEL_LIVE_E2E") == "1", "live check: set SJEL_LIVE_E2E=1"
)
class TestAutopilotOnSyntheticRepo(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name).resolve()
        self.dev, self.out, self.state = (
            root / "Developer",
            root / "Security",
            root / "state",
        )
        for folder in (self.out, self.state):
            folder.mkdir()
        autopilot.STATE_PATH.parent.mkdir(parents=True, exist_ok=True)  # test HOME
        self.repo = self.dev / "own" / "demo"
        self.repo.mkdir(parents=True)
        subprocess.run(["git", "init", "-q", "-b", "main", str(self.repo)], check=True)
        git(self.repo, "config", "user.email", "e2e@example.invalid")
        git(self.repo, "config", "user.name", "e2e")
        (self.repo / "package.json").write_text(
            json.dumps({"name": "demo", "private": True})
        )
        subprocess.run(
            ["bun", "add", "--exact", f"{PACKAGE}@{VULNERABLE}"],
            cwd=self.repo,
            check=True,
            capture_output=True,
        )
        manifest = json.loads((self.repo / "package.json").read_text())
        manifest["dependencies"][PACKAGE] = f"^{VULNERABLE}"
        manifest["scripts"] = {"test": f"node -e \"require('{PACKAGE}')\""}
        (self.repo / "package.json").write_text(json.dumps(manifest, indent=2))
        (self.repo / ".gitignore").write_text("node_modules/\n")
        # Record the new range in the lockfile; the locked version stays vulnerable.
        subprocess.run(
            ["bun", "install"], cwd=self.repo, check=True, capture_output=True
        )
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "init")
        self.assertEqual(locked_version(self.repo), VULNERABLE)
        self.scan_cmd = [
            sys.executable,
            str(HERE / "scan.py"),
            "--out",
            str(self.out),
            "--dev-root",
            str(self.dev),
        ]
        self.pins = self.state / "update-pins.json"

        # The real updater, limited to the temporary folder.
        def update(*args, dev_root=None, **kwargs):
            return remediate.remediate_project_update(
                *args, dev_root=dev_root or self.dev, **kwargs
            )

        self.enterContext(patch.object(autopilot, "remediate_project_update", update))
        self.enterContext(
            patch.object(autopilot, "GUEST_WORKTREE_DIR", self.state / "worktrees")
        )
        self.enterContext(
            patch.object(remediate, "BACKUP_ROOT", self.state / "backups")
        )
        # Project names are relative to HOME/Developer, here the temporary one.
        self.enterContext(patch.object(autopilot, "HOME", root))

    def scan(self) -> None:
        autopilot.run_scan(
            self.scan_cmd + ["--only", "repos", "--target", str(self.repo)], timeout=900
        )

    def overview(self) -> dict:
        overview = build_projects_overview(
            dev_root=self.dev,
            security_dir=self.out,
            groups_config=self.state / "none.json",
            pins_path=self.pins,
            policy_config=self.state / "none.json",
        )
        project = next(p for p in overview["projects"] if p["path"] == str(self.repo))
        self.assertEqual(project["policy"], "auto")
        return overview

    def run_auto(self, overview: dict) -> tuple[list[dict], list[dict]]:
        return autopilot.run_auto(
            overview, apply=True, log_path=self.state / "remediation.jsonl"
        )

    def test_dirty_failed_fixed_repeat_undo_and_still_present(self) -> None:
        self.scan()
        findings = (self.out / "findings.csv").read_text()
        self.assertIn(VULN, findings, "the scanner must see the planted advisory")
        overview = self.overview()
        update = next(
            u
            for p in overview["projects"]
            for u in p["updates"]
            if u["package"] == PACKAGE
        )
        self.assertEqual(update["route"], "automatic")
        head = git(self.repo, "rev-parse", "HEAD")

        # Dirty lockfile: the fix goes to the deps branch, the checkout keeps its edit.
        lock = (self.repo / "bun.lock").read_text()
        (self.repo / "bun.lock").write_text(lock + "\n")
        events, commits = self.run_auto(overview)
        self.assertEqual([c["branch"] for c in commits], ["autopilot/deps"], events)
        self.assertEqual((self.repo / "bun.lock").read_text(), lock + "\n")
        self.assertEqual(git(self.repo, "rev-parse", "HEAD"), head)
        self.assertEqual(git(self.repo, "branch", "--show-current"), "main")
        fixed = git(self.repo, "show", "autopilot/deps:bun.lock")
        self.assertNotIn(f'"{PACKAGE}@{VULNERABLE}"', fixed)
        (self.repo / "bun.lock").write_text(lock)
        git(self.repo, "branch", "-D", "autopilot/deps")

        # Failed project check: roll back, commit nothing.
        manifest = json.loads((self.repo / "package.json").read_text())
        manifest["scripts"]["test"] = (
            "node -e \"process.exit(require('minimist/package.json').version === '1.2.5' ? 0 : 1)\""
        )
        (self.repo / "package.json").write_text(json.dumps(manifest, indent=2))
        git(self.repo, "commit", "-q", "-am", "check that fails after any update")
        head = git(self.repo, "rev-parse", "HEAD")
        events, commits = self.run_auto(self.overview())
        self.assertEqual(commits, [], events)
        self.assertEqual(git(self.repo, "rev-parse", "HEAD"), head)
        self.assertEqual(
            git(self.repo, "status", "--porcelain"),
            "",
            "a failed check must leave the checkout clean",
        )
        self.assertEqual(locked_version(self.repo), VULNERABLE)
        git(self.repo, "revert", "--no-edit", "HEAD")

        # Fix: one commit, the rescan confirms the advisory is gone.
        events, commits = self.run_auto(self.overview())
        self.assertEqual(len(commits), 1, events)
        commit = commits[0]
        self.assertNotEqual(locked_version(self.repo), VULNERABLE)
        self.assertIn(VULN, [f.get("vuln") for f in commit["fixes"]])
        verified = autopilot.rescan_fixes(self.scan_cmd, commits, self.out)
        self.assertTrue(
            verified and all(e["key"].startswith("verify-fixed:") for e in verified),
            verified,
        )
        self.assertNotIn(VULN, (self.out / "findings.csv").read_text())

        # Repeat: nothing left to apply, no second commit.
        events, again = self.run_auto(self.overview())
        self.assertEqual(again, [], events)
        self.assertTrue(
            git(self.repo, "rev-parse", "HEAD").startswith(commit["commit"])
        )

        # Undo: the lockfile returns, the update is snoozed, the advisory is open again.
        autopilot.undo_commit(self.repo, commit["commit"], pins_path=self.pins)
        self.assertEqual(locked_version(self.repo), VULNERABLE)
        self.assertTrue(self.pins.is_file())
        reopened = autopilot.rescan_fixes(self.scan_cmd, commits, self.out)
        self.assertTrue(
            reopened and all(e["key"].startswith("verify-open:") for e in reopened),
            reopened,
        )
        self.assertIn(VULN, (self.out / "findings.csv").read_text())
        _, after_undo = self.run_auto(self.overview())
        self.assertEqual(after_undo, [], "a snoozed update must not be applied again")


if __name__ == "__main__":
    unittest.main()
