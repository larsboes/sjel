"""Tests for agent-prepared security fixes (prepare.py). The agent is a stub."""

from __future__ import annotations

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import subprocess
import tempfile
import unittest
from pathlib import Path

import prepare


def git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(repo), *args], capture_output=True, text=True, check=True
    ).stdout.strip()


def overview(path: Path, **update: object) -> dict:
    u = {
        "package": "left-pad",
        "current": "1.0.0",
        "latest": "2.0.0",
        "kind": "security",
        "severity": "critical",
        "vuln": "CVE-1",
        "auto_updatable": False,
        "blocked_reason": "",
        "snoozed": False,
    }
    u.update(update)
    return {
        "projects": [
            {"name": "demo", "path": str(path), "policy": "auto", "updates": [u]}
        ]
    }


SETTINGS = {**prepare.DEFAULT_SETTINGS, "agent": "pi", "write": []}


class PrepareTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp())
        self.repo = self.tmp / "demo"
        self.repo.mkdir()
        git(self.repo, "init", "-q", "-b", "main")
        git(self.repo, "config", "user.email", "t@example.invalid")
        git(self.repo, "config", "user.name", "Test")
        (self.repo / "package.json").write_text(
            '{"dependencies": {"left-pad": "^1.0.0"}}\n'
        )
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "init")
        self.prepared = self.tmp / "prepared.json"
        self.worktrees = self.tmp / "worktrees"
        self.calls: list[list[str]] = []

    def agent(self, *, change: bool, note: str = "Raised left-pad to 2.0.0."):
        def run(cmd, cwd, **_kw):
            self.calls.append(cmd)
            if change:
                (Path(cwd) / "package.json").write_text(
                    '{"dependencies": {"left-pad": "^2.0.0"}}\n'
                )
            (Path(cwd) / prepare.NOTE_FILE).write_text(note)
            return subprocess.CompletedProcess(cmd, 0, "", "")

        return run

    def run_prepare(self, ov: dict, run, **kw) -> list[dict]:
        return prepare.run_prepare(
            ov,
            apply=True,
            settings=kw.pop("settings", SETTINGS),
            prepared_path=self.prepared,
            run=run,
            worktree_dir=self.worktrees,
            **kw,
        )

    def test_candidates_skip_upstream_waits_rule_fixes_and_other_policies(self) -> None:
        ov = overview(self.repo)
        ov["projects"].append(
            {
                "name": "client",
                "path": "/x",
                "policy": "watch",
                "updates": ov["projects"][0]["updates"],
            }
        )
        self.assertEqual(
            [c["key"] for c in prepare.find_candidates(ov)], ["demo:left-pad:2.0.0"]
        )
        for skip in (
            {"blocked_reason": "waits for upstream: x"},
            {"auto_updatable": True},
            {"snoozed": True},
            {"kind": "routine"},
        ):
            self.assertEqual(
                prepare.find_candidates(overview(self.repo, **skip)), [], skip
            )

    def test_ready_fix_lives_on_its_branch_until_landed(self) -> None:
        events = self.run_prepare(overview(self.repo), self.agent(change=True))
        self.assertEqual([e["key"] for e in events], ["prep-ready:demo:left-pad:2.0.0"])
        self.assertIn("contain", self.calls[0][0])
        self.assertIn("pi", self.calls[0])
        # The checkout is untouched; the branch has the agent's commit with its note.
        self.assertIn("^1.0.0", (self.repo / "package.json").read_text())
        self.assertIn(
            prepare.PREPARE_MARK,
            git(self.repo, "log", "-1", "--format=%B", "autopilot/left-pad-2.0.0"),
        )
        self.assertIn("Raised left-pad", events[0]["detail"])

        result = prepare.land("demo:left-pad:2.0.0", prepared_path=self.prepared)
        self.assertEqual(result["files"], ["package.json"])
        self.assertIn("^2.0.0", (self.repo / "package.json").read_text())
        self.assertNotIn("autopilot/", git(self.repo, "branch"))
        self.assertFalse(any(self.worktrees.iterdir()))
        self.assertEqual(
            self.run_prepare(overview(self.repo), self.agent(change=True)), []
        )  # landed: no event, no retry

    def test_repo_without_a_completed_scan_waits(self) -> None:
        ov = overview(self.repo)
        ov["projects"][0]["scan_gap"] = "gitleaks timed out"
        self.assertEqual(self.run_prepare(ov, self.agent(change=True)), [])
        self.assertEqual(self.calls, [])

    def test_no_change_reports_the_agents_reason_and_cleans_up(self) -> None:
        events = self.run_prepare(
            overview(self.repo),
            self.agent(change=False, note="Pod stub version, not Flutter."),
        )
        self.assertEqual(events[0]["key"], "prep-nofix:demo:left-pad:2.0.0")
        self.assertEqual(events[0]["detail"], "Pod stub version, not Flutter.")
        self.assertNotIn("autopilot/", git(self.repo, "branch"))
        # The next run does not ask the agent again; a gone finding resolves the note.
        self.run_prepare(overview(self.repo), self.agent(change=True))
        self.assertEqual(len(self.calls), 1)
        self.assertEqual(
            self.run_prepare(
                overview(self.repo, snoozed=True), self.agent(change=True)
            ),
            [],
        )

    def test_discard_removes_branch(self) -> None:
        self.run_prepare(overview(self.repo), self.agent(change=True))
        result = prepare.discard("demo:left-pad:2.0.0", prepared_path=self.prepared)
        self.assertEqual(result["version"], "2.0.0")
        self.assertNotIn("autopilot/", git(self.repo, "branch"))

    def test_land_refuses_dirty_files(self) -> None:
        self.run_prepare(overview(self.repo), self.agent(change=True))
        (self.repo / "package.json").write_text("{}\n")
        with self.assertRaises(ValueError):
            prepare.land("demo:left-pad:2.0.0", prepared_path=self.prepared)

    def test_agent_off_prepares_nothing_unless_asked(self) -> None:
        off = {**SETTINGS, "agent": "off"}
        self.assertEqual(
            self.run_prepare(
                overview(self.repo), self.agent(change=True), settings=off
            ),
            [],
        )
        self.assertEqual(self.calls, [])
        events = self.run_prepare(
            overview(self.repo),
            self.agent(change=True),
            settings=off,
            only="demo:left-pad:2.0.0",
        )
        self.assertEqual(len(self.calls), 1)
        self.assertEqual(events[0]["branch"], "autopilot/left-pad-2.0.0")


if __name__ == "__main__":
    unittest.main()
