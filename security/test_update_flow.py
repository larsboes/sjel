"""A finding with a released fix must land: scan gaps, dirty checkouts, severities, checks.

Repositories are temporary and scanners are fakes. No package manager runs.
"""

from __future__ import annotations

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import csv
import json
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import nullcontext
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest import mock

import autopilot
import prepare
import projects_overview
import remediate
import scan


def git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(repo), *args], capture_output=True, text=True, check=True
    ).stdout.strip()


def make_repo(path: Path, files: dict[str, str]) -> Path:
    path.mkdir(parents=True)
    git(path, "init", "-q", "-b", "main")
    git(path, "config", "user.email", "t@example.invalid")
    git(path, "config", "user.name", "Test")
    write(path, files)
    git(path, "add", "-A")
    git(path, "commit", "-q", "-m", "init")
    return path


def write(root: Path, files: dict[str, str]) -> None:
    for name, text in files.items():
        (root / name).parent.mkdir(parents=True, exist_ok=True)
        (root / name).write_text(text)


def rows(path: Path) -> list[dict[str, str]]:
    with path.open(newline="") as fh:
        return list(csv.DictReader(fh))


class TempCase(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()

    def configure_check(self, project: Path, **options) -> None:
        policy = self.root / "update-policy.json"
        policy.write_text(
            json.dumps({"checks": {autopilot._project_name(project): options}})
        )
        policy.chmod(0o600)
        self.enterContext(
            mock.patch.object(projects_overview, "DEFAULT_POLICY_CONFIG", policy)
        )


class TestScannerTimeout(TempCase):
    def scan(self, hangs: tuple[str, ...]) -> Path:
        """Run scan.py on the repositories `slow` and `ok`. `hangs` time out on `slow`."""
        out = self.root / "out"

        def fake_run(cmd, timeout=900):
            tool = Path(cmd[0]).name
            if tool in hangs and any("slow" in str(c) for c in cmd):
                raise subprocess.TimeoutExpired(cmd, timeout)
            if tool == "gitleaks":
                report = Path(cmd[cmd.index("-r") + 1])
                leak = {"RuleID": "r", "File": "f", "StartLine": 1, "Commit": "c1"}
                report.write_text(json.dumps([leak]))
            stdout = ""
            if tool == "git" and {"for-each-ref", "rev-list"} & set(cmd):
                stdout = "c1\n"
            if tool == "grype" and cmd[1] != "db":
                ref = {"bom-ref": "a", "name": "pkg", "version": "1.0.0"}
                vuln = {
                    "id": "GHSA-1",
                    "ratings": [{"severity": "high"}],
                    "affects": [
                        {
                            "ref": "a",
                            "versions": [{"status": "unaffected", "range": "1.0.1"}],
                        }
                    ],
                }
                stdout = json.dumps({"components": [ref], "vulnerabilities": [vuln]})
            if tool == "osv-scanner":
                stdout = '{"results": []}'
            return subprocess.CompletedProcess(cmd, 0, stdout, "")

        targets = []
        for name in ("ok", "slow"):
            (self.root / name).mkdir(exist_ok=True)
            targets.append(scan.Target(name, "repo", str(self.root / name)))
        argv = ["scan.py", "--offline", "--out", str(out), "--only", "repos"]
        with (
            mock.patch("sys.argv", argv),
            mock.patch("scan.shutil.which", return_value="/fake"),
            mock.patch.multiple(
                scan,
                run=fake_run,
                GITLEAKS_CACHE=self.root / "cache",
                load_kev=lambda **_: set(),
                _tool_version=lambda *a, **k: "1",
                discover_repos=lambda dev_root: targets,
                load_decision_memory=lambda: [],
                brew_outdated_formulae=lambda: set(),
                build_projects_overview=lambda **_: {"projects": []},
            ),
        ):
            scan.main()
        return out

    def test_a_timeout_is_an_error_of_that_target_only(self) -> None:
        for tool in ("gitleaks", "grype", "osv-scanner"):
            with self.subTest(tool=tool):
                out = self.scan((tool,))
                errors = {r["name"]: r["error"] for r in rows(out / "targets.csv")}
                self.assertEqual(errors["ok"], "")
                self.assertTrue(errors["slow"])
                summary = json.loads((out / "scan.json").read_text())
                self.assertEqual(summary["checked_repos"], ["ok"])
                self.assertEqual(len(summary["errors"]), 1)

    def test_a_failed_scan_keeps_the_last_known_rows(self) -> None:
        self.scan(())
        out = self.scan(("gitleaks", "grype"))
        for part, column in (("findings", "target"), ("secrets", "repo")):
            kept = [r[column] for r in rows(out / f"{part}.csv")]
            self.assertEqual(sorted(kept), ["ok", "slow"], part)


class TestFreshClone(TempCase):
    def test_a_bun_project_needs_no_installed_packages(self) -> None:
        (self.root / "bun.lock").write_text("{}")
        table = "| dom | 1.0.0 | 1.0.0 | 1.0.1 |"
        with (
            mock.patch.object(
                projects_overview, "_run_cmd", lambda *_a, **_k: (0, table, "")
            ),
            mock.patch("projects_overview.shutil.which", return_value="/fake"),
        ):
            updates, notes = projects_overview._live_updates_in(self.root)
        self.assertEqual([u["package"] for u in updates], ["dom"])
        self.assertEqual(notes, [])


class TestScanGapBlocksOneRepo(TempCase):
    def setUp(self) -> None:
        super().setUp()
        self.out = self.root / "out"
        self.out.mkdir()
        self.updated: list[str] = []
        self.actions: list[str] = []

    def run_autopilot(self, now: str, errors: dict[str, str]) -> dict:
        names = ("own/ok", "own/slow", "own/slow/plugins/part")

        def fake_scan(cmd, timeout):
            with (self.out / "targets.csv").open("w", newline="") as fh:
                writer = csv.writer(fh)
                writer.writerow(["name", "kind", "error"])
                writer.writerows([n, "repo", e] for n, e in errors.items())

        def overview(**_):
            return {
                "projects": [
                    {
                        "name": n,
                        "path": str(self.root / n),
                        "policy": "auto",
                        "updates": [
                            {"package": "zod", "current": "1.0.0", "latest": "1.0.1"}
                            | {"risk": "safe", "owner_path": str(self.root / n)}
                        ],
                    }
                    for n in names
                ]
            }

        def job(job, repo, *_a, **_k):
            self.updated.append(str(Path(job["path"]).relative_to(self.root)))

        def actions(work, name, policy, branch, apply, *_a):
            self.actions.append(f"{work.name}:{apply}")

        nothing = mock.Mock(return_value=[])
        load_state = autopilot.load_state
        with (
            mock.patch.multiple(
                autopilot,
                STATE_PATH=self.root / "state.json",
                load_state=lambda: load_state(self.root / "state.json"),
                PROGRESS_PATH=self.root / "progress.json",
                run_scan=fake_scan,
                build_projects_overview=overview,
                _run_auto_job=job,
                _actions_for_repo=actions,
                run_watch=nothing,
                run_upstream=nothing,
                run_global_tools=nothing,
                run_toolchain_eol=nothing,
                run_client_reports=nothing,
                notify=mock.Mock(),
                _now=lambda: now,
            ),
            mock.patch.object(prepare, "run_prepare", nothing),
            mock.patch.object(autopilot.github_alerts, "refresh", nothing),
        ):
            return autopilot.run(
                apply=True, skip_scan=False, offline=False, out_dir=self.out
            )

    def test_only_the_repo_with_the_gap_waits_and_the_gap_repeats_daily(self) -> None:
        for name in ("own/ok", "own/slow"):
            files = {"package.json": "{}", ".github/workflows/ci.yml": "on: push\n"}
            if name == "own/slow":
                files["plugins/part/package.json"] = "{}"
            make_repo(self.root / name, files)
        gap = {"own/ok": "", "own/slow": "gitleaks timed out"}

        first = self.run_autopilot("2026-12-01T10:00:00", gap)
        self.assertEqual(self.updated, ["own/ok"])
        self.assertEqual(sorted(self.actions), ["ok:True", "slow:False"])
        failed = [e for e in first["events"] if e["key"].startswith("scan-failed:")]
        self.assertEqual(len(failed), 1)
        self.assertEqual(failed[0]["severity"], "action")
        self.assertIn("own/slow", failed[0]["title"])
        self.assertIn("gitleaks timed out", failed[0]["title"])

        again = self.run_autopilot("2026-12-01T15:00:00", gap)
        self.assertEqual(again["new_events"], 0, again["events"])  # same day: once
        next_day = self.run_autopilot("2026-12-02T10:00:00", gap)
        self.assertEqual(next_day["new_events"], 1)
        times = [
            e["time"] for e in next_day["events"] if e["key"].startswith("scan-failed:")
        ]
        self.assertEqual(times, ["2026-12-02T10:00:00"])  # moved, not doubled

        self.updated.clear()
        fixed = self.run_autopilot("2026-12-03T10:00:00", {**gap, "own/slow": ""})
        self.assertIn("own/slow", self.updated)
        self.assertEqual(fixed["events"], [])

    def test_a_repo_that_the_scan_does_not_know_is_not_updated(self) -> None:
        for name in ("own/ok", "own/slow"):
            make_repo(self.root / name, {"package.json": "{}"})
        self.run_autopilot("2026-12-01T10:00:00", {"own/ok": ""})
        self.assertEqual(self.updated, ["own/ok"])
        self.assertNotIn("own/slow", self.updated)

    def test_missing_optional_scanner_is_no_gap(self) -> None:
        make_repo(self.root / "own/ok", {"package.json": "{}"})
        self.run_autopilot("2026-12-01T10:00:00", {"own/ok": "OSV unavailable"})
        self.assertEqual(self.updated, ["own/ok"])

    def test_undo_of_a_merged_commit_points_to_the_checkout(self) -> None:
        repo = make_repo(self.root / "own/ok", {"package.json": "{}"})
        work = self.root / "worktree"
        work.mkdir()
        commit = autopilot.event("auto-commit:abc", "auto", "info", "t", "", "own/ok")
        commit |= {"repo": str(work), "branch": "autopilot/deps"}
        commit |= {"commit": "abc", "time": "2026-12-01T09:00:00"}
        state = {"reported": {}, "events": [commit], "acked": ""}
        (self.root / "state.json").write_text(json.dumps(state))
        moved = mock.Mock(return_value=([], {str(work): str(repo)}))
        with mock.patch.object(autopilot, "run_merge", moved):
            result = self.run_autopilot("2026-12-02T10:00:00", {"own/ok": ""})
        (event,) = [e for e in result["events"] if e["key"] == "auto-commit:abc"]
        self.assertEqual((event["repo"], event["branch"]), (str(repo), ""))
        self.assertTrue(moved.call_args.kwargs["apply"])

    def test_a_failed_step_repeats_daily_until_it_succeeds(self) -> None:
        state: dict = {}
        failed = autopilot.event("stage-failed:scan:X", "autopilot", "action", "t")
        merge = autopilot.merge_events
        self.assertEqual(len(merge(state, [failed], "2026-12-01T10:00:00")), 1)
        self.assertEqual(len(merge(state, [failed], "2026-12-01T12:00:00")), 0)
        self.assertEqual(len(merge(state, [failed], "2026-12-02T10:00:00")), 1)
        self.assertEqual(len(state["events"]), 1)
        merge(state, [], "2026-12-03T10:00:00", ran_stages={"overview"})
        self.assertEqual(len(state["events"]), 1)  # --skip-scan proves nothing
        merge(state, [], "2026-12-03T11:00:00", ran_stages={"scan"})
        self.assertEqual(state["events"], [])


class UpdateRepoCase(TempCase):
    """A repository with one update that `remediate_project_update` applies to its lockfile."""

    def setUp(self) -> None:
        super().setUp()
        self.worktrees = self.root / "worktrees"
        self.repo = make_repo(
            self.root / "proj",
            {
                "package.json": '{"scripts":{"test":"true"}}',
                "bun.lock": "v1",
                "notes.txt": "a",
            },
        )
        self.enterContext(
            mock.patch.object(autopilot, "GUEST_WORKTREE_DIR", self.worktrees)
        )
        self.seen: list[Path] = []
        self.installs: list[Path] = []
        # `create=True` lets this test fail on behavior, not on a missing name.
        self.enterContext(
            mock.patch.object(
                autopilot,
                "install_locked",
                lambda d: self.installs.append(Path(d)) or "",
                create=True,
            )
        )
        self.enterContext(
            mock.patch.object(autopilot, "remediate_project_update", self.update)
        )

    def update(self, path, **_kw) -> dict:
        lock = Path(path) / "bun.lock"
        self.seen.append(Path(path))
        if lock.read_text() == "v2":
            return {"status": "unchanged", "path": path, "backups": []}
        backup = self.root / "bun.lock.bak"
        backup.write_text(lock.read_text())
        lock.write_text("v2")
        copies = [{"original": str(lock), "backup": str(backup)}]
        return {
            "status": "updated",
            "path": path,
            "backups": copies,
            "test_passed": True,
            "checked_files": remediate.dependency_hashes(copies),
            "smoke_test_command": "bun run test",
        }

    def overview(self, **project) -> dict:
        update = {"package": "zod", "risk": "safe", "kind": "security"}
        update |= {"vuln": "GHSA-1", "owner_path": str(self.repo)}
        return {
            "projects": [
                {"name": "proj", "path": str(self.repo), "policy": "auto"}
                | {"updates": [update]}
                | project
            ]
        }

    def snapshot(self) -> tuple:
        return (
            git(self.repo, "rev-parse", "HEAD"),
            git(self.repo, "branch", "--show-current"),
            git(self.repo, "ls-files", "-s"),
            git(self.repo, "status", "--porcelain"),
            {p.name: p.read_text() for p in sorted(self.repo.iterdir()) if p.is_file()},
        )

    def make_dirty(self) -> None:
        write(self.repo, {"notes.txt": "work in progress", "new.txt": "staged"})
        git(self.repo, "add", "new.txt")


class TestDirtyRepo(UpdateRepoCase):
    def test_update_lands_on_the_deps_branch_and_the_checkout_stays(self) -> None:
        self.make_dirty()
        before = self.snapshot()
        events, commits = autopilot.run_auto(self.overview(), apply=True)
        self.assertEqual(self.snapshot(), before)
        self.assertEqual([c["branch"] for c in commits], ["autopilot/deps"])
        self.assertEqual(git(self.repo, "show", "autopilot/deps:bun.lock"), "v2")
        self.assertEqual(git(self.repo, "show", "autopilot/deps:notes.txt"), "a")
        self.assertIn(self.worktrees, self.seen[0].parents)
        self.assertEqual(self.installs, self.seen)
        waiting = [e for e in events if e["key"].startswith("auto-branch:")]
        self.assertEqual([e["severity"] for e in waiting], ["action"])

        # The next run finds the fix on the branch and adds no commit.
        tip = git(self.repo, "rev-parse", "autopilot/deps")
        _, again = autopilot.run_auto(self.overview(), apply=True)
        self.assertEqual(again, [])
        self.assertEqual(git(self.repo, "rev-parse", "autopilot/deps"), tip)
        self.assertEqual(self.snapshot(), before)

    def test_undo_reverts_on_the_deps_branch(self) -> None:
        self.make_dirty()
        before = self.snapshot()
        events, commits = autopilot.run_auto(self.overview(), apply=True)
        with (
            mock.patch.object(autopilot, "STATE_PATH", self.root / "state.json"),
            mock.patch.object(autopilot, "DEFAULT_SECURITY_DIR", self.root / "out"),
        ):
            autopilot.undo_commit(
                Path(commits[0]["repo"]),
                commits[0]["commit"],
                pins_path=self.root / "pins.json",
            )
        self.assertEqual(git(self.repo, "show", "autopilot/deps:bun.lock"), "v1")
        self.assertEqual(self.snapshot(), before)

    def test_clean_repo_without_origin_still_commits_on_its_own_branch(self) -> None:
        _, commits = autopilot.run_auto(self.overview(), apply=True)
        self.assertEqual([c["branch"] for c in commits], [""])
        self.assertEqual((self.repo / "bun.lock").read_text(), "v2")
        self.assertEqual(git(self.repo, "branch", "--list", "autopilot/*"), "")

    def test_dirty_guest_branch_checkout_still_waits(self) -> None:
        git(self.repo, "checkout", "-q", "-b", "sjel-updates")
        self.make_dirty()
        before = self.snapshot()
        events, commits = autopilot.run_auto(
            self.overview(commit_branch="sjel-updates", group="Clients"), apply=True
        )
        self.assertEqual((commits, self.seen), ([], []))
        self.assertTrue(events[0]["key"].startswith("auto-dirty:"))
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(git(self.repo, "branch", "--list", "autopilot/*"), "")

    def test_nested_manifest_of_a_guest_repo_stays_on_the_guest_branch(self) -> None:
        nested = {
            "web/package.json": '{"scripts":{"test":"true"}}',
            "web/bun.lock": "v1",
        }
        write(self.repo, nested)
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "web")
        head = git(self.repo, "rev-parse", "HEAD")
        overview = self.overview(commit_branch="sjel-updates", group="Clients")
        overview["projects"][0]["updates"][0]["owner_path"] = str(self.repo / "web")
        for dirty in (False, True):
            with self.subTest(dirty=dirty):
                if dirty:
                    self.make_dirty()
                    git(self.repo, "branch", "-D", "sjel-updates")
                _, commits = autopilot.run_auto(overview, apply=True)
                self.assertEqual([c["branch"] for c in commits], ["sjel-updates"])
                self.assertEqual(git(self.repo, "rev-parse", "HEAD"), head)
        self.assertEqual(git(self.repo, "branch", "--list", "autopilot/*"), "")

    def test_dry_run_creates_nothing_and_names_the_branch(self) -> None:
        self.make_dirty()
        before = self.snapshot()
        events, _ = autopilot.run_auto(self.overview(), apply=False)
        self.assertIn("autopilot/deps", events[0]["title"])
        self.assertEqual(self.snapshot(), before)
        self.assertFalse(self.worktrees.exists())

    def test_worktree_setup_precedes_update_and_refreshes_ignored_files(self):
        write(self.repo, {".gitignore": "local/\n"})
        git(self.repo, "add", ".gitignore")
        git(self.repo, "commit", "-qm", "ignore local inputs")
        self.make_dirty()
        self.configure_check(
            self.repo,
            copy=["local/input"],
            setup=[
                sys.executable,
                "-I",
                "-c",
                "from pathlib import Path; Path('local/result').write_bytes(Path('local/input').read_bytes())",
            ],
        )
        seen = []

        def update(path, **kw):
            self.assertEqual(self.installs[-1], Path(path))
            seen.append((Path(path) / "local/result").read_text())
            return self.update(path, **kw)

        with mock.patch.object(autopilot, "remediate_project_update", update):
            for value in ("first", "second"):
                write(self.repo, {"local/input": value})
                autopilot.run_auto(self.overview(), apply=True)
        self.assertEqual(seen, ["first", "second"])
        self.assertFalse((self.repo / "local/result").exists())
        self.assertEqual(
            git(self.repo, "diff", "--name-only", "HEAD", "autopilot/deps"), "bun.lock"
        )

    def test_setup_only_runs_inside_sjels_worktree(self):
        marker = self.root / "ran"
        self.configure_check(
            self.repo,
            setup=[sys.executable, "-I", "-c", f"open({str(marker)!r}, 'w').close()"],
        )
        self.make_dirty()
        autopilot.run_auto(self.overview(), apply=False)
        self.assertFalse(marker.exists())
        self.assertEqual(self.seen, [])
        git(self.repo, "commit", "-qam", "finish pending changes")
        _, commits = autopilot.run_auto(self.overview(), apply=True)
        self.assertEqual(len(commits), 1)
        self.assertFalse(marker.exists())

    def test_setup_cannot_change_tracked_inputs(self):
        self.make_dirty()
        self.configure_check(
            self.repo,
            setup=[
                sys.executable,
                "-I",
                "-c",
                "from pathlib import Path; Path('bun.lock').write_text('changed')",
            ],
        )
        events, commits = autopilot.run_auto(self.overview(), apply=True)
        self.assertEqual((self.seen, commits), ([], []))
        self.assertTrue(events[0]["key"].startswith("auto-setup:"))
        self.assertIn("clean", events[0]["detail"])
        self.assertEqual((self.repo / "bun.lock").read_text(), "v1")

    def test_setup_rejects_a_policy_writable_by_others(self):
        self.make_dirty()
        self.configure_check(self.repo, setup=[sys.executable, "-I", "-c", "pass"])
        projects_overview.DEFAULT_POLICY_CONFIG.chmod(0o620)
        events, commits = autopilot.run_auto(self.overview(), apply=True)
        self.assertEqual((self.seen, commits), ([], []))
        self.assertTrue(events[0]["key"].startswith("auto-setup:"))

    def test_setup_failure_blocks_the_job_without_exposing_output(self):
        self.make_dirty()
        self.configure_check(
            self.repo,
            setup=[sys.executable, "-I", "-c", "raise SystemExit('private-output')"],
        )
        events, commits = autopilot.run_auto(self.overview(), apply=True)
        self.assertEqual((self.seen, commits), ([], []))
        self.assertTrue(events[0]["key"].startswith("auto-setup:"))
        self.assertNotIn("private-output", str(events))

    def test_repository_cannot_supply_setup_or_redirect_a_copy(self):
        marker = self.root / "ran"
        command = [sys.executable, "-I", "-c", f"open({str(marker)!r}, 'w').close()"]
        write(
            self.repo,
            {
                "package.json": json.dumps(
                    {"scripts": {"test": "true"}, "sjel": {"setup": command}}
                ),
                ".gitignore": "local\n",
                "update-policy.json": json.dumps(
                    {"checks": {autopilot._project_name(self.repo): {"setup": command}}}
                ),
            },
        )
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-qm", "repository declarations")
        self.make_dirty()
        _, commits = autopilot.run_auto(self.overview(), apply=True)
        self.assertEqual(len(commits), 1)
        self.assertFalse(marker.exists())
        work = self.seen.pop()
        link = self.root / "policy-link"
        link.symlink_to(self.repo / "update-policy.json")
        with mock.patch.object(projects_overview, "DEFAULT_POLICY_CONFIG", link):
            events, _ = autopilot.run_auto(self.overview(), apply=True)
        self.assertTrue(events[0]["key"].startswith("auto-setup:"))
        self.assertFalse(marker.exists())
        outside = self.root / "outside"
        outside.mkdir()
        (work / "local").symlink_to(outside, target_is_directory=True)
        self.assertEqual(git(work, "status", "--porcelain"), "")
        write(self.repo, {"local/input": "data"})
        for path in (
            "local/input",
            "../other",
            str(outside),
            "notes.txt",
            ".git/config",
        ):
            with self.subTest(path=path):
                self.configure_check(self.repo, copy=[path], setup=command)
                events, _ = autopilot.run_auto(self.overview(), apply=True)
                self.assertTrue(events[0]["key"].startswith("auto-setup:"))
                self.assertEqual(self.seen, [])
                self.assertFalse(marker.exists())
                self.assertFalse((outside / "input").exists())

    def test_no_update_without_the_locked_packages(self) -> None:
        self.make_dirty()
        with mock.patch.object(
            autopilot, "install_locked", lambda d: "lock is stale", create=True
        ):
            events, commits = autopilot.run_auto(self.overview(), apply=True)
        self.assertEqual((commits, self.seen), ([], []))
        self.assertTrue(events[0]["key"].startswith("auto-install:"))

    def test_action_updates_of_a_dirty_repo_use_the_branch(self) -> None:
        old, new = "a" * 40, "b" * 40
        workflow = ".github/workflows/ci.yml"
        write(self.repo, {workflow: f"      - uses: a/b@{old} # v1.0.0\n"})
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "ci")
        self.make_dirty()
        before = self.snapshot()
        with (
            mock.patch.object(autopilot, "latest_action_tag", lambda s: "v1.0.1"),
            mock.patch.object(autopilot, "action_tag_sha", lambda s, t: new),
        ):
            autopilot.run_actions(
                self.overview(),
                apply=True,
                offline=False,
                pins_path=self.root / "pins.json",
            )
        self.assertEqual(self.snapshot(), before)
        self.assertIn(new, git(self.repo, "show", f"autopilot/deps:{workflow}"))


def uv_lock(**versions: str) -> str:
    return "".join(
        f'[[package]]\nname = "{name}"\nversion = "{version}"\n\n'
        for name, version in versions.items()
    )


class TestCommitNamesWhatChanged(UpdateRepoCase):
    """The commit names the packages that the lockfile raised, not the ones that were planned."""

    def setUp(self) -> None:
        super().setUp()
        write(self.repo, {"uv.lock": uv_lock(numpy="2.5.5", cv="5.1")})
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "uv")
        self.new_lock = uv_lock(numpy="2.6.0", cv="5.1")
        self.rules: list[dict] = []
        self.enterContext(
            mock.patch.object(autopilot, "load_decision_memory", lambda: self.rules)
        )

    def update(self, path, **_kw) -> dict:
        lock, backup = Path(path) / "uv.lock", self.root / "backup/uv.lock"
        backup.parent.mkdir(exist_ok=True)
        backup.write_text(lock.read_text())
        lock.write_text(self.new_lock)
        copies = [{"original": str(lock), "backup": str(backup)}]
        return {
            "status": "updated",
            "ecosystem": "uv",
            "backups": copies,
            "test_passed": True,
            "checked_files": remediate.dependency_hashes(copies),
            "smoke_test_command": "bun run test",
        }

    def film(self) -> dict:
        base = {"risk": "review", "owner_path": str(self.repo)}
        return self.overview(
            updates=[
                base
                | {"package": "ffmpeg", "kind": "security", "vuln": "CVE-1"}
                | {"current": "9.0.2", "latest": "9.1", "severity": "critical"}
                | {"owner_package": "cv"},
                base
                | {"package": "numpy", "kind": "routine"}
                | {"current": "2.5.5", "latest": "2.6.0"},
            ]
        )

    def test_a_package_that_stayed_is_not_in_the_commit(self) -> None:
        events, (commit,) = autopilot.run_auto(self.film(), apply=True)
        message = git(self.repo, "log", "-1", "--format=%B")
        self.assertTrue(message.startswith("deps: update numpy\n"))
        self.assertNotIn("ffmpeg", message)
        self.assertEqual(commit["fixes"], [])
        manual = [e for e in events if e["key"].startswith("auto-manual:")]
        self.assertEqual(len(manual), 1)
        self.assertIn("ffmpeg 9.1 ships inside cv", manual[0]["title"])

    def test_an_accepted_finding_asks_nothing(self) -> None:
        self.rules = [{"target": "proj", "package": "ffmpeg"}]
        events, _ = autopilot.run_auto(self.film(), apply=True)
        self.assertEqual([e for e in events if e["severity"] == "action"], [])

    def test_a_rewritten_lockfile_without_an_update_is_no_commit(self) -> None:
        self.new_lock = "# resolved again\n" + uv_lock(numpy="2.5.5", cv="5.1")
        _, commits = autopilot.run_auto(self.film(), apply=True)
        self.assertEqual(commits, [])
        self.assertEqual(git(self.repo, "status", "--porcelain"), "")


class TestLockfiles(TempCase):
    def test_versions_of_each_format(self) -> None:
        for name, text in {
            "uv.lock": uv_lock(a="1.0"),
            "Cargo.lock": uv_lock(a="1.0"),
            "package-lock.json": '{"packages": {"": {"version": "9"}, "node_modules/x/node_modules/a": {"version": "1.0"}}}',
            "bun.lock": '{\n  "packages": {\n    "x/a": ["a@1.0", "", {}, "sha512-z"],\n  }\n}',
            "go.sum": "a 1\na v1.0 h1:x=\na v1.0/go.mod h1:y=\n",
        }.items():
            with self.subTest(name=name):
                lock = self.root / name
                lock.write_text(text)
                want = {"v1.0"} if name == "go.sum" else {"1.0"}
                self.assertEqual(remediate.locked_versions(lock), {"a": want})

    def test_uv_keeps_the_cooldown_of_the_lockfile(self) -> None:
        write(self.root, {"pyproject.toml": "", "uv.lock": uv_lock(a="1.0")})

        def command(*packages: str) -> list[str]:
            return remediate._plan_project_update_command(
                self.root, ["Python"], list(packages)
            )[0]

        self.assertNotIn("--exclude-newer", command("a"))
        write(self.root, {"uv.lock": '[options]\nexclude-newer-span = "P7D"\n'})
        for args in (command(), command("a")):
            at = args.index("--exclude-newer")
            self.assertEqual(args[at + 1], "P7D")

    def test_unknown_format_is_not_read_as_unchanged(self) -> None:
        new, old = self.root / "yarn.lock", self.root / "old"
        new.write_text("a")
        old.write_text("b")
        copies = [{"original": str(new), "backup": str(old)}]
        self.assertIsNone(remediate.changed_packages(copies))

    def test_a_library_in_a_wheel_belongs_to_the_wheel(self) -> None:
        site = ".venv/lib/python3.13/site-packages"
        library = "cv2/.dylibs/libavcodec.dylib"
        write(
            self.root,
            {
                "pyproject.toml": "",
                f"{site}/{library}": "",
                f"{site}/opencv_python-5.1.0.95.dist-info/RECORD": f"{library},sha256=x,1\n",
            },
        )
        owner = projects_overview.resolve_update_owner(
            self.root, "ffmpeg", f"{site}/{library}"
        )
        self.assertEqual(owner[1:], ("opencv-python", "via opencv-python"))


class TestPushDepsBranch(UpdateRepoCase):
    """In a repository with an `origin`, updates go to `autopilot/deps`, and only that branch is pushed."""

    def setUp(self) -> None:
        super().setUp()
        self.remote = self.root / "remote.git"
        subprocess.run(
            ["git", "init", "-q", "--bare", "-b", "main", str(self.remote)], check=True
        )
        git(self.repo, "remote", "add", "origin", str(self.remote))
        git(self.repo, "push", "-q", "-u", "origin", "main")
        self.main = git(self.repo, "rev-parse", "main")

    def run_and_push(self, **project) -> tuple[list[dict], list[dict]]:
        overview = self.overview(**project)
        events, commits = autopilot.run_auto(overview, apply=True)
        return events, commits + autopilot.run_push(overview, apply=True, offline=False)

    def remote_ref(self, branch: str) -> str:
        return git(
            self.remote,
            "for-each-ref",
            "--format=%(objectname)",
            f"refs/heads/{branch}",
        )

    def test_clean_checkout_stays_and_only_the_branch_is_pushed(self) -> None:
        before = self.snapshot()
        events, (commit,) = self.run_and_push()
        self.assertEqual(commit["branch"], "autopilot/deps")
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(self.remote_ref("main"), self.main)
        self.assertEqual(git(self.remote, "show", "autopilot/deps:bun.lock"), "v2")
        self.assertIn("auto-branch:", events[-1]["key"])
        # Nothing new: no commit and no failed push.
        self.assertEqual(self.run_and_push()[1], [])

    def test_unpushed_work_is_never_published(self) -> None:
        write(self.repo, {"secret.txt": "my work"})
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "not pushed yet")
        self.run_and_push()
        self.assertEqual(
            git(self.remote, "ls-tree", "--name-only", "autopilot/deps").split(),
            ["bun.lock", "notes.txt", "package.json"],
        )
        self.assertEqual(self.remote_ref("main"), self.main)

    def test_a_commit_of_mine_on_the_branch_stops_the_push(self) -> None:
        write(self.repo, {"secret.txt": "my work"})
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "not pushed yet")
        git(self.repo, "branch", "autopilot/deps")
        _, (_, blocked) = self.run_and_push()
        self.assertTrue(blocked["key"].startswith("auto-push:"))
        self.assertEqual(blocked["severity"], "action")
        self.assertEqual(self.remote_ref("autopilot/deps"), "")

    def test_no_push_for_a_guest_repo_a_dry_run_or_offline(self) -> None:
        overview = self.overview()
        autopilot.run_auto(overview, apply=True)
        guest = self.overview(commit_branch="sjel-updates", group="Clients")
        autopilot.run_push(guest, apply=True, offline=False)
        autopilot.run_push(overview, apply=False, offline=False)
        autopilot.run_push(overview, apply=True, offline=True)
        self.assertEqual(self.remote_ref("autopilot/deps"), "")

    def test_the_branch_follows_main_after_a_merge_on_the_remote(self) -> None:
        self.run_and_push()
        git(self.remote, "update-ref", "refs/heads/main", "refs/heads/autopilot/deps")
        events, commits = self.run_and_push()
        self.assertEqual((events, commits), ([], []))

    def test_a_branch_deleted_on_the_remote_starts_again_from_main(self) -> None:
        self.run_and_push()
        git(self.remote, "update-ref", "-d", "refs/heads/autopilot/deps")
        _, (commit,) = self.run_and_push()
        self.assertEqual(git(self.repo, "rev-parse", "autopilot/deps^"), self.main)
        self.assertTrue(self.remote_ref("autopilot/deps").startswith(commit["commit"]))

    def test_undo_pushes_the_revert(self) -> None:
        _, (commit,) = self.run_and_push()
        with (
            mock.patch.object(autopilot, "STATE_PATH", self.root / "state.json"),
            mock.patch.object(autopilot, "DEFAULT_SECURITY_DIR", self.root / "out"),
        ):
            undone = autopilot.undo_commit(
                Path(commit["repo"]),
                commit["commit"],
                pins_path=self.root / "pins.json",
            )
        self.assertNotIn("not_pushed", undone)
        self.assertEqual(git(self.remote, "show", "autopilot/deps:bun.lock"), "v1")


class TestMergeDepsBranch(TempCase):
    """`autopilot/deps` goes into `main` only with the repository's `merge` policy."""

    CHECK = '{"scripts":{"test":"true"}}'

    def setUp(self) -> None:
        super().setUp()
        self.worktrees = self.root / "worktrees"
        self.repo = make_repo(
            self.root / "proj",
            {"app/package.json": self.CHECK, "app/bun.lock": "v1\n", "notes.txt": "a"},
        )
        remote = self.root / "remote.git"
        subprocess.run(["git", "init", "-q", "--bare", str(remote)], check=True)
        git(self.repo, "remote", "add", "origin", str(remote))
        git(self.repo, "push", "-q", "-u", "origin", "main")
        self.remote_refs = git(remote, "for-each-ref")
        self.remote = remote
        self.checked: list[str] = []
        self.check_passes = True

        def smoke(cmd, cwd):
            self.checked.append((Path(cwd) / "bun.lock").read_text())
            return self.check_passes, "", set()

        for name, value in (
            ("GUEST_WORKTREE_DIR", self.worktrees),
            ("install_locked", lambda d: ""),
            ("_run_smoke_test", smoke),
        ):
            self.enterContext(mock.patch.object(autopilot, name, value))
        self.commit_on_deps({"app/bun.lock": "v2\n"})

    def commit_on_deps(self, files: dict[str, str]) -> None:
        work = self.root / "side"
        exists = git(self.repo, "branch", "--list", "autopilot/deps")
        new = ["autopilot/deps"] if exists else ["-b", "autopilot/deps"]
        if exists:
            git(self.repo, "worktree", "add", "-q", str(work), *new)
        else:
            git(self.repo, "worktree", "add", "-q", *new, str(work))
        write(work, files)
        git(work, "add", "-A")
        git(work, "commit", "-q", "-m", "deps: update")
        git(self.repo, "worktree", "remove", str(work))

    def commit(self, files: dict[str, str]) -> None:
        write(self.repo, files)
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "my work")

    def merge(self, **project) -> tuple[list[dict], dict]:
        overview = {
            "projects": [
                {"name": "proj", "path": str(self.repo), "policy": "auto"}
                | {"merge_into": "main", "updates": []}
                | project
            ]
        }
        events, moved = autopilot.run_merge(overview, apply=True)
        self.assertEqual(git(self.remote, "for-each-ref"), self.remote_refs)
        self.waiting = autopilot.run_auto(overview, apply=True)[0]
        return events, moved

    def state(self) -> tuple:
        return (
            git(self.repo, "rev-parse", "HEAD", "main", "autopilot/deps"),
            git(self.repo, "branch", "--show-current"),
            git(self.repo, "ls-files", "-s"),
            git(self.repo, "status", "--porcelain"),
            (self.repo / "app/bun.lock").read_text(),
        )

    def assert_waits(self, why: str, **project) -> None:
        before = self.state()
        events, moved = self.merge(**project)
        self.assertEqual((events, moved), ([], {}))
        self.assertEqual(self.state(), before)
        (waiting,) = self.waiting
        self.assertTrue(waiting["key"].startswith("auto-branch:"))
        self.assertEqual(waiting["severity"], "action")
        self.assertIn(why, waiting["detail"])

    def test_nested_setup_failure_blocks_merge_before_the_check(self):
        self.configure_check(
            self.repo / "app", setup=[sys.executable, "-I", "-c", "exit(1)"]
        )
        self.assert_waits("setup")
        self.assertEqual(self.checked, [])

    def test_clean_merge_is_a_fast_forward_after_the_check(self) -> None:
        tip = git(self.repo, "rev-parse", "autopilot/deps")
        events, moved = self.merge()
        self.assertEqual(git(self.repo, "rev-parse", "main"), tip)
        self.assertEqual((self.repo / "app/bun.lock").read_text(), "v2\n")
        self.assertEqual(git(self.repo, "status", "--porcelain"), "")
        self.assertEqual(self.checked, ["v2\n"])
        self.assertTrue(events[0]["key"].startswith("auto-merged:"))
        self.assertEqual(list(moved.values()), [str(self.repo)])
        self.assertEqual(self.waiting, [])
        # Nothing is left to merge, so the next run does not check again.
        self.assertEqual(self.merge(), ([], {}))
        self.assertEqual(len(self.checked), 1)

    def test_dirty_checkout_waits(self) -> None:
        write(self.repo, {"new.txt": "untracked"})
        self.assert_waits("uncommitted")
        self.assertEqual(self.checked, [])

    def test_other_branch_checked_out_waits(self) -> None:
        git(self.repo, "checkout", "-q", "-b", "feature")
        self.assert_waits("not on main")
        self.assertEqual(self.checked, [])

    def test_moved_main_is_merged_into_the_branch_and_checked_again(self) -> None:
        self.commit({"notes.txt": "b"})
        main = git(self.repo, "rev-parse", "main")
        self.merge()
        self.assertEqual(self.checked, ["v2\n"])
        self.assertEqual((self.repo / "notes.txt").read_text(), "b")
        self.assertEqual((self.repo / "app/bun.lock").read_text(), "v2\n")
        git(self.repo, "merge-base", "--is-ancestor", main, "main")
        self.assertEqual(
            git(self.repo, "rev-parse", "main"),
            git(self.repo, "rev-parse", "autopilot/deps"),
        )

    def test_moved_main_with_a_failing_check_changes_no_branch(self) -> None:
        self.commit({"notes.txt": "b"})
        self.check_passes = False
        self.assert_waits("check fails")

    def test_conflict_is_aborted_and_reported(self) -> None:
        self.commit({"app/bun.lock": "mine\n"})
        self.assert_waits("conflict")
        self.assertEqual(self.checked, [])
        (work,) = self.worktrees.iterdir()
        self.assertEqual(git(work, "status", "--porcelain"), "")

    def test_repo_without_the_policy_waits_for_the_owner(self) -> None:
        self.assert_waits("does not merge", merge_into="")
        self.assertEqual(self.checked, [])

    def test_incomplete_scan_waits(self) -> None:
        self.assert_waits("scan", scan_gap="gitleaks timed out")

    def test_files_that_no_check_covers_wait(self) -> None:
        self.commit_on_deps({"other/run.py": "print()"})
        self.assert_waits("other/run.py")

    def test_main_that_moves_during_the_check_waits(self) -> None:
        def smoke(cmd, cwd):
            self.commit({"notes.txt": "late"})
            return True, "", set()

        with mock.patch.object(autopilot, "_run_smoke_test", smoke):
            events, moved = self.merge()
        self.assertEqual((events, moved), ([], {}))
        self.assertEqual((self.repo / "app/bun.lock").read_text(), "v1\n")
        self.assertIn("moved", self.waiting[0]["detail"])

    def test_dry_run_merges_nothing(self) -> None:
        before = self.state()
        overview = {
            "projects": [{"name": "proj", "path": str(self.repo), "policy": "auto"}]
        }
        overview["projects"][0]["merge_into"] = "main"
        self.assertEqual(autopilot.run_merge(overview, apply=False), ([], {}))
        self.assertEqual(self.state(), before)

    def test_policy_value_is_per_repo_off_by_default_and_never_for_guests(self) -> None:
        dev = self.root / "Developer"
        for name in ("own/a", "own/b", "clients/c"):
            make_repo(dev / name, {"package.json": "{}"})
        config = self.root / "policy.json"

        def merge_into(text: str) -> dict[str, str]:
            config.write_text(text)
            overview = projects_overview.build_projects_overview(
                dev_root=dev,
                security_dir=self.root / "none",
                groups_config=self.root / "none.json",
                pins_path=self.root / "pins.json",
                policy_config=config,
            )
            return {p["name"]: p["merge_into"] for p in overview["projects"]}

        self.assertEqual(set(merge_into("{}").values()), {""})
        approved = {"merge": {"own/a": "main", "clients/c": "main", "own/b": True}}
        self.assertEqual(
            merge_into(json.dumps(approved)),
            {"own/a": "main", "own/b": "", "clients/c": ""},
        )


class TestFindingLocations(TempCase):
    def setUp(self) -> None:
        super().setUp()
        self.repo = self.root / "own/app"
        self.target = scan.Target(name="own/app", kind="repo", path=str(self.repo))

    def grype(self, *groups, vid="GHSA-1"):
        components = [
            {
                "bom-ref": str(i),
                "name": "dep",
                "version": "1.0.0",
                "properties": [
                    {"name": f"syft:location:{j}:path", "value": path}
                    for j, path in enumerate(paths)
                ],
            }
            for i, paths in enumerate(groups)
        ]
        affects = [
            {
                "ref": c["bom-ref"],
                "versions": [{"status": "unaffected", "range": "1.0.1"}],
            }
            for c in components
        ]
        bom = {
            "components": components,
            "vulnerabilities": [
                {"id": vid, "ratings": [{"severity": "high"}], "affects": affects}
            ],
        }
        with mock.patch.object(
            scan,
            "run",
            return_value=subprocess.CompletedProcess([], 0, json.dumps(bom)),
        ):
            return scan.grype(self.target)

    def osv(self, *paths, aliases=None):
        package = {
            "package": {"name": "dep", "version": "1.0.0"},
            "vulnerabilities": [{"id": "GHSA-1", "aliases": aliases or []}],
        }
        results = [
            {"source": {"path": str(self.repo / path)}, "packages": [package]}
            for path in paths
        ]
        response = subprocess.CompletedProcess([], 1, json.dumps({"results": results}))
        with (
            mock.patch.object(scan.shutil, "which", return_value="osv-scanner"),
            mock.patch.object(scan, "run", return_value=response),
        ):
            return scan.osv_scan(self.target)

    def jobs(self, findings):
        scan.write_csv(self.root / "findings.csv", findings, scan.Finding)
        overview = projects_overview.build_projects_overview(
            dev_root=self.root, security_dir=self.root
        )
        return remediate.plan_update_all(overview)["jobs"]

    def test_osv_alias_unites_grype_matches_and_survives_rescan(self):
        make_repo(self.repo, {"package.json": "{}", "bun.lock": ""})
        primary = self.grype(("bun.lock",)) + self.grype(("bun.lock",), vid="CVE-1")
        findings = scan.merge_findings(primary, self.osv("bun.lock", aliases=["CVE-1"]))
        self.assertEqual([f.vuln for f in findings], ["CVE-1"])
        (job,) = self.jobs(findings)
        (fix,) = job["fixes"]
        self.assertEqual((fix["severity"], fix["fix"]), ("high", "1.0.1"))
        commit = {
            "name": "app",
            "repo": str(self.repo),
            "commit": "abc",
            "fixes": [fix],
        }
        (event,) = autopilot.verify_fixes(
            [commit], b"target,package,vuln\napp,dep,GHSA-1\n", {"app"}
        )
        self.assertTrue(event["key"].startswith("verify-open:"))

    def test_only_cargos_workspace_lockfile_counts(self):
        write(
            self.repo,
            {
                "Cargo.toml": '[workspace]\nmembers = ["crates/*"]\nexclude = ["crates/skip"]\n',
                "Cargo.lock": "",
                **{
                    f"crates/{name}/{file}": content
                    for name in ("app", "skip")
                    for file, content in {
                        "Cargo.toml": f'[package]\nname = "{name}"\nversion = "1.0.0"\n',
                        "src/lib.rs": "",
                        "Cargo.lock": "",
                    }.items()
                },
            },
        )
        member = "crates/app/Cargo.lock"
        excluded = "crates/skip/Cargo.lock"

        def locate(cmd, **kwargs):
            self.assertEqual(
                cmd[:4], ["cargo", "locate-project", "--workspace", "--frozen"]
            )
            manifest = Path(cmd[cmd.index("--manifest-path") + 1])
            workspace = (
                self.repo / "Cargo.toml" if manifest.parent.name == "app" else manifest
            )
            return subprocess.CompletedProcess(cmd, 0, str(workspace) + "\n")

        self.enterContext(mock.patch.object(scan.subprocess, "run", side_effect=locate))
        self.assertEqual(self.grype((member,)), [])
        self.assertEqual(self.osv(member), [])
        self.assertEqual(self.target.error, "")
        (finding,) = self.grype((member, "Cargo.lock", excluded))
        self.assertCountEqual(finding.locations(), ["Cargo.lock", excluded])

    def test_workspace_lookup_failure_keeps_the_finding(self):
        write(self.repo, {"crate/Cargo.toml": ""})
        with mock.patch.object(scan.subprocess, "run", side_effect=FileNotFoundError):
            (finding,) = self.osv("crate/Cargo.lock")
        self.assertEqual(finding.location, "crate/Cargo.lock")

    def test_one_advisory_plans_each_lockfile_once(self):
        make_repo(
            self.repo,
            {
                f"{d}/{file}": "{}"
                for d in ("a", "b", "c", "d")
                for file in ("package.json", "bun.lock")
            },
        )
        findings = scan.merge_findings(
            self.grype(("/a/bun.lock", "b/bun.lock"), ("b/bun.lock", "c/bun.lock")),
            self.osv("c/bun.lock", "d/bun.lock"),
        )
        jobs = self.jobs(findings)
        (row,) = rows(self.root / "findings.csv")
        self.assertEqual(
            list(row)[:13],
            "target package version vuln severity fixed_in epss url source kev malicious priority location".split(),
        )
        self.assertCountEqual(
            [Path(j["path"]).name for j in jobs for _ in j["fixes"]],
            ["a", "b", "c", "d"],
        )


class TestSeverityAndReleaseLine(TempCase):
    HEAD = "target,package,version,vuln,severity,fixed_in,kev,malicious,location\n"

    def overview(self, *findings: str, policy: str = "auto", live=None, **kw) -> dict:
        dev, sec = self.root / "Developer", self.root / "Security"
        sec.mkdir(exist_ok=True)
        repo = dev / "own/app"
        if not repo.exists():
            make_repo(repo, {"package.json": "{}", "bun.lock": ""})
        (sec / "findings.csv").write_text(
            self.HEAD + "".join(f"own/app,{f}\n" for f in findings)
        )
        config = self.root / "policy.json"
        config.write_text(json.dumps({"projects": {"own/app": policy}}))
        with mock.patch.object(
            projects_overview,
            "check_live_package_updates",
            return_value=(live or [], ""),
        ):
            return projects_overview.build_projects_overview(
                dev_root=dev,
                security_dir=sec,
                groups_config=self.root / "none.json",
                pins_path=self.root / "pins.json",
                policy_config=config,
                **kw,
            )

    def planned(self, *findings: str, **kw) -> list[str]:
        overview = self.overview(*findings, **kw)
        return [
            u for j in remediate.plan_update_all(overview)["jobs"] for u in j["updates"]
        ]

    def test_medium_and_low_fixes_are_planned_on_the_release_line_only(self) -> None:
        for finding, planned in (
            ("semver,7.8.5,GHSA-1,medium,7.8.6,,,", 1),
            ("semver,7.8.5,GHSA-1,low,7.9.0,,,", 1),
            ("css-what,6.2.2,GHSA-2,medium,8.1.0,,,", 0),
            ("linkedom,0.17.1,GHSA-3,medium,0.18.15,,,", 0),
            ("linkedom,0.18.1,GHSA-3,low,0.18.15,,,", 1),
            ("odd,abc,GHSA-4,medium,def,,,", 0),
            ("semver,7.8.5,GHSA-1,unknown,7.8.6,,,", 1),
            ("semver,7.8.5,GHSA-1,unknown,8.0.0,,,", 0),
            ("dep,0.1.0,GHSA-1,unknown,0.2.0,,,", 0),
            ("dep,0.1.0,GHSA-1,unknown,0.1.1,,,", 1),
            ("semver,7.8.5,GHSA-1,high,7.8.6,,,", 1),
        ):
            with self.subTest(finding=finding):
                self.assertEqual(len(self.planned(finding)), planned)

    def test_dropped_minor_fix_gives_no_decision_and_keeps_the_routine_update(self):
        routine = {"package": "css-what", "current": "6.2.2", "latest": "6.3.0"}
        overview = self.overview(
            "css-what,6.2.2,GHSA-2,medium,8.1.0,,,",
            live=[routine | {"kind": "routine", "ecosystem": "bun"}],
            check_updates=True,
        )
        kinds = [u["kind"] for u in overview["projects"][0]["updates"]]
        self.assertEqual(kinds, ["routine"])

    def test_fix_inside_a_binary_needs_an_owner_release_on_the_same_line(self) -> None:
        location = "node_modules/esbuild/bin/esbuild"
        finding = f"stdlib,1.26.1,GO-1,medium,1.26.6,,,{location}"
        for latest, planned in (("0.25.12", 1), ("0.28.2", 0), ("0.25.0", 0)):
            route = {"owner_installed": "0.25.0", "owner_target": latest}
            if latest == "0.25.0":
                route = {
                    "auto_updatable": False,
                    "blocked_reason": "waits for upstream: x",
                }
            with (
                self.subTest(latest=latest),
                mock.patch.object(
                    projects_overview, "embedded_fix_route", return_value=route
                ),
            ):
                self.assertEqual(
                    len(self.planned(finding, check_updates=True)), planned
                )

    def test_reporting_policies_do_not_list_minor_severities(self) -> None:
        overview = self.overview("semver,7.8.5,G,medium,7.8.6,,,", policy="watch")
        self.assertEqual(overview["projects"][0]["updates"], [])

    def test_unknown_kev_still_needs_action(self):
        overview = self.overview("semver,7.8.5,G,unknown,7.8.6,true,,")
        (job,) = remediate.plan_update_all(overview)["jobs"]
        self.assertTrue(job["fixes"][0]["kev"])
        watched = self.overview("semver,7.8.5,G,unknown,7.8.6,true,,", policy="watch")
        self.assertEqual(watched["projects"][0]["updates"][0]["route"], "report")

    def test_unknown_stays_out_of_reporting_projects(self):
        for policy in ("watch", "upstream", "ignore"):
            overview = self.overview("semver,7.8.5,G,unknown,7.8.6,,,", policy=policy)
            self.assertEqual(overview["projects"][0]["updates"], [])

    def test_worst_severity_of_a_package_wins(self) -> None:
        overview = self.overview(
            "semver,7.8.5,G1,low,7.8.7,,,", "semver,7.8.5,G2,high,7.8.6,,,"
        )
        (update,) = overview["projects"][0]["updates"]
        self.assertEqual((update["severity"], update["latest"]), ("high", "7.8.7"))
        self.assertNotIn("minor", update)

    def test_uv_and_go_commands_stay_on_the_line_of_the_target(self) -> None:
        plan = remediate._plan_project_update_command
        write(self.root, {"py/pyproject.toml": "", "go/go.mod": ""})
        targets = {"a": "2.1.1", "b": "0.4.2", "c": "odd"}
        uv, _ = plan(self.root / "py", [], ["a", "b", "c"], targets=targets)
        self.assertEqual(uv[2::1][1::2], ["a<3", "b<0.5", "c"])
        go, _ = plan(self.root / "go", [], ["a", "c"], targets=targets)
        self.assertEqual(go[2:], ["a@v2.1.1", "c@latest"])


class TestProjectDiscovery(TempCase):
    def test_nested_manifests_are_found_and_linked_worktrees_are_not(self) -> None:
        repo = make_repo(
            self.root / "own/agents",
            {
                "pi/package.json": "{}",
                "pi/pi-web/package.json": "{}",
                "pi/pi-web/package-lock.json": "{}",
                "pi/node_modules/x/package.json": "{}",
                "docs/readme.md": "",
            },
        )
        git(repo, "worktree", "add", "-q", "-b", "side", str(self.root / "own/side"))
        git(repo, "worktree", "add", "-q", "-b", "in", str(repo / "trees"))
        # A submodule checkout also has a `.git` file, and it stays a project.
        write(self.root, {"own/sub/.git": "gitdir: ../agents/.git/modules/sub\n"})

        names = [n for n, _, _ in projects_overview.discover_projects(self.root)]
        self.assertEqual(names, ["own/agents", "own/sub"])
        nested = [
            d.relative_to(repo).as_posix()
            for d in projects_overview._iter_subproject_dirs(repo)
        ]
        self.assertEqual(nested, ["pi", "pi/pi-web"])
        found = {"package": "p", "current": "1.0.0", "latest": "1.0.1"}
        with mock.patch.object(
            projects_overview, "_live_updates_in", lambda d: ([dict(found)], [])
        ):
            updates, _ = projects_overview.check_live_package_updates(repo)
        self.assertEqual(
            [u["location"] for u in updates],
            ["pi/package.json", "pi/pi-web/package.json"],
        )

    def test_declared_check_is_used_only_without_a_test_or_build(self) -> None:
        def check(scripts: dict, **extra) -> list[str]:
            text = json.dumps({"scripts": scripts, **extra})
            (self.root / "package.json").write_text(text)
            with mock.patch("projects_overview.shutil.which", return_value="/fake"):
                return projects_overview.detect_smoke_test_command(self.root, ["Bun"])

        declared = {"sjel": {"check": "typecheck"}}
        tsc = {"typecheck": "tsc --noEmit"}
        self.assertEqual(check(tsc), [])
        self.assertEqual(check(tsc, **declared), ["bun", "run", "typecheck"])
        self.assertEqual(
            check(tsc | {"test": "bun test"}, **declared), ["bun", "run", "test"]
        )
        self.assertEqual(check({}, **declared), [])  # names no script

    def test_declared_python_check(self) -> None:
        def check(text: str) -> list[str]:
            (self.root / "pyproject.toml").write_text(text)
            return projects_overview.detect_smoke_test_command(self.root, ["Python/uv"])

        declared = '[tool.sjel]\ncheck = ["uv", "run", "check.py"]\n'
        self.assertEqual(check(declared), ["uv", "run", "check.py"])
        for bad in ('[tool.sjel]\ncheck = "rm"\n', "[tool.sjel]\n", "not toml"):
            self.assertEqual(check(bad), [], bad)
        (self.root / "test_x.py").write_text("")
        self.assertIn("unittest", check(declared))


class CheckRunsTest(TempCase):
    """The check runs after each change, and without the change only to compare a failure."""

    def change(self, check: str, **patches: object) -> tuple[dict, int]:
        write(self.root, {"package.json": "{}", "package-lock.json": "old"})
        lock = self.root / "package-lock.json"
        with mock.patch.multiple(remediate, **patches) if patches else nullcontext():
            result = remediate._guarded_change(
                self.root,
                "npm",
                lambda: lock.write_text("new") and "",
                ["sh", "-c", f"echo x >> runs; {check}"],
                run_tests=True,
            )
        return result, len((self.root / "runs").read_text().split())

    def test_a_pass_needs_one_run(self) -> None:
        result, runs = self.change("true")
        self.assertTrue(result["test_passed"])
        self.assertEqual(runs, 1)

    def test_a_new_failure_is_rolled_back(self) -> None:
        result, runs = self.change("grep -q old package-lock.json")
        self.assertTrue(result["rolled_back"])
        self.assertEqual(runs, 2)
        self.assertEqual((self.root / "package-lock.json").read_text(), "old")

    def test_an_old_failure_keeps_the_change(self) -> None:
        result, runs = self.change("echo '(fail) old one'; false")
        self.assertTrue(result["test_passed"], result)
        self.assertFalse(result["rolled_back"])
        self.assertEqual(runs, 2)
        self.assertEqual((self.root / "package-lock.json").read_text(), "new")

    def test_a_failed_restore_does_not_excuse_the_change(self) -> None:
        result, runs = self.change(
            "echo '(fail) old one'; false", _reinstall=lambda *_: False
        )
        self.assertTrue(result["rolled_back"])
        self.assertEqual(runs, 1)


class GroupedFixesTest(TempCase):
    """Security fixes of one folder become one change, one check and one commit."""

    def run_job(self, check: str) -> tuple[list[dict], list[dict], Path]:
        files = {"package.json": "{}", "package-lock.json": "{}\n"}
        repo = make_repo(self.root / "Developer/demo", files)
        lock = repo / "package-lock.json"

        def pin(_dir: Path, package: str, plan: dict) -> str:
            with lock.open("a") as handle:
                handle.write(f"{package} {plan['to']}\n")
            return ""

        fixes = [
            {"project": "demo", "package": package, "owner_package": package}
            | {"current": "1.0.0", "fix": "1.0.1", "vuln": vuln, "severity": "high"}
            for package, vuln in (
                ("alpha", "CVE-1"),
                ("bad", "CVE-2"),
                ("gamma", "CVE-3"),
            )
        ]
        job = {
            "path": str(repo),
            "packages": [],
            "targets": {},
            "fixes": fixes,
            "updates": [],
        }
        runs = self.root / "runs"
        command = ["sh", "-c", f"echo x >> '{runs}'; {check}"]
        events: list[dict] = []
        commits: list[dict] = []

        def plan(_dir: Path, _package: str, fix: str) -> dict:
            return {"strategy": "override", "eco": "npm", "from": "1.0.0", "to": fix}

        with (
            mock.patch.multiple(
                remediate,
                plan_security_pin=plan,
                _apply_security_pin=pin,
                detect_smoke_test_command=lambda *_: command,
                _is_allowlisted_project_dir=lambda *_: True,
                BACKUP_ROOT=self.root / "backups",
            ),
            mock.patch.multiple(
                autopilot,
                detect_smoke_test_command=lambda *_: command,
                remediate_project_update=lambda path, **_: {
                    "status": "unchanged",
                    "path": path,
                },
            ),
        ):
            autopilot._run_auto_job(
                job, repo, "demo", "", repo, True, self.root / "log", events, commits
            )
        self.runs = len(runs.read_text().split())
        return events, commits, repo

    def test_one_check_and_one_commit(self) -> None:
        events, commits, repo = self.run_job("true")
        self.assertEqual(self.runs, 1)
        self.assertEqual(len(commits), 1)
        self.assertEqual(
            [f["vuln"] for f in commits[0]["fixes"]], ["CVE-1", "CVE-2", "CVE-3"]
        )
        self.assertEqual(
            git(repo, "log", "-1", "--format=%s").strip(),
            "deps: force alpha 1.0.1, bad 1.0.1, gamma 1.0.1 (CVE-1, CVE-2, CVE-3)",
        )
        body = git(repo, "log", "-1", "--format=%b")
        self.assertEqual(body.count("- demo: "), 3)
        self.assertEqual(len(events), 1)

    def test_a_bad_fix_does_not_block_the_others(self) -> None:
        events, commits, repo = self.run_job("! grep -q bad package-lock.json")
        self.assertEqual(
            [c["fixes"][0]["package"] for c in commits], ["alpha", "gamma"]
        )
        self.assertEqual(
            (repo / "package-lock.json").read_text(), "{}\nalpha 1.0.1\ngamma 1.0.1\n"
        )
        failed = [e["title"] for e in events if e["severity"] == "action"]
        self.assertEqual(
            failed, ["demo: forcing bad 1.0.1 broke the smoke test, rolled back"]
        )
        self.assertEqual(git(repo, "status", "--porcelain"), "")


class PlaywrightTest(TempCase):
    @unittest.skipUnless(shutil.which("node"), "needs node")
    def test_an_update_gets_its_browser_before_the_check(self) -> None:
        cli = "node_modules/playwright-core/cli.js"
        browser = (
            "require('fs').writeFileSync('browser', process.argv.slice(2).join(' '))"
        )
        write(self.root, {"package.json": "{}", "package-lock.json": "{}"})
        (self.root / cli).parent.mkdir(parents=True)
        (self.root / cli).write_text(browser)
        lock = self.root / "package-lock.json"
        # The check needs the browser only after the update.
        check = [
            "sh",
            "-c",
            "grep -q new package-lock.json && test -f browser || ! grep -q new package-lock.json",
        ]
        result = remediate._guarded_change(
            self.root,
            "npm",
            lambda: lock.write_text('{"new": 1}') and "",
            check,
            run_tests=True,
        )
        self.assertTrue(result["test_passed"], result)
        self.assertEqual((self.root / "browser").read_text(), "install chromium")


class AckTest(TempCase):
    def test_one_event_or_all_events_become_seen(self) -> None:
        state_path = self.root / "state.json"
        event = {"severity": "action", "title": "t", "detail": "", "project": ""}
        old = {**event, "key": "a", "time": "2026-01-01T08:00:00"}
        state_path.write_text(
            json.dumps({"events": [old, {**old, "key": "b"}], "acked": ""})
        )

        load_state = autopilot.load_state

        def ack(*args: str) -> dict[str, bool]:
            argv = ["autopilot.py", "ack", "--out", str(self.root), *args]
            with (
                mock.patch.object(autopilot, "STATE_PATH", state_path),
                mock.patch.object(
                    autopilot, "load_state", lambda: load_state(state_path)
                ),
                mock.patch.object(sys, "argv", argv),
                mock.patch("builtins.print"),
            ):
                autopilot.main()
            payload = json.loads((self.root / "autopilot.json").read_text())
            self.assertEqual(
                payload["unseen"], sum(not e["seen"] for e in payload["events"])
            )
            return {e["key"]: e["seen"] for e in payload["events"]}

        self.assertEqual(
            ack("--key", "a", "--time", old["time"]), {"a": True, "b": False}
        )
        # The same event reported again later is new again.
        state = json.loads(state_path.read_text())
        state["events"][0]["time"] = "2999-01-01T08:00:00"
        state_path.write_text(json.dumps(state))
        self.assertEqual(
            ack("--key", "b", "--time", old["time"]), {"a": False, "b": True}
        )
        state = json.loads(state_path.read_text())
        state["events"][0]["time"] = "2026-01-01T08:00:00"
        state_path.write_text(json.dumps(state))
        self.assertEqual(ack(), {"a": True, "b": True})
        for args in (["--key", "a"], ["--time", "x"], ["--key", "", "--time", "x"]):
            with self.assertRaises(SystemExit), mock.patch("sys.stderr"):
                ack(*args)

    def test_state_edits_do_not_overlap(self) -> None:
        state_path = self.root / "state.json"
        load_state = autopilot.load_state

        def add(number: int) -> None:
            with autopilot.edit_state() as state:
                seen = state.setdefault("numbers", [])
                time.sleep(0.005)
                seen.append(number)

        with (
            mock.patch.object(autopilot, "STATE_PATH", state_path),
            mock.patch.object(autopilot, "load_state", lambda: load_state(state_path)),
            ThreadPoolExecutor(8) as pool,
        ):
            list(pool.map(add, range(16)))
        numbers = json.loads(state_path.read_text())["numbers"]
        self.assertEqual(sorted(numbers), list(range(16)))
