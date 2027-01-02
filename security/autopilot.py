#!/usr/bin/env python3
"""Daily package autopilot: update my own projects, watch the others, notify on change.

Each project follows its update policy (`projects_overview.load_update_policy`):

- auto: apply security fixes and minor updates (`update-all --max-risk review`), then force
  security fixes that the declared ranges block (`remediate.py security-pin`). Every change is
  gated by the project's smoke test and committed (manifest and lockfiles only).
  In my own repositories with an `origin`, the commits go to DEPS_BRANCH in Sjel's worktree, and
  only that branch is pushed. A repository without a completed scan is not changed.
  Routine Cargo and Go releases younger than COOLDOWN_DAYS are held back. A rescan checks each fix.
- watch (clients): never change. Report new advisories, available fixes, open Dependabot
  alerts, and lockfile changes that someone else pushed.
- upstream (forks): never change. Report new upstream commits.
- ignore: nothing.

It also upgrades safe global tools (Homebrew formulae, uv tools, global npm packages) and
flags pinned Node, Python and Go versions that are end-of-life or close to it.

Results go to `autopilot.json` in the security dashboard folder, for Sjel for Mac. A macOS
notification reports only new events that need a decision.

Usage:
  uv run autopilot.py run [--dry-run] [--skip-scan] [--offline] [--scheduled]
  uv run autopilot.py status
  uv run autopilot.py ack                              # mark all events as seen
  uv run autopilot.py notice --scope SCOPE < LIST      # notices of another job, such as shell/auto-push
  uv run autopilot.py undo --repo PATH --commit SHA    # revert an autopilot commit, snooze it
  uv run autopilot.py prepare --key KEY               # let the agent prepare one manual fix
  uv run autopilot.py land --key KEY                  # bring a prepared fix into the checkout
  uv run autopilot.py discard --key KEY               # drop a prepared fix, snooze its version

Security fixes that no rule can apply go to an agent on its own branch (`prepare.py`).
"""

from __future__ import annotations

import argparse
import contextlib
import csv
import datetime as dt
import fcntl
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
import uuid
from pathlib import Path
from typing import Any
from collections.abc import Iterable, Iterator

from projects_overview import (
    _parse_semver,
    DEFAULT_PINS_PATH,
    build_projects_overview,
    classify_semver_bump,
    detect_ecosystems,
    detect_smoke_test_command,
    GUEST_BRANCH,
    GUEST_GROUPS,
    is_update_pinned,
    load_update_pins,
    MINOR_SEVERITIES,
    worktree_check_setup,
)
import github_alerts
import prepare
from triage import load_decision_memory, match_decision_rule
from report import (
    counted,
    failure_reason,
    publish_decisions,
    publish_json,
    read_json,
    report_lock,
    scan_gap,
)
from report_paths import DASHBOARD_LINK, DEFAULT_SECURITY_DIR, DEFAULT_VAULT, notes_for
from remediate import (
    DEFAULT_LOG_PATH,
    dependency_hashes,
    _append_log,
    changed_packages,
    install_locked,
    locked_versions,
    manage_update_pin,
    remediate_security_pin,
    remediate_security_pins,
    _LOCKFILE_NAMES,
    _reinstall,
    _restore_backups,
    _run_smoke_test,
    plan_update_all,
    remediate_project_update,
)

HOME = Path.home()
HERE = Path(__file__).resolve().parent
STATE_DIR = HOME / ".local/state/sjel/security"
STATE_PATH = STATE_DIR / "autopilot-state.json"
LOCK_PATH = STATE_DIR / "autopilot.lock"
# Present only while a run applies changes. Sjel reads it to show the current step.
PROGRESS_PATH = STATE_DIR / "autopilot-progress.json"
EOL_CACHE = HOME / ".cache/sjel-security"
EVENT_DAYS = 30
EOL_WARN_DAYS = 90
SEVERITY_ORDER = ("urgent", "action", "info")


def _now() -> str:
    return dt.datetime.now().isoformat(timespec="seconds")


def _git(
    repo: Path | str, *args: str, timeout: int = 60
) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["git", "-C", str(repo), *args],
        capture_output=True,
        text=True,
        timeout=timeout,
        stdin=subprocess.DEVNULL,
        # launchd runs this, so nobody can answer a question of Git or SSH.
        env={
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_SSH_COMMAND": "ssh -o BatchMode=yes -o ConnectTimeout=10",
        }
        | dict(os.environ),
    )


def event(
    key: str, kind: str, severity: str, title: str, detail: str = "", project: str = ""
) -> dict[str, Any]:
    return {
        "key": key,
        "kind": kind,
        "severity": severity,
        "title": title,
        "detail": detail,
        "project": project,
    }


# --- auto: my projects --------------------------------------------------------------------


def _repo_root(path: str) -> Path | None:
    res = _git(path, "rev-parse", "--show-toplevel")
    return Path(res.stdout.strip()) if res.returncode == 0 else None


def _changed_files(result: dict[str, Any]) -> list[str]:
    return [
        b["original"]
        for b in result.get("backups", [])
        if Path(b["backup"]).is_file()
        and Path(b["original"]).read_bytes() != Path(b["backup"]).read_bytes()
    ]


def commit_update(
    repo: Path, files: list[str], title: str, lines: list[str]
) -> tuple[bool, str]:
    """Commit only the given manifest and lockfiles. Hooks run. `run_push` pushes later.

    The body lists one `- project: package old → new (…)` line per update; `undo` reads it.
    """
    rel = [str(Path(f).resolve().relative_to(repo.resolve())) for f in files]
    add = _git(repo, "add", "--", *rel)
    if add.returncode != 0:
        return False, add.stderr.strip()
    body = "\n".join(f"- {line}" for line in lines)
    message = (
        f"{title}\n\n{AUTOPILOT_MARK} after the smoke test passed.\n{body}".strip()
    )
    res = _git(repo, "commit", "-m", message, "--", *rel, timeout=300)
    if res.returncode != 0:
        _git(repo, "reset", "-q", "--", *rel)
        out = (res.stderr or res.stdout).strip().splitlines()
        return False, out[-1] if out else "commit failed"
    return True, _git(repo, "rev-parse", "--short", "HEAD").stdout.strip()


AUTOPILOT_MARK = "Applied by Sjel autopilot"


GUEST_WORKTREE_DIR = STATE_DIR / "guest-worktrees"
# Updates of my own repositories. The only branch that Sjel pushes (`push_deps_branch`). Sjel merges it
# only for a repository with a `merge` policy (`run_merge`).
DEPS_BRANCH = prepare.BRANCH_PREFIX + "deps"


def _project_name(repo: Path) -> str:
    """The path relative to ~/Developer, else the full path."""
    return str(repo).replace(str(HOME) + "/Developer/", "")


def _is_dirty(repo: Path) -> bool:
    """Uncommitted or untracked files. False if Git cannot tell; the job checks again."""
    # Without optional locks, so this read never blocks a Git command of yours.
    status = _git(repo, "--no-optional-locks", "status", "--porcelain")
    return status.returncode == 0 and bool(status.stdout.strip())


def _has_origin(repo: Path) -> bool:
    return _git(repo, "remote", "get-url", "origin").returncode == 0


def _uses_deps_branch(repo: Path) -> bool:
    """Updates of my own repository go to DEPS_BRANCH, except in a clean checkout without an `origin`."""
    return _has_origin(repo) or _is_dirty(repo)


def _deps_start(repo: Path) -> str:
    """Commit that DEPS_BRANCH starts from: the pushed default branch, else HEAD.

    A start from HEAD would publish my unpushed commits together with the updates.
    """
    remote = [f"refs/remotes/origin/{name}" for name in ("HEAD", "main", "master")]
    for ref in [*remote, "HEAD"]:
        found = _git(repo, "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}")
        if found.returncode == 0:
            return found.stdout.strip()
    return ""


def _fetch_origin(repo: Path) -> None:
    """Refresh the remote branches. Without a network, the last known state is used."""
    try:
        _git(repo, "fetch", "--quiet", "--prune", "origin", timeout=120)
    except subprocess.TimeoutExpired:
        pass


def push_deps_branch(repo: Path) -> dict | None:
    """Push DEPS_BRANCH to `origin`, never by force. Returns an event if it does not get through.

    Refuses if the branch holds an unpushed commit that the autopilot did not make.
    """
    ref = f"refs/heads/{DEPS_BRANCH}"
    tip = _git(repo, "rev-parse", "--verify", "--quiet", ref).stdout.strip()
    if not tip or not _has_origin(repo):
        return None
    name = _project_name(repo)

    def fail(why: str) -> dict:
        return event(
            f"auto-push:{name}:{tip[:12]}",
            "auto",
            "action",
            f"{name}: {DEPS_BRANCH} is not pushed",
            why,
            name,
        )

    new = _git(
        repo, "log", "-z", "--no-merges", "--format=%h %B", ref, "--not", "--remotes"
    )
    if new.returncode != 0:
        return fail("Git cannot list the new commits.")
    foreign = [
        sha
        for sha, _, message in (
            entry.partition(" ") for entry in new.stdout.split("\0") if entry
        )
        if AUTOPILOT_MARK not in message and not message.startswith('Revert "deps: ')
    ]
    if foreign:
        return fail(
            f"It contains {counted(len(foreign), 'commit')} that the autopilot did not make "
            f"({', '.join(foreign[:3])}). Push your own branch first, or delete {DEPS_BRANCH}."
        )
    remote = f"refs/remotes/origin/{DEPS_BRANCH}"
    if _git(repo, "rev-parse", "--verify", "--quiet", remote).stdout.strip() == tip:
        return None
    if not _git(repo, "rev-list", "-1", ref, "--not", "--remotes").stdout.strip():
        # Everything is on GitHub already, for example after a merge.
        return None
    try:
        push = _git(
            repo,
            "push",
            "--quiet",
            "--set-upstream",
            "origin",
            f"{ref}:{ref}",
            timeout=300,
        )
    except subprocess.TimeoutExpired:
        return fail("The push timed out. The next run tries again.")
    if push.returncode != 0:
        return fail(failure_reason(push.stderr.strip() or "git push failed"))
    return None


def _own_auto_repos(overview: dict[str, Any]) -> list[Path]:
    """Roots of the `auto` repositories that do not commit on a guest branch."""
    return sorted(
        {
            root
            for p in overview.get("projects", [])
            if p.get("policy") == "auto" and not p.get("commit_branch")
            if (root := _repo_root(p["path"]))
        }
    )


def run_push(overview: dict[str, Any], *, apply: bool, offline: bool) -> list[dict]:
    """Push DEPS_BRANCH of each own `auto` repository."""
    if not apply or offline:
        return []
    return [ev for repo in _own_auto_repos(overview) if (ev := push_deps_branch(repo))]


def _deps_ahead(repo: Path, *bases: str) -> tuple[str, int]:
    """(tip of DEPS_BRANCH, number of its commits that no commit in `bases` has)."""
    ref = f"refs/heads/{DEPS_BRANCH}"
    tip = _git(repo, "rev-parse", "--verify", "--quiet", ref).stdout.strip()
    if not tip:
        return "", 0
    ahead = _git(repo, "rev-list", "--count", ref, "--not", *bases).stdout.strip()
    return tip, int(ahead) if ahead.isdigit() else 0


def deps_branch_event(repo: Path, why: str = "") -> dict | None:
    """Tell the owner about commits on DEPS_BRANCH that are not merged, here or on `origin`.

    `why` is the reason that `run_merge` did not merge them.
    """
    tip, ahead = _deps_ahead(repo, "HEAD", _deps_start(repo))
    if not ahead:
        return None
    name = _project_name(repo)
    slug = _github_slug(repo)
    return event(
        f"auto-branch:{name}:{tip[:12]}" + (f":{why[:60]}" if why else ""),
        "auto",
        "action",
        f"{name}: {counted(ahead, 'commit')} on {DEPS_BRANCH} to review",
        (
            f"Not merged: {why}"
            if why
            else "The project check passed. "
            + (
                f"Review it: https://github.com/{slug}/compare/{DEPS_BRANCH}?expand=1 ."
                if slug
                else "Sjel does not merge it."
            )
        )
        + " This entry goes away after the branch is merged or deleted.",
        name,
    )


def guest_checkout(
    repo: Path, branch: str, name: str, kind: str, worktrees: Path | None = None
) -> tuple[Path | None, dict | None]:
    """Checkout where the autopilot may commit to `branch`, or an event that says why it cannot.

    No branch, or `branch` checked out in `repo`: `repo` itself. Otherwise Sjel's own worktree
    of `repo`, which keeps its installed dependencies between runs. The first run creates
    `branch` from HEAD. When HEAD already contains `branch` (you merged it), the branch moves up
    to HEAD, so new updates start from your current code. DEPS_BRANCH uses `_deps_start` in place
    of HEAD, and starts again after you delete it on `origin`. Call `release_guest_checkout` after.
    """
    if not branch or _git(repo, "branch", "--show-current").stdout.strip() == branch:
        return repo, None
    wt = (worktrees or GUEST_WORKTREE_DIR) / re.sub(
        r"[^A-Za-z0-9._-]+", "-", name
    ).strip("-")
    head = (
        _deps_start(repo)
        if branch == DEPS_BRANCH
        else _git(repo, "rev-parse", "HEAD").stdout.strip()
    )

    def fail(why: str) -> tuple[None, dict]:
        return None, event(
            f"{kind}-guest:{name}:{why[:60]}",
            kind,
            "action",
            f"{name}: updates wait, {branch} is not ready",
            why,
            name,
        )

    if not head:
        return fail("The repository has no commit yet.")
    if not (wt / ".git").exists():
        _git(repo, "worktree", "prune")
        wt.parent.mkdir(parents=True, exist_ok=True)
        add = _git(repo, "worktree", "add", "--detach", str(wt), head, timeout=300)
        if add.returncode != 0:
            return fail(add.stderr.strip()[-300:] or "git worktree add failed")
    status = _git(wt, "status", "--porcelain")
    if status.returncode or status.stdout.strip():
        return fail(
            f"Sjel's worktree {wt} has uncommitted changes. Check them, then remove the worktree "
            f"with `git -C {repo} worktree remove --force {wt}`."
        )
    if branch == DEPS_BRANCH:
        track = _git(
            repo, "for-each-ref", "--format=%(upstream:track)", f"refs/heads/{branch}"
        )
        if track.stdout.strip() == "[gone]":
            _git(repo, "branch", "-q", "-D", branch)
    has_branch = (
        _git(
            repo, "rev-parse", "--verify", "--quiet", f"refs/heads/{branch}"
        ).returncode
        == 0
    )
    switch = (
        _git(wt, "checkout", "-q", branch)
        if has_branch
        else _git(wt, "checkout", "-q", "-b", branch, head)
    )
    if switch.returncode != 0:
        return fail(switch.stderr.strip()[-300:] or f"git checkout {branch} failed")
    if _git(wt, "merge-base", "--is-ancestor", "HEAD", head).returncode == 0:
        _git(wt, "merge", "--ff-only", "-q", head)
    return wt, None


def release_guest_checkout(repo: Path, work: Path) -> None:
    """Detach Sjel's worktree, so you can check out the branch yourself between runs."""
    if work != repo:
        _git(work, "checkout", "-q", "--detach")


GUEST_WORKTREE_MAX_AGE_DAYS = 7
# Below this, the worktrees lose their installed packages and builds. The next job installs them again.
LOW_SPACE_BYTES = 40e9
_PRUNE_BRANCH_PREFIXES = (prepare.BRANCH_PREFIX, "sjel/")


def _worktree_gitdir(wt: Path) -> Path | None:
    """Return the linked worktree's `.git/worktrees/<name>` path, or None if not a linked worktree."""
    dot_git = wt / ".git"
    if not dot_git.is_file():
        return None
    try:
        text = dot_git.read_text(encoding="utf-8").strip()
    except OSError:
        return None
    if not text.startswith("gitdir:"):
        return None
    raw = text.removeprefix("gitdir:").strip()
    if not raw:
        return None
    gitdir = Path(raw)
    if not gitdir.is_absolute():
        gitdir = (wt / gitdir).resolve()
    return gitdir if gitdir.parent.name == "worktrees" else None


def _has_unmerged_autopilot_branches(repo: Path) -> bool:
    """True if any autopilot/*, sjel/*, or guest branch has commits not merged into repo HEAD."""
    refs = _git(
        repo,
        "for-each-ref",
        "--format=%(refname:short)",
        *[f"refs/heads/{prefix}*" for prefix in _PRUNE_BRANCH_PREFIXES],
        f"refs/heads/{GUEST_BRANCH}",
    )
    if refs.returncode != 0:
        return True  # fail safe: cannot inspect branches
    for branch in (line.strip() for line in refs.stdout.splitlines() if line.strip()):
        ahead = _git(repo, "rev-list", "--count", f"HEAD..refs/heads/{branch}")
        if ahead.returncode != 0:
            return True
        if ahead.stdout.strip().isdigit() and int(ahead.stdout.strip()) > 0:
            return True
    return False


def _worktree_last_touched(wt: Path, gitdir: Path) -> float:
    mtimes: list[float] = []
    for candidate in (wt, gitdir / "HEAD", gitdir / "index"):
        try:
            mtimes.append(candidate.stat().st_mtime)
        except OSError:
            continue
    return max(mtimes) if mtimes else 0.0


def prune_guest_worktrees(
    *,
    apply: bool = True,
    worktree_dir: Path | None = None,
    max_age_days: int = GUEST_WORKTREE_MAX_AGE_DAYS,
    now: float | None = None,
) -> list[dict[str, Any]]:
    """Remove stale clean guest worktrees whose autopilot/sjel branches are merged or absent.

    Reports a worktree without a source repository, but does not remove it.

    When disk space is low, it also deletes the files that Git ignores in every clean worktree.

    Never touches a worktree with uncommitted/untracked changes, and never removes one with unmerged commits on any
    `autopilot/*`, `sjel/*`, or guest branch (or on the worktree's own HEAD).
    """
    root = worktree_dir or GUEST_WORKTREE_DIR
    if not root.is_dir():
        return []
    low_space = shutil.disk_usage(root).free < LOW_SPACE_BYTES
    now_ts = time.time() if now is None else now
    cutoff_seconds = max_age_days * 86400
    events: list[dict[str, Any]] = []

    for wt in sorted(root.iterdir(), key=lambda p: p.name.lower()):
        if not wt.is_dir() or wt.is_symlink():
            continue
        gitdir = _worktree_gitdir(wt)
        if gitdir is None:
            continue
        common_git = gitdir.parent.parent
        source_repo = common_git.parent if common_git.name == ".git" else common_git
        repo_alive = (
            gitdir.is_dir()
            and common_git.is_dir()
            and (common_git / "HEAD").is_file()
            and source_repo.is_dir()
        )
        if not repo_alive:
            # Git cannot show uncommitted work here, and the repository may only have moved.
            reason = (
                f"Source repository {source_repo} is gone or moved. "
                f"Check {wt} for changes, then move it to the Trash."
            )
            events.append(
                event(
                    f"prune-worktree:{wt.name}",
                    "autopilot",
                    "info",
                    f"Guest worktree {wt.name} has no source repository",
                    reason,
                )
            )
            continue

        # Never remove a worktree with uncommitted or untracked changes.
        status = _git(wt, "status", "--porcelain")
        if status.returncode != 0 or status.stdout.strip():
            continue
        if low_space and apply:
            _git(wt, "clean", "-ffdXq")

        # Never remove a worktree whose checked-out commit is not in the source repo's HEAD.
        wt_head = _git(wt, "rev-parse", "--verify", "--quiet", "HEAD").stdout.strip()
        if (
            not wt_head
            or _git(
                source_repo, "merge-base", "--is-ancestor", wt_head, "HEAD"
            ).returncode
            != 0
        ):
            continue

        # Never remove while any autopilot/*, sjel/*, or guest branch has unmerged commits.
        if _has_unmerged_autopilot_branches(source_repo):
            continue

        # Keep recently used worktrees so their warm dependencies survive consecutive runs.
        age_seconds = now_ts - _worktree_last_touched(wt, gitdir)
        if age_seconds < cutoff_seconds:
            continue

        age_days = int(age_seconds // 86400)
        reason = f"Clean worktree for {source_repo}, merged into HEAD, untouched for {age_days} days."
        if apply:
            _git(source_repo, "worktree", "remove", "--force", str(wt))
            if wt.exists():
                shutil.rmtree(wt, ignore_errors=True)
            _git(source_repo, "worktree", "prune")
        events.append(
            event(
                f"prune-worktree:{wt.name}",
                "autopilot",
                "info",
                f"{'Removed' if apply else 'Would remove'} stale guest worktree {wt.name}",
                reason,
            )
        )
    return events


def _settle(r: dict[str, Any], name: str, what: str) -> dict | None:
    """Event for an update the autopilot does not keep. Unattended runs keep only verified changes."""
    status = r.get("status")
    if status == "test_failed":
        _restore_backups(r.get("backups", []))
        _reinstall(Path(r["path"]), r.get("ecosystem", ""))
        if r.get(
            "id"
        ):  # History must not offer a rollback for a change that is already gone
            _append_log(
                {
                    "id": uuid.uuid4().hex[:12],
                    "action": "rollback",
                    "reverted_id": r["id"],
                    "path": r.get("path", ""),
                    "timestamp": _now(),
                    "summary": f"Autopilot restored {Path(r.get('path', '')).name}: its smoke test already fails",
                }
            )
        return event(
            f"auto-untested:{name}",
            "auto",
            "action",
            f"{name}: skipped, its smoke test already fails",
            f"`{r.get('smoke_test_command')}` fails without the update. Fix it so the autopilot can verify updates.",
            name,
        )
    if status == "rolled_back":
        return event(
            f"auto-rollback:{name}:{what}",
            "auto",
            "action",
            f"{name}: {what} broke the smoke test, rolled back",
            failure_reason(str(r.get("test_output", ""))),
            name,
        )
    return None


def _commit_event(
    repo: Path,
    r: dict[str, Any],
    name: str,
    title: str,
    lines: list[str],
    fixes: list[dict],
    branch: str = "",
) -> tuple[dict, dict | None]:
    """Commit a verified update. `branch` marks a commit in Sjel's worktree of that branch."""
    if (
        not r.get("test_passed")
        or not r.get("checked_files")
        or dependency_hashes(r["backups"]) != r["checked_files"]
    ):
        return event(
            f"auto-unverified:{name}:{title}",
            "auto",
            "action",
            f"{name}: not committed",
            "No passing check for the current files. Review the checkout before continuing.",
            name,
        ), None
    files = _changed_files(r)
    ok, info = commit_update(repo, files, title, lines)
    if not ok:
        return event(
            f"auto-nocommit:{name}:{title}",
            "auto",
            "action",
            f"{name}: changed, but the commit failed",
            info,
            name,
        ), None
    ev = event(
        f"auto-commit:{info}",
        "auto",
        "info",
        f"{name}: {title.removeprefix('deps: ')} ({info})",
        "\n".join(lines),
        name,
    )
    ev.update(
        {
            "repo": str(repo),
            "commit": info,
            "check": r["smoke_test_command"],
            "branch": branch,
            "known_failures": r.get("known_failures", 0),
            "files": [Path(f).name for f in files],
        }
    )
    return ev, {
        "repo": str(repo),
        "commit": info,
        "name": name,
        "fixes": fixes,
        "branch": branch,
    }


def run_auto(
    overview: dict[str, Any],
    *,
    apply: bool,
    offline: bool = False,
    log_path: Path = DEFAULT_LOG_PATH,
) -> tuple[list[dict], list[dict]]:
    """Update `auto` projects: in-range updates first, then security fixes the ranges block.

    Returns events and the commits made, each with the security fixes it should contain.
    """
    auto = {
        "projects": [
            p for p in overview.get("projects", []) if p.get("policy") == "auto"
        ]
    }
    # By repository root: a manifest can be in a folder that is no project of its own.
    commit_branch = {
        root: p["commit_branch"]
        for p in auto["projects"]
        if p.get("commit_branch") and (root := _repo_root(p["path"]))
    }
    if apply and not offline:
        for root in _own_auto_repos(overview):
            if _has_origin(root):
                _fetch_origin(root)
    ready = {"projects": [p for p in auto["projects"] if not p.get("scan_gap")]}
    plan = plan_update_all(ready, max_risk="review")
    events: list[dict] = []
    commits: list[dict] = []
    for job in plan["jobs"]:
        name = job["path"].replace(str(HOME) + "/Developer/", "")
        main_repo = _repo_root(job["path"])
        if main_repo is None:
            continue
        branch = commit_branch.get(main_repo, "")
        worktree = name
        if not branch and _uses_deps_branch(main_repo):
            # One worktree serves all jobs of the repository.
            branch, worktree = DEPS_BRANCH, _project_name(main_repo)
        repo, ev = (
            guest_checkout(main_repo, branch, worktree, "auto")
            if apply
            else (main_repo, None)
        )
        if repo is None:
            events.append(ev)
            continue
        try:
            _run_auto_job(
                {
                    **job,
                    "path": str(
                        repo
                        / Path(job["path"]).resolve().relative_to(main_repo.resolve())
                    ),
                },
                repo,
                name,
                branch
                if repo != main_repo or (branch == DEPS_BRANCH and not apply)
                else "",
                main_repo,
                apply,
                log_path,
                events,
                commits,
            )
        finally:
            release_guest_checkout(main_repo, repo)
    own: dict[Path, str] = {}
    for p in auto["projects"]:
        if not p.get("commit_branch") and (root := _repo_root(p["path"])):
            own[root] = own.get(root, "") or p.get("merge_wait", "")
    events += [
        ev for root, why in sorted(own.items()) if (ev := deps_branch_event(root, why))
    ]
    return events, commits


def _copy_check_input(source: Path, destination: Path, name: str) -> None:
    """Refresh one ignored file without following links or overwriting tracked files."""
    path = Path(name)
    if (
        path.is_absolute()
        or ".." in path.parts
        or any(part.lower() == ".git" for part in path.parts)
    ):
        raise ValueError
    for root in (source, destination):
        file = root / path
        if (
            file.resolve() != file
            or _git(root, "check-ignore", "-q", "--", name).returncode
        ):
            raise ValueError
    src, dest = source / path, destination / path
    if not src.is_file():
        raise ValueError
    dest.parent.mkdir(parents=True, exist_ok=True)
    # Replace instead of truncating an existing file that could have other hard links.
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        staged = Path(tmp) / "input"
        shutil.copyfile(src, staged)
        staged.chmod(0o600)
        staged.replace(dest)


def _setup_worktree_check(repo: Path, work: Path, folder: Path) -> str:
    """Prepare a separate worktree before the baseline or merge check."""
    try:
        source = repo / folder.relative_to(work)
        copies, command = worktree_check_setup(_project_name(source))
        if not copies and not command:
            return ""
        if (
            work.resolve() == repo.resolve()
            or folder.resolve() != folder
            or source.resolve() != source
            or not work.is_relative_to(GUEST_WORKTREE_DIR)
        ):
            return "Invalid worktree path."
        # The same worktree name can result from different repository paths.
        common = ("rev-parse", "--path-format=absolute", "--git-common-dir")
        git_dir = _git(repo, *common).stdout.strip()
        if not git_dir or _git(work, *common).stdout.strip() != git_dir:
            return "The worktree belongs to another repository."
        head = _git(work, "rev-parse", "HEAD").stdout.strip()
        if not head:
            return "Cannot verify the worktree commit."
        for name in copies:
            _copy_check_input(source, folder, name)
        if command:
            result = subprocess.run(
                command,
                cwd=folder,
                timeout=600,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            if result.returncode:
                return f"The setup command exited with status {result.returncode}."
        status = _git(work, "status", "--porcelain")
        if (
            status.returncode
            or status.stdout
            or _git(work, "rev-parse", "HEAD").stdout.strip() != head
        ):
            return "Setup must leave HEAD and the worktree clean."
    except (OSError, ValueError, subprocess.SubprocessError):
        return "Check the owner policy, ignored input files and setup command."
    return ""


# --- merge: DEPS_BRANCH into my local branch, only with a `merge` policy ------------------


def _check_changed(repo: Path, work: Path, base: str) -> str:
    """Run the project check of each folder that HEAD changes against `base`.

    Returns "" if all pass, else the reason. A change that no check covers is a reason too.
    """
    diff = _git(work, "diff", "--name-only", "-z", base, "HEAD")
    if diff.returncode != 0:
        return "Git cannot compare the branches."
    folders = set()
    for name in filter(None, diff.stdout.split("\0")):
        if Path(name).name not in _LOCKFILE_NAMES:
            return f"no project check covers {name}."
        folders.add((work / name).parent)
    for folder in sorted(folders):
        where = folder.relative_to(work).as_posix()
        cmd = detect_smoke_test_command(folder, detect_ecosystems(folder))
        if not cmd:
            return f"{where} has no project check."
        if why := install_locked(folder):
            return f"the packages of {where} do not install: {failure_reason(why, 200)}"
        if why := _setup_worktree_check(repo, work, folder):
            return f"project setup failed in {where}: {why}"
        if not _run_smoke_test(cmd, folder)[0]:
            return f"the project check fails in {where} (`{' '.join(cmd)}`)."
    if _is_dirty(work):
        return "the project check changed files."
    return ""


def merge_deps_branch(repo: Path, target: str) -> tuple[str, Path | None]:
    """Merge DEPS_BRANCH into the local branch `target`. Returns (reason it waits, worktree).

    All work happens in Sjel's worktree: it merges a moved `target` there, detached, and runs
    the checks on the result. The checkout only gets a fast-forward to that checked commit, so
    a conflict or a failed check never touches it. Nothing is pushed.
    """

    def blocked() -> str:
        if _git(repo, "branch", "--show-current").stdout.strip() != target:
            return f"the checkout is not on {target}."
        status = _git(repo, "--no-optional-locks", "status", "--porcelain")
        if status.returncode or status.stdout.strip():
            return "the checkout has uncommitted changes."
        return ""

    if why := blocked():
        return why, None
    base = _git(repo, "rev-parse", "HEAD").stdout.strip()
    work, ev = guest_checkout(repo, DEPS_BRANCH, _project_name(repo), "auto")
    if work is None:
        return ev["detail"], None
    try:
        _git(work, "checkout", "-q", "--detach")
        if _git(work, "merge-base", "--is-ancestor", base, "HEAD").returncode != 0:
            message = f"Merge {target} into {DEPS_BRANCH}"
            merge = _git(work, "merge", "-q", "-m", message, base, timeout=300)
            if merge.returncode != 0:
                _git(work, "merge", "--abort")
                return f"{DEPS_BRANCH} has a conflict with {target}.", None
        if why := _check_changed(repo, work, base):
            return why, None
        checked = _git(work, "rev-parse", "HEAD").stdout.strip()
        if (
            _git(work, "checkout", "-q", DEPS_BRANCH).returncode
            or _git(work, "merge", "-q", "--ff-only", checked).returncode
        ):
            return f"{DEPS_BRANCH} changed during the check.", None
        # The check can take minutes. You may have used the checkout since.
        if why := blocked():
            return why, None
        if _git(repo, "rev-parse", "HEAD").stdout.strip() != base:
            return f"{target} moved during the check.", None
        done = _git(repo, "merge", "-q", "--ff-only", checked, timeout=300)
        if done.returncode != 0:
            return done.stderr.strip()[-300:] or "git merge failed.", None
        return "", work
    finally:
        release_guest_checkout(repo, work)


def run_merge(
    overview: dict[str, Any], *, apply: bool
) -> tuple[list[dict], dict[str, str]]:
    """Merge waiting DEPS_BRANCH commits where the `merge` policy names a branch.

    Runs before the updates, so they start from the merged code. Returns the events, and
    {worktree: checkout} for the merged repositories. A merge that waits leaves its reason in
    the project's `merge_wait`, for `deps_branch_event`.
    """
    events: list[dict] = []
    moved: dict[str, str] = {}
    for p in overview.get("projects", []) if apply else []:
        target = p.get("merge_into", "")
        if not target or p.get("policy") != "auto" or p.get("commit_branch"):
            continue
        repo = _repo_root(p["path"])
        if repo is None:
            continue
        tip, ahead = _deps_ahead(repo, f"refs/heads/{target}")
        if not ahead:
            continue
        if p.get("scan_gap"):
            p["merge_wait"] = "the scan of the repository is incomplete."
            continue
        try:
            why, work = merge_deps_branch(repo, target)
        except subprocess.TimeoutExpired:
            why, work = "a Git command timed out.", None
        if work is None:
            p["merge_wait"] = why
            continue
        moved[str(work)] = str(repo)
        events.append(
            event(
                f"auto-merged:{p['name']}:{tip[:12]}",
                "auto",
                "info",
                f"{p['name']}: {counted(ahead, 'commit')} of {DEPS_BRANCH} merged into {target}",
                "The project check passed. Nothing was pushed.",
                p["name"],
            )
        )
    return events, moved


def _run_auto_job(
    job: dict[str, Any],
    repo: Path,
    name: str,
    branch: str,
    checkout: Path,
    apply: bool,
    log_path: Path,
    events: list[dict],
    commits: list[dict],
) -> None:
    """One run_auto job in `repo`. `branch` is set when `repo` is Sjel's worktree of that branch.

    In a dry run no worktree exists: `branch` then only names where the update would go.
    """
    status = _git(repo, "status", "--porcelain")
    if (status.returncode or status.stdout.strip()) and (apply or not branch):
        events.append(
            event(
                f"auto-dirty:{name}:{','.join(job['packages'])}",
                "auto",
                "info",
                f"{name}: {counted(len(job['packages']), 'update')} wait",
                "The checkout is not clean or Git could not check it. Sjel will retry on the next run.",
                name,
            )
        )
        return
    directory = Path(job["path"])
    if not directory.is_dir():
        events.append(
            event(
                f"auto-uncommitted:{name}",
                "auto",
                "info",
                f"{name}: {counted(len(job['packages']), 'update')} wait",
                f"The folder is not committed or not pushed yet, so {branch} does not contain it.",
                name,
            )
        )
        return
    if not detect_smoke_test_command(directory, detect_ecosystems(directory)):
        events.append(
            event(
                f"auto-no-check:{name}",
                "auto",
                "action",
                f"{name}: no project check",
                "Add a `test` or `build` script, or declare the check "
                "(security/README.md, Project check).",
                name,
            )
        )
        return
    if not apply:
        events.append(
            event(
                f"auto-plan:{name}",
                "auto",
                "info",
                f"{name}: would update {', '.join(job['packages'])}"
                + (f" on {branch}" if branch else ""),
                "",
                name,
            )
        )
        return

    # Sjel's guest worktrees live outside ~/Developer. remediate allows only paths in dev_root.
    dev_root = GUEST_WORKTREE_DIR if branch else None
    if branch and (why := install_locked(directory)):
        events.append(
            event(
                f"auto-install:{name}",
                "auto",
                "action",
                f"{name}: updates wait, the packages do not install on {branch}",
                failure_reason(why),
                name,
            )
        )
        return
    if branch and (why := _setup_worktree_check(checkout, repo, directory)):
        events.append(
            event(
                f"auto-setup:{name}",
                "auto",
                "action",
                f"{name}: project setup failed on {branch}",
                why,
                name,
            )
        )
        return
    # Step 1: everything the declared ranges allow.
    try:
        r = remediate_project_update(
            job["path"],
            packages=job["packages"],
            targets=job["targets"],
            run_tests=True,
            apply=True,
            log_path=log_path,
            dev_root=dev_root,
            ecosystem=job.get("ecosystem", ""),
            versions=job.get("versions"),
        )
    except Exception as exc:
        events.append(
            event(
                f"auto-failed:{name}:{exc}"[:200],
                "auto",
                "action",
                f"{name}: update failed",
                failure_reason(str(exc)),
                name,
            )
        )
        return
    if (ev := _settle(r, name, "the update")) is not None:
        events.append(ev)
        return
    # The plan names what the update should raise. The commit names only what it raised.
    raised = changed_packages(r["backups"]) if r.get("status") == "updated" else None
    packages = [p for p in job["packages"] if raised is None or p in raised]
    if r.get("status") == "updated" and not packages:
        _restore_backups(r["backups"])
        _reinstall(directory, r.get("ecosystem", ""))
    elif r.get("status") == "updated":
        ev, commit = _commit_event(
            repo,
            r,
            name,
            f"deps: update {', '.join(packages)}",
            [
                line
                for line, owner in zip(job["updates"], job["owners"], strict=True)
                if owner in packages
            ],
            [fix for fix in job["fixes"] if fix["owner_package"] in packages],
            branch=branch,
        )
        events.append(ev)
        if not commit:
            return
        commits.append(commit)

    # Step 2: security fixes outside the ranges. Sort out what cannot be forced first.
    forced: list[dict] = []
    rules = load_decision_memory()
    for fix in job["fixes"]:
        pkg, version = fix["package"], fix["fix"]
        if not version or version == "remove":
            continue
        accepted = match_decision_rule({**fix, "target": fix["project"]}, rules)
        # A non-urgent fix that cannot be forced is a note, not a decision.
        level = (
            "info"
            if not fix.get("kev") and fix.get("severity") in MINOR_SEVERITIES
            else "action"
        )
        if fix["owner_package"] in job["targets"] and fix["owner_package"] != pkg:
            continue  # step 1 raised the package that ships the binary
        if fix["owner_package"] != pkg:
            if accepted:
                continue
            events.append(
                event(
                    f"auto-manual:{name}:{pkg}:{version}",
                    "auto",
                    level,
                    f"{name}: {pkg} {version} ships inside {fix['owner_package']}",
                    f"Fixes {fix['vuln']}. Only a newer {fix['owner_package']} release can bring it; check its changelog.",
                    name,
                )
            )
            continue
        try:
            preview = remediate_security_pin(
                job["path"], package=pkg, fix=version, dev_root=dev_root
            )
        except ValueError as exc:
            if accepted:
                continue
            events.append(
                event(
                    f"auto-manual:{name}:{pkg}:{version}",
                    "auto",
                    level,
                    f"{name}: {pkg} {version} needs a manual fix",
                    f"Fixes {fix['vuln']}. {exc}",
                    name,
                )
            )
            continue
        if preview.get("status") != "satisfied":
            forced.append(fix)

    def force(group: list[dict]) -> tuple[bool, list[dict]]:
        """Force the fixes as one change. Returns if they are settled, and the events."""
        what = ", ".join(
            dict.fromkeys(f"{fix['package']} {fix['fix']}" for fix in group)
        )
        try:
            r = remediate_security_pins(
                job["path"],
                fixes=[(fix["package"], fix["fix"]) for fix in group],
                run_tests=True,
                apply=True,
                log_path=log_path,
                dev_root=dev_root,
            )
        except Exception as exc:
            return False, [
                event(
                    f"auto-pinfail:{name}:{what.replace(' ', ':')}",
                    "auto",
                    "action",
                    f"{name}: forcing {what} failed",
                    failure_reason(str(exc)),
                    name,
                )
            ]
        if (ev := _settle(r, name, f"forcing {what}")) is not None:
            # Without a readable check, a smaller group cannot be judged either.
            return r.get("status") == "test_failed", [ev]
        if r.get("status") != "updated":
            return True, []
        vulns = ", ".join(dict.fromkeys(fix["vuln"] for fix in group))
        title = f"deps: force {what} ({vulns})"
        ev, commit = _commit_event(
            repo,
            r,
            name,
            title if len(title) <= 100 else f"deps: force {len(group)} security fixes",
            [
                f"{fix['project']}: {fix['package']} {fix.get('current', '')} → {fix['fix']} (security, {fix['vuln']})"
                for fix in group
            ],
            group,
            branch=branch,
        )
        if commit:
            commits.append(commit)
        return True, [ev]

    # One check and one commit for all fixes. Only if that fails, find the bad one alone.
    if len(forced) > 1:
        settled, group_events = force(forced)
        if settled:
            events.extend(group_events)
            return
    for fix in forced:
        events.extend(force([fix])[1])


# --- release cooldown ---------------------------------------------------------------------

COOLDOWN_DAYS = 1
_RELEASE_TIMES = EOL_CACHE / "release-times.json"
_USER_AGENT = "sjel-autopilot (local dependency checker)"


def _go_escape(module: str) -> str:
    return re.sub(r"[A-Z]", lambda m: "!" + m.group(0).lower(), module)


def release_time(
    ecosystem: str, package: str, version: str, *, offline: bool
) -> str | None:
    """Publish time of a release on crates.io, the Go proxy, npm or PyPI, cached forever (it never changes)."""
    try:
        cache = json.loads(_RELEASE_TIMES.read_text())
    except (OSError, ValueError):
        cache = {}
    key = f"{ecosystem}:{package}@{version}"
    if key in cache or offline:
        return cache.get(key)
    if ecosystem == "cargo":
        url, field = (
            f"https://crates.io/api/v1/crates/{package}/{version}",
            ("version", "created_at"),
        )
    elif ecosystem == "go":
        url, field = (
            f"https://proxy.golang.org/{_go_escape(package)}/@v/v{version}.info",
            ("Time",),
        )
    elif ecosystem == "npm":
        url, field = (
            f"https://registry.npmjs.org/{urllib.parse.quote(package, safe='@')}",
            ("time", version),
        )
    elif ecosystem == "pypi":
        url, field = (
            f"https://pypi.org/pypi/{package}/{version}/json",
            ("urls", 0, "upload_time_iso_8601"),
        )
    else:
        return None
    try:
        req = urllib.request.Request(url, headers={"User-Agent": _USER_AGENT})
        with urllib.request.urlopen(req, timeout=15) as resp:
            data = json.loads(resp.read())
        for f in field:
            data = data[f]
    except (OSError, ValueError, KeyError, IndexError, TypeError):
        return None
    cache[key] = str(data)
    _RELEASE_TIMES.parent.mkdir(parents=True, exist_ok=True)
    _RELEASE_TIMES.write_text(json.dumps(cache))
    return str(data)


def apply_cooldown(
    overview: dict[str, Any], *, offline: bool, now: dt.datetime | None = None
) -> list[dict]:
    """Hold back routine Cargo and Go updates published less than COOLDOWN_DAYS ago.

    npm, Bun and uv enforce this themselves (`min-release-age`, `minimumReleaseAge`,
    `exclude-newer`); Cargo and Go have no such setting. A release with an unknown publish time
    is held back too. Security fixes are never held back.
    """
    now = now or dt.datetime.now(dt.timezone.utc)
    held: list[str] = []
    for p in overview.get("projects", []):
        if p.get("policy") != "auto":
            continue
        for u in p.get("updates", []):
            if (
                u.get("kind") == "security"
                or u.get("ecosystem") not in ("cargo", "go")
                or u.get("snoozed")
            ):
                continue
            published = release_time(
                u["ecosystem"], u["package"], u["latest"], offline=offline
            )
            age = None
            if published:
                try:
                    age = now - dt.datetime.fromisoformat(
                        published.replace("Z", "+00:00")
                    )
                except ValueError:
                    age = None
            if age is None or age < dt.timedelta(days=COOLDOWN_DAYS):
                u["snoozed"] = True
                held.append(
                    f"{p['name']}: {u['package']} {u['latest']}"
                    + (f" ({age.days} d old)" if age else " (publish date unknown)")
                )
    if not held:
        return []
    return [
        event(
            "cooldown:" + ";".join(sorted(held))[:300],
            "auto",
            "info",
            f"{counted(len(held), 'new release')} held back for {COOLDOWN_DAYS} days",
            "\n".join(held),
        )
    ]


# --- verify fixes by rescan ---------------------------------------------------------------


def run_scan(cmd: list[str], timeout: int) -> None:
    result = _run(cmd, timeout=timeout)
    if result.returncode:
        # The scanner's last error line says why. Without it the event names only a status code.
        reason = next(
            (
                line.strip()
                for line in reversed((result.stderr or "").splitlines())
                if line.strip()
            ),
            "",
        )
        raise RuntimeError(
            f"Scanner exited with status {result.returncode}{': ' + reason[:300] if reason else ''}. No fixes verified."
        )


def rescan_fixes(scan: list[str], commits: list[dict], out_dir: Path) -> list[dict]:
    # The scan reads the checkout in ~/Developer, not Sjel's worktree of a guest branch.
    pending = [
        event(
            f"verify-branch:{c['commit']}:{f['vuln']}",
            "auto",
            "info",
            f"{c['name']}: {f['vuln']} fixed on {c['branch']}, check passed",
            f"The rescan verifies it after you merge {c['branch']}.",
            c["name"],
        )
        for c in commits
        if c.get("branch")
        for f in c["fixes"]
        if f.get("vuln")
    ]
    commits = [c for c in commits if not c.get("branch")]
    if not commits:
        return pending
    return pending + _rescan_main(scan, commits, out_dir)


def _rescan_main(scan: list[str], commits: list[dict], out_dir: Path) -> list[dict]:
    summary = out_dir / "scan.json"
    previous = read_json(summary).get("generation")
    targets = [a for c in commits for a in ("--target", c["repo"])]
    run_scan(scan + ["--only", "repos", *targets], timeout=1800)
    report = read_json(summary)
    if not report.get("generation") or report["generation"] == previous:
        raise RuntimeError("The rescan produced no new report. No fixes verified.")
    findings = out_dir / "findings.csv"
    data = findings.read_bytes()
    if hashlib.sha256(data).hexdigest() != report.get("findings_sha256"):
        raise RuntimeError("The findings do not match the rescan. No fixes verified.")
    return verify_fixes(commits, data, set(report["checked_repos"]))


def verify_fixes(
    commits: list[dict], data: bytes, checked_repos: set[str]
) -> list[dict]:
    """After the rescan: did each committed security fix remove its advisory?"""
    import io

    rows = csv.DictReader(io.StringIO(data.decode("utf-8"), newline=""), strict=True)
    if not {"target", "package", "vuln"}.issubset(rows.fieldnames or []):
        raise ValueError("Missing finding columns. No fixes verified.")
    open_vulns = set()
    for row in rows:
        key = (row["target"], row["package"], row["vuln"])
        if None in row or not all(key):
            raise ValueError("Malformed finding. No fixes verified.")
        open_vulns.add(key)
        for alias in row.get("aliases", "").split():
            open_vulns.add((row["target"], row["package"], alias))
    events = []
    for c in commits:
        repo_name = (
            str(Path(c["repo"]).relative_to(HOME / "Developer"))
            if (HOME / "Developer") in Path(c["repo"]).parents
            else Path(c["repo"]).name
        )
        for f in c["fixes"]:
            if not f.get("vuln"):
                continue
            if repo_name not in checked_repos:
                events.append(
                    event(
                        f"verify-incomplete:{c['commit']}:{f['vuln']}",
                        "auto",
                        "action",
                        f"{c['name']}: {f['vuln']} not verified",
                        "Run a complete repository scan.",
                        c["name"],
                    )
                )
            elif any(
                (repo_name, f["package"], vid) in open_vulns
                for vid in [f["vuln"], *f.get("aliases", "").split()]
            ):
                events.append(
                    event(
                        f"verify-open:{c['commit']}:{f['vuln']}",
                        "auto",
                        "action",
                        f"{c['name']}: {f['vuln']} still open after {c['commit']}",
                        f"The rescan still finds {f['package']}. Check which copy remains (npm ls / bun pm ls).",
                        c["name"],
                    )
                )
            else:
                events.append(
                    event(
                        f"verify-fixed:{c['commit']}:{f['vuln']}",
                        "auto",
                        "info",
                        f"{c['name']}: {f['vuln']} fixed (verified by rescan)",
                        f["package"],
                        c["name"],
                    )
                )
    return events


# --- watch: client projects ---------------------------------------------------------------


def _github_slug(repo: Path, remote: str = "origin") -> str:
    url = _git(repo, "remote", "get-url", remote).stdout.strip()
    m = re.search(r"github\.com[:/]([^/\s]+/[^/\s]+?)(?:\.git)?/?$", url)
    return m.group(1) if m else ""


def _upstream_lockfile_changes(repo: Path, offline: bool) -> tuple[str, list[str]]:
    """Return (upstream sha, lockfiles changed between HEAD and its upstream branch)."""
    if not offline:
        _git(repo, "fetch", "--quiet", timeout=120)
    up = _git(repo, "rev-parse", "--verify", "-q", "@{u}")
    if up.returncode != 0:
        return "", []
    names = _git(repo, "diff", "--name-only", "HEAD...@{u}").stdout.split()
    return up.stdout.strip(), [n for n in names if Path(n).name in _LOCKFILE_NAMES]


def dependabot_alerts(slug: str) -> list[dict[str, str]] | None:
    gh = shutil.which("gh")
    if not gh or not slug:
        return None
    res = subprocess.run(
        [
            gh,
            "api",
            "--paginate",
            f"repos/{slug}/dependabot/alerts?state=open&per_page=100",
            "--jq",
            ".[] | [.security_advisory.ghsa_id, .dependency.package.name, .security_advisory.severity, .security_advisory.cve_id] | @tsv",
        ],
        capture_output=True,
        text=True,
        timeout=60,
        stdin=subprocess.DEVNULL,
    )
    if res.returncode != 0:
        return None  # alerts disabled, no access, or offline
    rows = [
        line.split("\t") for line in res.stdout.splitlines() if line.count("\t") == 3
    ]
    return [
        {"ghsa": r[0], "package": r[1], "severity": r[2], "cve": r[3]} for r in rows
    ]


def _reports_like_watch(p: dict[str, Any]) -> bool:
    """Other people change these repositories, so report their advisories and alerts too."""
    return p.get("policy") == "watch" or (
        p.get("group") in GUEST_GROUPS and p.get("policy") != "ignore"
    )


def run_watch(
    overview: dict[str, Any], *, offline: bool, checked: set[str] | None = None
) -> list[dict]:
    """Advisories in projects that Sjel only reports on. A rule of the scan's decision memory hides them here too.

    `checked` receives the key prefixes with a complete answer. An older event under one of them is resolved.
    """
    events: list[dict] = []
    rules = load_decision_memory()
    checked = set() if checked is None else checked

    def is_settled(name: str, package: str, *advisories: str) -> bool:
        return any(
            match_decision_rule({"target": name, "package": package, "vuln": v}, rules)
            for v in advisories
            if v
        )

    for p in overview.get("projects", []):
        if not _reports_like_watch(p) or p.get("is_subproject"):
            continue
        name = p["name"]
        scanned = set()
        if p.get("policy") == "watch":
            checked.add(f"watch-vuln:{name}:")
        # An `auto` guest project gets its fixes and their events from run_auto.
        for u in p.get("updates", []) if p.get("policy") == "watch" else []:
            if u.get("kind") != "security" or u.get("snoozed"):
                continue
            scanned.add(u.get("vuln"))
            if is_settled(name, u["package"], u.get("vuln", "")):
                continue
            sev = "urgent" if u.get("severity") == "critical" else "action"
            fix = (
                f"fixed in {u['latest']}"
                if u.get("latest") not in ("", "remove")
                else "no fix, remove or replace"
            )
            events.append(
                event(
                    f"watch-vuln:{name}:{u['package']}:{u.get('vuln')}",
                    "watch",
                    sev,
                    f"{name}: {u['package']} {u.get('current')} has {u.get('severity', '').upper()} {u.get('vuln')}",
                    fix,
                    name,
                )
                | {"package": u["package"], "advisory": u.get("vuln", "")}
            )
        repo = Path(p["path"])
        up_sha, lockfiles = _upstream_lockfile_changes(repo, offline)
        if lockfiles:
            events.append(
                event(
                    f"watch-upstream:{name}:{up_sha}",
                    "watch",
                    "action",
                    f"{name}: dependencies changed upstream",
                    f"Someone pushed changes to {', '.join(lockfiles)}. Pull and review.",
                    name,
                )
            )
        if not offline:
            alerts = dependabot_alerts(_github_slug(repo))
            if alerts is not None:
                checked.add(f"watch-dependabot:{name}:")
            for a in alerts or []:
                # The scan already reports this advisory by its CVE number.
                if {a["cve"], a["ghsa"]} & (scanned - {""}) or is_settled(
                    name, a["package"], a["cve"], a["ghsa"]
                ):
                    continue
                events.append(
                    event(
                        f"watch-dependabot:{name}:{a['ghsa']}",
                        "watch",
                        "urgent" if a["severity"] == "critical" else "action",
                        f"{name}: Dependabot {a['severity']} alert for {a['package']}",
                        a["ghsa"],
                        name,
                    )
                    | {"package": a["package"], "advisory": a["cve"] or a["ghsa"]}
                )
    return events


# --- github: alerts and pull requests of my repositories ----------------------------------


def _pull_state(pull: dict) -> tuple[str, str]:
    """(severity, state) of a Dependabot pull request. The first reason that stops a merge wins."""
    here, checks = pull.get("here", {}).get("result", ""), pull["checks"]
    if pull["conflict"]:
        return "action", "conflicts with the default branch"
    if here == "failed":
        return "action", "fails the project check here"
    if checks in ("FAILURE", "ERROR"):
        return "action", "fails its checks on GitHub"
    if here == "covered":
        return "info", f"is already on {DEPS_BRANCH}"
    if here == "young":
        return "info", "waits for the release cooldown"
    if checks not in ("SUCCESS", ""):
        return "info", "still runs its checks on GitHub"
    if here == "passed" or checks:
        return "action", PULL_READY
    return "action", "has no check"


PULL_READY = "is ready to merge"


def _feature_events(repos: list[dict]) -> list[dict]:
    """Secrets and serious code findings that GitHub reports, and repositories with a feature turned off."""
    events = []
    for repo in repos:
        for s in repo["secrets"]:
            events.append(
                event(
                    f"github-secret:{repo['slug']}:{s['number']}",
                    "watch",
                    "urgent",
                    f"{repo['name']}: GitHub found a secret ({s['kind']})",
                    f"Revoke it where it was issued, then close the alert: {s['url']}",
                    repo["name"],
                )
            )
        rules: dict[str, list[dict]] = {}
        for c in repo["code"]:
            if c["severity"] in ("critical", "high"):
                rules.setdefault(c["rule"], []).append(c)
        for rule, found in rules.items():
            files = sorted({c["file"] for c in found})
            events.append(
                event(
                    f"github-code:{repo['slug']}:{rule}",
                    "watch",
                    "action",
                    f"{repo['name']}: {found[0]['text']} ({counted(len(found), 'place')})",
                    f"{', '.join(files[:3])}{' …' if files[3:] else ''}. {found[0]['url']}",
                    repo["name"],
                )
            )
    # A private repository counts only with a checkout here. An old one without it stays quiet.
    off = [
        f"{r['name']}: {', '.join(r['off'])}"
        for r in repos
        if r["off"] and (r["public"] or r["path"])
    ]
    if off:
        events.append(
            event(
                f"github-off:{hashlib.sha256(chr(10).join(off).encode()).hexdigest()[:12]}",
                "watch",
                "info",
                f"GitHub security features are off in {counted(len(off), 'repository', 'repositories')}",
                "\n".join(off)
                + "\nTurn them on in the settings of the repository, under Advanced Security.",
            )
        )
    return events


def run_verdicts(repos: list[dict], *, apply: bool) -> list[dict]:
    """Carry my verdicts to the alerts on GitHub, and say which ones changed."""
    events = []
    for repo, state, alerts in github_alerts.sync_verdicts(
        repos, load_decision_memory(), apply=apply
    ):
        numbers = "-".join(str(a["number"]) for a in alerts)
        done = "dismissed" if state == "dismissed" else "opened again"
        packages = ", ".join(sorted({a["package"] for a in alerts}))
        events.append(
            event(
                f"github-verdict:{repo['slug']}:{state}:{numbers}",
                "watch",
                "info",
                f"{repo['name']}: {counted(len(alerts), 'alert')} for {packages} {done if apply else 'would be ' + done} on GitHub",
                "Your verdict accepts them."
                if state == "dismissed"
                else "Your verdict ended.",
                repo["name"],
            )
        )
    return events


def _is_handled(repo: dict, alert: dict, updates: list[dict]) -> bool:
    """The scan or the autopilot deals with this alert, or the scan's rules do not ask about it."""
    if alert["handled"] in ("scan", "checkout"):
        return True
    # A minor finding in a checkout is not worth a decision, as in `build_projects_overview`.
    if repo["path"] and alert["severity"] in MINOR_SEVERITIES and not alert["urgent"]:
        return True
    return alert["handled"] == "autopilot" and any(
        u["package"] == alert["locked_name"]
        and u.get("kind") == "security"
        # `plan_update_all` leaves a new release line to me.
        and (u.get("snoozed") or u["route"] == "automatic" and u["risk"] != "breaking")
        for u in updates
    )


def run_github(
    repos: list[dict], overview: dict[str, Any], *, checked: set[str] | None = None
) -> list[dict]:
    """Report open alerts that neither the scan nor the autopilot handles, and Dependabot pull requests."""
    events: list[dict] = []
    checked = set() if checked is None else checked
    rules = load_decision_memory()
    projects = {p["name"]: p for p in overview.get("projects", [])}
    for repo in repos:
        name, project = repo["name"], projects.get(repo["name"], {})
        if project.get("policy") == "ignore":
            continue
        if repo["complete"]:
            checked.add(f"github-alert:{repo['slug']}:")
        seen: set[tuple[str, str]] = set()
        # run_watch reports the alerts of a watched project.
        for a in [] if project and _reports_like_watch(project) else repo["alerts"]:
            key = (a["package"], a["vuln"])
            if (
                a["state"] != "OPEN"
                or key in seen
                or _is_handled(repo, a, project.get("updates", []))
                or github_alerts.accepted(repo, a, rules)
            ):
                continue
            seen.add(key)
            # A minor alert without a fix asks for nothing yet. The fix gets its own key, so it counts as new.
            waits = not a["fix"] and a["severity"] in MINOR_SEVERITIES
            waits = waits and not a["urgent"]
            events.append(
                event(
                    f"github-alert:{repo['slug']}:{a['package']}:{a['vuln']}"
                    + (":waits" if waits else ""),
                    "watch",
                    "urgent" if a["urgent"] else "info" if waits else "action",
                    f"{name}: Dependabot {a['severity']} alert for {a['package']}",
                    f"{a['vuln']} in {a['manifest']}, "
                    + (f"fixed in {a['fix']}. " if a["fix"] else "no fix yet. ")
                    + f"https://github.com/{repo['slug']}/security/dependabot/{a['number']}",
                    name,
                )
                | {"package": a["package"], "advisory": a["vuln"]}
            )
        for pull in repo["pulls"]:
            severity, state = _pull_state(pull)
            here = pull.get("here", {})
            raised = [
                f"{package} {version}"
                for found in here.get("raised", {}).values()
                for package, version in found.items()
            ]
            passed = ["the project check here"] * (here.get("result") == "passed")
            passed += ["its checks on GitHub"] * (pull["checks"] == "SUCCESS")
            detail = [
                ", ".join(sorted(set(raised))),
                f"It passed {' and '.join(passed)}" if passed else "",
                here.get("why", "").rstrip("."),
            ]
            events.append(
                event(
                    f"github-pull:{repo['slug']}:{pull['number']}:{pull['head'][:12]}:{state}",
                    "watch",
                    severity,
                    f"{name}: Dependabot pull request {pull['number']} {state}",
                    ". ".join([*filter(None, detail), pull["url"]]),
                    name,
                )
                | (
                    {
                        "pull": {k: pull[k] for k in ("number", "head")}
                        | {"slug": repo["slug"]}
                    }
                    if state == PULL_READY
                    else {}
                )
            )
    if repos:
        checked |= {"github-off:", "github-secret:", "github-code:", "github-pull:"}
        # Also clears the notices of a repository that left the list, such as an archived one.
        if all(repo["complete"] for repo in repos):
            checked.add("github-alert:")
    return events + _feature_events(repos)


# --- pulls: Dependabot pull requests, checked here ----------------------------------------

PULL_CHECKS = STATE_DIR / "pull-checks.json"
_LOCK_REGISTRY = {
    "uv.lock": "pypi",
    "poetry.lock": "pypi",
    "bun.lock": "npm",
    "package-lock.json": "npm",
    "Cargo.lock": "cargo",
    "go.mod": "go",
    "go.sum": "go",
}


def _locked_at(repo: Path, commit: str, name: str) -> dict[str, set[str]]:
    """Locked versions in the lockfile `name` of a commit. Empty if it is missing or not readable."""
    blob = _git(repo, "show", f"{commit}:{name}")
    if blob.returncode != 0:
        return {}
    with tempfile.TemporaryDirectory() as folder:
        file = Path(folder) / Path(name).name
        file.write_text(blob.stdout, encoding="utf-8")
        return locked_versions(file) or {}


def _newest(versions: Iterable[str]) -> str:
    return max(versions, key=lambda v: _parse_semver(v) or (0, 0, 0), default="")


def _raised(repo: Path, base: str, head: str) -> dict[str, dict[str, str]] | None:
    """{lockfile: {package: new version}} of a pull request, or None if it changes any other kind of file."""
    diff = _git(repo, "diff", "--name-only", "-z", f"{base}...{head}")
    names = [n for n in diff.stdout.split("\0") if n]
    if (
        diff.returncode
        or not names
        or any(Path(n).name not in _LOCKFILE_NAMES for n in names)
    ):
        return None
    start = _git(repo, "merge-base", base, head).stdout.strip()
    raised = {}
    for name in names:
        before, after = _locked_at(repo, start, name), _locked_at(repo, head, name)
        new = {
            p: _newest(added)
            for p, versions in after.items()
            if (added := versions - before.get(p, set()))
        }
        if new:
            raised[name] = new
    return raised


def _is_covered(repo: Path, base: str, raised: dict[str, dict[str, str]]) -> bool:
    """DEPS_BRANCH already has each of these updates, or a newer one."""
    if not raised or not _deps_ahead(repo, base)[1]:
        return False
    for name, packages in raised.items():
        ours = _locked_at(repo, f"refs/heads/{DEPS_BRANCH}", name)
        for package, version in packages.items():
            have = _parse_semver(_newest(ours.get(package, ())))
            if not have or have < (_parse_semver(version) or (0, 0, 0)):
                return False
    return True


def _too_young(pull: dict, raised: dict[str, dict[str, str]]) -> str:
    """The first release that is younger than COOLDOWN_DAYS, or "". Sjel must not run its code yet."""
    limit = dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=COOLDOWN_DAYS)

    def is_old(stamp: str | None) -> bool:
        try:
            return (
                dt.datetime.fromisoformat((stamp or "").replace("Z", "+00:00")) <= limit
            )
        except ValueError:
            return False

    if is_old(pull["committed"]):
        return ""  # Each release is older than the commit that names it.
    for name, packages in raised.items():
        registry = _LOCK_REGISTRY.get(Path(name).name, "")
        for package, version in packages.items():
            plain = version.removeprefix("v")
            if not is_old(release_time(registry, package, plain, offline=False)):
                return f"{package} {version}"
    return "" if raised else "an unknown release"


def check_pull(repo: Path, pull: dict, last: dict) -> dict[str, Any]:
    """Run the project check on a Dependabot pull request, merged with the default branch.

    `result`: passed, failed, covered (DEPS_BRANCH has the update), young (release cooldown), or "" when Sjel
    cannot tell. All work happens in Sjel's worktree. `last` is the earlier answer for this pull request.
    """
    head, base = pull["head"], _deps_start(repo)
    if _git(repo, "cat-file", "-e", f"{head}^{{commit}}").returncode:
        _git(
            repo,
            "fetch",
            "--quiet",
            "origin",
            f"refs/pull/{pull['number']}/head",
            timeout=120,
        )
    if _git(repo, "cat-file", "-e", f"{head}^{{commit}}").returncode:
        return {"result": "", "why": "Git cannot fetch it."}
    raised = _raised(repo, base, head)
    if raised is None:
        return {"result": "", "why": "It changes more than dependency files."}
    answer = {"head": head, "base": base, "raised": raised, "why": ""}
    if _is_covered(repo, base, raised):
        why = f"GitHub closes it after you merge {DEPS_BRANCH}."
        return answer | {"result": "covered", "why": why}
    if young := _too_young(pull, raised):
        why = f"{young} is less than {COOLDOWN_DAYS * 24} hours old, or its age is unknown."
        return answer | {"result": "young", "why": why}
    if last.get("result") == "passed" and (last["head"], last["base"]) == (head, base):
        return last
    work, ev = guest_checkout(repo, DEPS_BRANCH, _project_name(repo), "auto")
    if work is None:
        return answer | {"result": "", "why": ev["detail"]}
    if work == repo:
        return answer | {"result": "", "why": f"{DEPS_BRANCH} is checked out."}
    try:
        if _git(work, "checkout", "-q", "--detach", head, timeout=300).returncode:
            return answer | {"result": "", "why": "Git cannot check it out."}
        merge = _git(
            work,
            "merge",
            "-q",
            "-m",
            "Check with the default branch",
            base,
            timeout=300,
        )
        if merge.returncode != 0:
            _git(work, "merge", "--abort")
            return answer | {"result": "failed", "why": "It has a conflict."}
        why = _check_changed(repo, work, base)
        return answer | {"result": "failed" if why else "passed", "why": why}
    finally:
        # Only Sjel uses this worktree. What a check wrote into tracked files must not block the next job.
        _git(work, "checkout", "-q", "--", ".")
        release_guest_checkout(repo, work)


def run_pulls(repos: list[dict], overview: dict[str, Any], *, apply: bool) -> None:
    """Check each Dependabot pull request of my `auto` repositories, and leave its updates to it.

    A pull request that passed, or that waits for the cooldown, replaces the autopilot's own update. After a
    failure the autopilot tries its own. The answer goes to `pull["here"]`.
    """
    own = set(_own_auto_repos(overview))
    last, answers = read_json(PULL_CHECKS), {}
    for repo in repos:
        root = _repo_root(repo["path"]) if repo["path"] and repo["pulls"] else None
        if root not in own:
            continue
        if apply:
            _fetch_origin(root)
        for pull in repo["pulls"]:
            key = f"{repo['slug']}#{pull['number']}"
            if apply:
                try:
                    pull["here"] = check_pull(root, pull, last.get(key, {}))
                except subprocess.TimeoutExpired:
                    pull["here"] = {"result": "", "why": "The check timed out."}
                answers[key] = pull["here"]
            elif last.get(key, {}).get("head") == pull["head"]:
                pull["here"] = last[key]
            here = pull.get("here", {})
            if here.get("result") in ("passed", "young"):
                _leave_to_pull(overview, root, here["raised"])
    if apply:
        PULL_CHECKS.parent.mkdir(parents=True, exist_ok=True)
        publish_json(PULL_CHECKS, answers)


def _leave_to_pull(
    overview: dict, root: Path, raised: dict[str, dict[str, str]]
) -> None:
    folders: dict[Path, dict[str, str]] = {}
    for name, packages in raised.items():
        folders.setdefault((root / name).parent.resolve(), {}).update(packages)
    for project in overview.get("projects", []):
        for u in project.get("updates", []):
            packages = folders.get(
                Path(u.get("owner_path") or project["path"]).resolve(), {}
            )
            offered = _parse_semver(
                packages.get(u.get("owner_package") or u["package"], "")
            )
            wanted = _parse_semver(str(u.get("owner_target") or u.get("latest", "")))
            if offered and wanted and offered >= wanted:
                u["snoozed"] = True


# --- upstream: forks ----------------------------------------------------------------------


def _upstream_branch(repo: Path) -> str:
    head = _git(
        repo, "symbolic-ref", "-q", "--short", "refs/remotes/upstream/HEAD"
    ).stdout.strip()
    if head:
        return head
    for b in ("upstream/main", "upstream/master"):
        if _git(repo, "rev-parse", "--verify", "-q", b).returncode == 0:
            return b
    return ""


def run_upstream(overview: dict[str, Any], *, offline: bool) -> list[dict]:
    events: list[dict] = []
    for p in overview.get("projects", []):
        is_fork = p.get("policy") == "upstream" or (
            p.get("group") == "Forks" and p.get("policy") != "ignore"
        )
        if not is_fork or p.get("is_subproject"):
            continue
        repo, name = Path(p["path"]), p["name"]
        if not _git(repo, "remote", "get-url", "upstream").stdout.strip():
            events.append(
                event(
                    f"fork-noupstream:{name}",
                    "upstream",
                    "info",
                    f"{name}: no `upstream` remote",
                    "Add it to watch the original project.",
                    name,
                )
            )
            continue
        if not offline:
            _git(repo, "fetch", "--quiet", "upstream", timeout=120)
        branch = _upstream_branch(repo)
        if not branch:
            continue
        behind = _git(repo, "rev-list", "--count", f"HEAD..{branch}").stdout.strip()
        if not behind or behind == "0":
            continue
        sha = _git(repo, "rev-parse", "--short", branch).stdout.strip()
        deps = _git(repo, "diff", "--name-only", f"HEAD...{branch}").stdout.split()
        dep_files = sorted(
            {Path(n).name for n in deps if Path(n).name in _LOCKFILE_NAMES}
        )
        detail = (
            f"Dependency files changed: {', '.join(dep_files)}." if dep_files else ""
        )
        events.append(
            event(
                f"fork-upstream:{name}:{sha}",
                "upstream",
                "action" if dep_files else "info",
                f"{name}: {counted(behind, 'new upstream commit')} on {branch}",
                detail,
                name,
            )
        )
    return events


# --- global tools -------------------------------------------------------------------------


def _run(cmd: list[str], timeout: int = 600) -> subprocess.CompletedProcess:
    return subprocess.run(
        cmd, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL
    )


def classify_brew_formulae(
    outdated: dict[str, Any], installed: dict[str, Any]
) -> dict[str, dict[str, Any]]:
    """Risk of each outdated formula. The one owner of this rule; Sjel for Mac reads it too.

    major bump → breaking; used by an installed formula → review; patch or minor → safe;
    anything else → review.
    """
    dependents: dict[str, list[str]] = {}
    for f in installed.get("formulae", []):
        for dep in f.get("dependencies", []):
            dependents.setdefault(dep, []).append(f["name"])
    plan: dict[str, dict[str, Any]] = {}
    for f in outdated.get("formulae", []):
        name = f["name"]
        current = (f.get("installed_versions") or [""])[-1]
        latest = f.get("current_version", "")
        used_by = sorted(dependents.get(name.split("/")[-1], []))
        bump = classify_semver_bump(current, latest)
        if bump == "major":
            risk, reason = (
                "breaking",
                "Major version jump — check CLI/library compatibility",
            )
        elif used_by:
            more = f" +{len(used_by) - 3}" if len(used_by) > 3 else ""
            risk, reason = (
                "review",
                f"Used by {counted(len(used_by), 'installed tool')}: {', '.join(used_by[:3])}{more}",
            )
        elif bump == "minor":
            risk, reason = "safe", "Minor update, no reverse dependents"
        elif bump == "patch":
            risk, reason = "safe", "Patch update, isolated CLI tool"
        else:
            risk, reason = "review", "Non-semver version change"
        plan[name] = {
            "current": current,
            "latest": latest,
            "bump": bump,
            "risk": risk,
            "reasons": [reason],
        }
    return plan


def safe_brew_formulae(
    outdated: dict[str, Any], installed: dict[str, Any], pins: list[dict]
) -> tuple[list[str], list[str]]:
    """Formulae the autopilot may upgrade (safe, not pinned or snoozed), and the rest for review."""
    safe: list[str] = []
    manual: list[str] = []
    pinned = {f["name"] for f in outdated.get("formulae", []) if f.get("pinned")}
    for name, c in classify_brew_formulae(outdated, installed).items():
        if name in pinned or is_update_pinned(
            pins, scope="brew", package=name, version=c["latest"]
        ):
            continue
        if c["risk"] == "safe":
            safe.append(name)
        else:
            manual.append(f"{name} {c['current']} → {c['latest']} ({c['reasons'][0]})")
    return safe, manual


_UV_OUTDATED_RE = re.compile(r"^(\S+) v(\S+) \[latest: (\S+)\]")


def run_global_tools(*, apply: bool) -> list[dict]:
    events: list[dict] = []
    upgraded: list[str] = []
    manual: list[str] = []
    pins = load_update_pins(DEFAULT_PINS_PATH)

    if brew := shutil.which("brew"):
        out = _run([brew, "outdated", "--json=v2", "--formula"])
        inst = _run([brew, "info", "--json=v2", "--installed"])
        if out.returncode == 0 and inst.returncode == 0:
            safe, brew_manual = safe_brew_formulae(
                json.loads(out.stdout), json.loads(inst.stdout), pins
            )
            manual += [f"brew {m}" for m in brew_manual]
            if safe and apply:
                res = _run([brew, "upgrade", "--formula", *safe], timeout=1800)
                if res.returncode == 0:
                    upgraded += [f"brew {s}" for s in safe]
                else:
                    events.append(
                        event(
                            f"tools-brew-failed:{_now()[:10]}",
                            "tools",
                            "action",
                            "Homebrew upgrade failed",
                            failure_reason(res.stderr),
                        )
                    )
            elif safe:
                upgraded += [f"brew {s}" for s in safe]

    if uv := shutil.which("uv"):
        for line in _run([uv, "tool", "list", "--outdated"]).stdout.splitlines():
            m = _UV_OUTDATED_RE.match(line)
            if not m:
                continue
            tool, current, latest = m.groups()
            if is_update_pinned(pins, scope="uv", package=tool, version=latest):
                continue
            if classify_semver_bump(current, latest) == "major":
                manual.append(f"uv tool {tool} {current} → {latest} (major)")
            elif not apply:
                upgraded.append(f"uv tool {tool} {current} → {latest}")
            else:
                res = _run([uv, "tool", "upgrade", tool])
                out = f"{res.stdout}\n{res.stderr}"
                if res.returncode != 0:
                    events.append(
                        event(
                            f"tools-uv-failed:{tool}:{_now()[:10]}",
                            "tools",
                            "action",
                            f"uv tool upgrade {tool} failed",
                            failure_reason(out),
                        )
                    )
                elif "nothing to upgrade" in out.lower():
                    if "pinned" in out.lower():
                        manual.append(
                            f"uv tool {tool} {current} → {latest} (pinned; reinstall with uv tool install {tool}@latest)"
                        )
                else:
                    upgraded.append(f"uv tool {tool} {current} → {latest}")

    if npm := shutil.which("npm"):
        raw = _run([npm, "outdated", "-g", "--json"]).stdout
        for pkg, info in (json.loads(raw) if raw.strip() else {}).items():
            current, latest = str(info.get("current", "")), str(info.get("latest", ""))
            if not current or not latest or current == latest:
                continue
            if classify_semver_bump(current, latest) == "major":
                manual.append(f"npm -g {pkg} {current} → {latest} (major)")
            elif not apply:
                upgraded.append(f"npm -g {pkg} {current} → {latest}")
            elif _run([npm, "install", "-g", f"{pkg}@{latest}"]).returncode == 0:
                upgraded.append(f"npm -g {pkg} {current} → {latest}")

    if upgraded:
        verb = "Upgraded" if apply else "Would upgrade"
        events.append(
            event(
                f"tools-upgraded:{_now()}",
                "tools",
                "info",
                f"{verb} {counted(len(upgraded), 'global tool')}",
                "\n".join(upgraded),
            )
        )
    if manual:
        key = "tools-manual:" + ";".join(sorted(manual))
        events.append(
            event(
                key[:300],
                "tools",
                "info",
                f"{counted(len(manual), 'global tool')} need review before upgrading",
                "\n".join(manual),
            )
        )
    return events


# --- toolchain end of life ----------------------------------------------------------------

EOL_PRODUCTS = {"node": "nodejs", "python": "python", "go": "go"}


def eol_releases(product: str, *, offline: bool) -> list[dict]:
    """Release cycles from endoflife.date, cached for 7 days. Sends only the product name."""
    cache = EOL_CACHE / f"eol-{product}.json"
    fresh = (
        cache.is_file()
        and (dt.datetime.now().timestamp() - cache.stat().st_mtime) < 7 * 86400
    )
    if not fresh and not offline:
        try:
            with urllib.request.urlopen(
                f"https://endoflife.date/api/v1/products/{product}", timeout=20
            ) as resp:
                data = json.loads(resp.read())
            cache.parent.mkdir(parents=True, exist_ok=True)
            publish_json(cache, data)
        except (OSError, ValueError):
            pass
    if not cache.is_file():
        return []
    try:
        return json.loads(cache.read_text()).get("result", {}).get("releases", [])
    except (OSError, ValueError):
        return []


def pinned_toolchains(project_dir: Path) -> list[tuple[str, str, str]]:
    """Return (tool, release cycle, source file) for pinned Node, Python and Go versions."""
    found: list[tuple[str, str, str]] = []

    def first_line(name: str) -> str:
        f = project_dir / name
        return (
            f.read_text(errors="ignore").strip().splitlines()[0].strip()
            if f.is_file() and f.stat().st_size
            else ""
        )

    for name in (".nvmrc", ".node-version"):
        v = first_line(name).lstrip("v")
        if m := re.match(r"(\d+)", v):
            found.append(("node", m.group(1), name))
            break
    else:
        pkg = project_dir / "package.json"
        if pkg.is_file():
            try:
                engines = (
                    json.loads(pkg.read_text(errors="ignore")).get("engines") or {}
                )
            except ValueError:
                engines = {}
            if m := re.search(r"(\d+)", str(engines.get("node", ""))):
                found.append(("node", m.group(1), "package.json engines"))
    if m := re.match(r"(\d+\.\d+)", first_line(".python-version")):
        found.append(("python", m.group(1), ".python-version"))
    else:
        pyproject = project_dir / "pyproject.toml"
        if pyproject.is_file() and (
            m := re.search(
                r'requires-python\s*=\s*"[^"\d]*(\d+\.\d+)',
                pyproject.read_text(errors="ignore"),
            )
        ):
            found.append(("python", m.group(1), "pyproject.toml requires-python"))
    gomod = project_dir / "go.mod"
    if gomod.is_file() and (
        m := re.search(r"^go (\d+\.\d+)", gomod.read_text(errors="ignore"), re.M)
    ):
        found.append(("go", m.group(1), "go.mod"))
    return found


def eol_status(
    releases: list[dict], cycle: str, today: dt.date
) -> tuple[str, str] | None:
    """Return (severity, text) if the cycle is end-of-life or ends within EOL_WARN_DAYS."""
    rel = next((r for r in releases if str(r.get("name")) == cycle), None)
    if not rel or not rel.get("eolFrom"):
        return None
    eol = dt.date.fromisoformat(str(rel["eolFrom"])[:10])
    if eol <= today:
        return "action", f"end of life since {eol}"
    if (eol - today).days <= EOL_WARN_DAYS:
        return "info", f"end of life on {eol}"
    return None


def project_eol(
    p: dict[str, Any], releases: dict[str, list[dict]], today: dt.date
) -> list[dict[str, str]]:
    """Pinned Node, Python and Go versions of one project that are end-of-life or end soon."""
    dirs = [Path(p["path"])]
    if not any(
        (dirs[0] / m).exists()
        for m in (
            "package.json",
            "pyproject.toml",
            "go.mod",
            ".python-version",
            ".nvmrc",
            ".node-version",
        )
    ):
        dirs = (
            [d for d in dirs[0].iterdir() if d.is_dir() and not d.name.startswith(".")]
            if dirs[0].is_dir()
            else []
        )
    rows = []
    for d in dirs:
        for tool, cycle, source in pinned_toolchains(d):
            status = eol_status(releases.get(tool, []), cycle, today)
            if status:
                where = (
                    d.relative_to(HOME / "Developer")
                    if (HOME / "Developer") in d.parents
                    else d.name
                )
                rows.append(
                    {
                        "where": str(where),
                        "tool": tool,
                        "cycle": cycle,
                        "level": status[0],
                        "status": status[1],
                        "source": source,
                    }
                )
    return rows


def run_toolchain_eol(
    overview: dict[str, Any], *, offline: bool, today: dt.date | None = None
) -> list[dict]:
    today = today or dt.date.today()
    releases = {
        tool: eol_releases(product, offline=offline)
        for tool, product in EOL_PRODUCTS.items()
    }
    events: list[dict] = []
    for p in overview.get("projects", []):
        if p.get("policy") == "ignore":
            continue
        for r in project_eol(p, releases, today):
            sev = r["level"] if p.get("policy") != "watch" else "action"
            events.append(
                event(
                    f"eol:{r['where']}:{r['tool']}:{r['cycle']}:{r['status']}",
                    "eol",
                    sev,
                    f"{r['where']}: {r['tool']} {r['cycle']} is {r['status']}",
                    f"Pinned in {r['source']}.",
                    p["name"],
                )
            )
    return events


# --- monthly client reports ---------------------------------------------------------------

CLIENT_REPORT_DIR = "Clients"


def _vault_project_link(vault: Path, repo_name: str) -> str:
    for note in (vault / "Projects").glob("*/*.md"):
        if note.stem.lower() == repo_name.lower() and note.parent.name == note.stem:
            return f"[[Projects/{note.parent.name}/{note.stem}|{note.stem}]]"
    return DASHBOARD_LINK


def render_client_report(
    name: str,
    projects: list[dict],
    alerts: list[dict] | None,
    eol_rows: list[dict],
    today: dt.date,
    link: str,
) -> str:
    """A report I can forward to the client: no local paths, only the repository-relative location."""
    root = projects[0]["name"]

    def where(p: dict) -> str:
        rel = p["name"].removeprefix(root).lstrip("/")
        return rel or "."

    vulns = [
        (where(p), u)
        for p in projects
        for u in p.get("updates", [])
        if u.get("kind") == "security"
    ]
    routine = [
        (where(p), u)
        for p in projects
        for u in p.get("updates", [])
        if u.get("kind") != "security"
    ]
    majors = [
        (w, u)
        for w, u in routine
        if u.get("risk") == "breaking" or u.get("bump") == "major"
    ]
    out = [
        "---",
        "type: reference",
        "categories:",
        f'  - "{link}"',
        f"created: {today.isoformat()}",
        "---",
        "",
        f"# {name}: dependency report, {today.strftime('%B %Y')}",
        "",
        f"Checked on {today.isoformat()} against public advisory databases (OSV, GitHub) and the package registries.",
        "",
        f"## Security advisories ({len(vulns)})",
        "",
    ]
    if vulns:
        out += [
            "| Package | Installed | Fixed in | Severity | Advisory | Location |",
            "|---|---|---|---|---|---|",
        ]
        out += [
            f"| {u['package']} | {u.get('current', '')} | {u.get('latest') or 'no fix yet'} | {u.get('severity', '')} | {u.get('vuln', '')} | {w} |"
            for w, u in vulns
        ]
    else:
        out.append("No open advisories.")
    if alerts is not None:
        out += [
            "",
            f"GitHub Dependabot: {counted(len(alerts), 'open alert')}."
            + (
                ""
                if not alerts
                else " "
                + ", ".join(
                    sorted({f"{a['package']} ({a['severity']})" for a in alerts})
                )
            ),
        ]
    out += ["", "## Runtime support", ""]
    out += [
        f"- {r['tool']} {r['cycle']} ({r['where'].removeprefix(root).lstrip('/') or '.'}, {r['source']}): {r['status']}"
        for r in eol_rows
    ] or ["All pinned runtimes (Node, Python, Go) are supported."]
    out += ["", f"## Updates available ({len(routine)})", ""]
    if routine:
        for risk, label in (
            ("safe", "Low risk"),
            ("review", "Needs a check"),
            ("breaking", "Breaking"),
        ):
            pkgs = sorted({u["package"] for _, u in routine if u.get("risk") == risk})
            if pkgs:
                out.append(f"- {label} ({len(pkgs)}): {', '.join(pkgs)}")
        if majors:
            out += [
                "",
                "Major versions:",
                "",
                "| Package | Installed | Latest | Location |",
                "|---|---|---|---|",
            ]
            out += [
                f"| {u['package']} | {u.get('current', '')} | {u.get('latest', '')} | {w} |"
                for w, u in majors
            ]
    else:
        out.append("All dependencies are current.")
    return "\n".join(out) + "\n"


def run_client_reports(
    overview: dict[str, Any],
    *,
    offline: bool,
    out_dir: Path,
    vault: Path,
    today: dt.date | None = None,
) -> list[dict]:
    """Once a month, one forwardable dependency report per `watch` (client) repository."""
    today = today or dt.date.today()
    tops = [
        p
        for p in overview.get("projects", [])
        if _reports_like_watch(p) and not p.get("is_subproject")
    ]
    if not tops:
        return []
    releases = {
        tool: eol_releases(product, offline=offline)
        for tool, product in EOL_PRODUCTS.items()
    }
    events = []
    for top in tops:
        repo_name = Path(top["path"]).name
        target = (
            notes_for(out_dir)
            / CLIENT_REPORT_DIR
            / f"{repo_name} {today.strftime('%Y-%m')}.md"
        )
        if target.exists():
            continue
        projects = [top] + [
            p
            for p in overview["projects"]
            if p.get("is_subproject") and p["name"].startswith(top["name"] + "/")
        ]
        root = _repo_root(top["path"])
        alerts = (
            None if offline or root is None else dependabot_alerts(_github_slug(root))
        )
        eol_rows = [r for p in projects for r in project_eol(p, releases, today)]
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(
            render_client_report(
                repo_name,
                projects,
                alerts,
                eol_rows,
                today,
                _vault_project_link(vault, repo_name),
            )
        )
        events.append(
            event(
                f"client-report:{repo_name}:{today.strftime('%Y-%m')}",
                "watch",
                "info",
                f"{repo_name}: monthly dependency report ready",
                f"[[{CLIENT_REPORT_DIR}/{target.stem}]]",
                top["name"],
            )
        )
    return events


# --- state, output, notification ----------------------------------------------------------


# --- GitHub Actions ---------------------------------------------------------------------

_USES_RE = re.compile(
    r"(uses:\s*)([\w.-]+/[\w.-]+)(/[^@\s]*)?@([^\s#]+)([ \t]*#[ \t]*(\S+))?"
)
_SHA_RE = re.compile(r"^[0-9a-f]{40}$")
_POLICY_RANK = ("auto", "watch", "upstream", "ignore")


def _gh_api(path: str, jq: str) -> str:
    gh = shutil.which("gh")
    if not gh:
        return ""
    res = subprocess.run(
        [gh, "api", path, "--jq", jq],
        capture_output=True,
        text=True,
        timeout=30,
        stdin=subprocess.DEVNULL,
    )
    return res.stdout.strip() if res.returncode == 0 else ""


def latest_action_tag(slug: str) -> str:
    """Newest stable release tag of an action; falls back to the highest semver tag."""
    tag = _gh_api(f"repos/{slug}/releases/latest", ".tag_name")
    if tag:
        return tag
    tags = [
        t
        for t in _gh_api(f"repos/{slug}/tags?per_page=100", ".[].name").split()
        if _parse_semver(t)
    ]
    return max(tags, key=lambda t: _parse_semver(t) or (0, 0, 0), default="")


def action_tag_sha(slug: str, tag: str) -> str:
    sha = _gh_api(f"repos/{slug}/commits/{tag}", ".sha")
    return sha if _SHA_RE.match(sha) else ""


def workflow_repos(overview: dict[str, Any]) -> dict[Path, tuple[str, str]]:
    """Repository root → (the strictest policy of its projects, the branch commits must go to)."""
    repos: dict[Path, tuple[str, str]] = {}
    for p in overview.get("projects", []):
        root = _repo_root(p.get("path", ""))
        if root is None or not (root / ".github/workflows").is_dir():
            continue
        pol = p.get("policy", "watch")
        prev_pol, prev_branch = repos.get(root, ("auto", ""))
        if root not in repos or _POLICY_RANK.index(pol) > _POLICY_RANK.index(prev_pol):
            prev_pol = pol
        repos[root] = (prev_pol, prev_branch or p.get("commit_branch", ""))
    return repos


SCHEDULE_FAILED = ("failure", "timed_out", "startup_failure")


def run_scheduled_checks(
    overview: dict[str, Any], *, offline: bool, checked: set[str]
) -> list[dict]:
    """Report each scheduled workflow of my repositories whose newest finished run failed.

    GitHub runs them at night, so nobody waits for the result. A later run that passes resolves the event.
    Without an answer from GitHub an older event stays.
    """
    events: list[dict] = []
    if offline:
        return events
    for root, (policy, _) in workflow_repos(overview).items():
        # GitHub keeps the runs of a deleted workflow, so only a file that still has a schedule counts.
        scheduled = {
            f.relative_to(root).as_posix()
            for f in (root / ".github/workflows").glob("*.y*ml")
            if "schedule:" in f.read_text(errors="replace")
        }
        slug = _github_slug(root) if policy == "auto" and scheduled else ""
        answer = slug and _gh_api(
            f"repos/{slug}/actions/runs?event=schedule&status=completed&per_page=30",
            ".workflow_runs[] | [.path, .id, .conclusion, .name, .html_url] | @tsv",
        )
        if not answer:
            continue
        checked.add(f"scheduled:{slug}:")
        newest: dict[str, list[str]] = {}
        for line in answer.splitlines():
            row = line.split("\t")
            newest.setdefault(row[0], row)
        for path, number, conclusion, title, url in newest.values():
            if path in scheduled and conclusion in SCHEDULE_FAILED:
                events.append(
                    event(
                        f"scheduled:{slug}:{path}:{number}",
                        "actions",
                        "action",
                        f"{root.name}: the scheduled run of {title} failed on GitHub",
                        f"Open {url} for the failed job.",
                    )
                )
    return events


def dependabot_covers_actions(root: Path) -> bool:
    return any(
        "github-actions" in f.read_text(errors="replace")
        for f in root.glob(".github/dependabot.y*ml")
    )


def plan_action_updates(root: Path, latest_for: Any) -> list[dict[str, Any]]:
    """One entry per `uses:` reference that is behind its newest release.

    kind "update": SHA or exact tag on the same major; the autopilot can apply it.
    kind "major":  a newer major release exists; read its changelog first.
    kind "mutable": a branch or major tag (`@v4`, `@main`) that can change under you.
    """
    found: list[dict[str, Any]] = []
    for wf in sorted((root / ".github/workflows").glob("*.y*ml")):
        for m in _USES_RE.finditer(wf.read_text()):
            slug, ref, comment = m.group(2), m.group(4), m.group(6) or ""
            if slug.startswith(".") or slug == "docker":
                continue
            pinned = bool(_SHA_RE.match(ref))
            current = comment if pinned else ref
            cur = _parse_semver(current)
            base = {
                "file": str(wf),
                "action": slug,
                "ref": ref,
                "current": current,
                "pinned": pinned,
            }
            if not pinned and (cur is None or current.count(".") < 2):
                found.append({**base, "kind": "mutable", "latest": ""})
            latest = latest_for(slug)
            new = _parse_semver(latest)
            if cur is None or new is None or new <= cur:
                continue
            if new[0] > cur[0]:
                found.append({**base, "kind": "major", "latest": latest})
            elif pinned or current.count(".") >= 2:
                found.append({**base, "kind": "update", "latest": latest})
    # One entry per action and kind per file: the same `uses:` line often repeats per job.
    unique = {(f["file"], f["action"], f["kind"], f["ref"]): f for f in found}
    return list(unique.values())


def apply_action_updates(updates: list[dict[str, Any]], sha_for: Any) -> list[str]:
    """Rewrite `uses:` lines in place. SHA pins stay SHA pins, with the tag as comment."""
    changed: list[str] = []
    for u in updates:
        path = Path(u["file"])
        text = path.read_text()
        if u["kind"] == "pin":
            new_text = re.sub(
                rf"({re.escape(u['action'])}(?:/[^@\s]*)?)@{re.escape(u['ref'])}(?=\s|$)",
                lambda m, u=u: f"{m.group(1)}@{u['sha']} # {u['latest']}",
                text,
            )
        elif u["pinned"]:
            sha = sha_for(u["action"], u["latest"])
            if not sha:
                continue
            new_text = re.sub(
                rf"({re.escape(u['action'])}(?:/[^@\s]*)?)@{re.escape(u['ref'])}([ \t]*#[ \t]*)\S+",
                lambda m, u=u, sha=sha: f"{m.group(1)}@{sha}{m.group(2)}{u['latest']}",
                text,
            )
        else:
            new_text = re.sub(
                rf"({re.escape(u['action'])}(?:/[^@\s]*)?)@{re.escape(u['ref'])}(?=\s|$)",
                lambda m, u=u: f"{m.group(1)}@{u['latest']}",
                text,
            )
        if new_text != text:
            path.write_text(new_text)
            if str(path) not in changed:
                changed.append(str(path))
    return changed


def _pin_plan(u: dict[str, Any], latest_for: Any) -> dict[str, Any]:
    """Turn a movable major tag (`@v7`) into a pin of the commit it points to now.

    The code does not change. The comment names the exact release when the newest release of
    that major points to the same commit, else the tag itself. Branches stay as reported.
    """
    cur = _parse_semver(u["ref"])
    sha = action_tag_sha(u["action"], u["ref"]) if cur else ""
    if not sha:
        return u
    latest = latest_for(u["action"])
    new = _parse_semver(latest)
    label = (
        latest
        if new and new[0] == cur[0] and action_tag_sha(u["action"], latest) == sha
        else u["ref"]
    )
    return {**u, "kind": "pin", "sha": sha, "latest": label}


def run_actions(
    overview: dict[str, Any],
    *,
    apply: bool,
    offline: bool,
    pins_path: Path = DEFAULT_PINS_PATH,
) -> list[dict]:
    """Keep GitHub Actions current: commit same-major updates in `auto` repos, report the rest.

    Repos whose Dependabot config covers `github-actions` are left to Dependabot.
    """
    if offline:
        return []
    pins = load_update_pins(pins_path)
    gaps = {
        _repo_root(p["path"]) for p in overview.get("projects", []) if p.get("scan_gap")
    }
    latest_cache: dict[str, str] = {}

    def latest_for(slug: str) -> str:
        if slug not in latest_cache:
            latest_cache[slug] = latest_action_tag(slug)
        return latest_cache[slug]

    events: list[dict] = []
    for root, (policy, branch) in workflow_repos(overview).items():
        if policy in ("ignore", "upstream") or dependabot_covers_actions(root):
            continue
        name = (
            str(root.relative_to(HOME / "Developer"))
            if (HOME / "Developer") in root.parents
            else root.name
        )
        change = apply and root not in gaps
        if policy == "auto" and not branch and _uses_deps_branch(root):
            branch = DEPS_BRANCH
        work, ev = (
            guest_checkout(root, branch, name, "actions")
            if policy == "auto" and change
            else (root, None)
        )
        if work is None:
            events.append(ev)
            continue
        try:
            _actions_for_repo(
                work,
                name,
                policy,
                branch if work != root else "",
                change,
                pins,
                latest_for,
                events,
            )
        finally:
            release_guest_checkout(root, work)
    return events


def _actions_for_repo(
    root: Path,
    name: str,
    policy: str,
    branch: str,
    apply: bool,
    pins: Any,
    latest_for: Any,
    events: list[dict],
) -> None:
    """GitHub Action updates for one checkout. `branch` is set when `root` is Sjel's worktree of it."""
    plan = [
        u
        for u in plan_action_updates(root, latest_for)
        if not is_update_pinned(
            pins, scope="project", package=u["action"], version=u["latest"], target=name
        )
    ]
    updates = [u for u in plan if u["kind"] == "update"]
    majors = sorted(
        {
            f"{u['action']} {u['current']} → {u['latest']}"
            for u in plan
            if u["kind"] == "major"
        }
    )
    if policy == "auto" and apply:
        plan = [_pin_plan(u, latest_for) if u["kind"] == "mutable" else u for u in plan]
    mutable = sorted(
        {f"{u['action']}@{u['ref']}" for u in plan if u["kind"] == "mutable"}
    )
    if majors:
        events.append(
            event(
                f"actions-major:{name}:{';'.join(majors)}",
                "actions",
                "info",
                f"{name}: {counted(len(majors), 'GitHub Action major update')}",
                "\n".join(majors),
                name,
            )
        )
    if mutable and policy == "auto":
        events.append(
            event(
                f"actions-mutable:{name}:{';'.join(mutable)}",
                "actions",
                "info",
                f"{name}: {counted(len(mutable), 'Action')} not pinned to a commit",
                "A tag or branch can be moved to other code. Pin to a commit SHA with the tag as comment:\n"
                + "\n".join(mutable),
                name,
            )
        )
    updates += [u for u in plan if u["kind"] == "pin"]
    if not updates:
        return
    lines = sorted(
        {
            f"{name}: {u['action']} {u['current']} → {u['latest']} ({'pin to commit' if u['kind'] == 'pin' else 'actions'})"
            for u in updates
        }
    )
    if policy != "auto" or not apply:
        events.append(
            event(
                f"actions-update:{name}:{';'.join(lines)}",
                "actions",
                "info",
                f"{name}: {counted(len(lines), 'GitHub Action update')} available",
                "\n".join(lines),
                name,
            )
        )
        return
    files = sorted({u["file"] for u in updates})
    if _git(root, "status", "--porcelain", "--", *files).stdout.strip():
        events.append(
            event(
                f"actions-dirty:{name}",
                "actions",
                "info",
                f"{name}: Action updates wait",
                "A workflow file has uncommitted changes. Commit them; the next run applies the updates.",
                name,
            )
        )
        return
    changed = apply_action_updates(updates, action_tag_sha)
    if not changed:
        return
    ok, info = commit_update(root, changed, "deps: update GitHub Actions", lines)
    if not ok:
        _git(root, "checkout", "--", *[str(Path(f).relative_to(root)) for f in changed])
        events.append(
            event(
                f"actions-nocommit:{name}",
                "actions",
                "action",
                f"{name}: Action update not committed",
                info,
                name,
            )
        )
        return
    ev = event(
        f"auto-commit:{info}",
        "auto",
        "info",
        f"{name}: update GitHub Actions ({info})",
        "\n".join(lines),
        name,
    )
    ev.update({"repo": str(root), "commit": info, "branch": branch})
    events.append(ev)


def load_state(path: Path | None = None) -> dict[str, Any]:
    try:
        return json.loads((path or STATE_PATH).read_text())
    except (OSError, ValueError):
        return {"reported": {}, "events": [], "acked": ""}


@contextlib.contextmanager
def edit_state() -> Iterator[dict[str, Any]]:
    """Load the state, then publish it after the block. One process at a time does this.

    `LOCK_PATH` covers a whole run. This lock is short, so `ack` works while a run is in progress.
    """
    STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    with STATE_PATH.with_suffix(".lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = load_state()
        yield state
        publish_json(STATE_PATH, state)


# A run that could not do its work. An unresolved one is reported again each day.
DAILY_KEYS = ("stage-failed:", "scan-failed:")


def mark_scan_gaps(overview: dict[str, Any], out_dir: Path) -> list[dict]:
    """Set `scan_gap` on each project whose repository has no completed scan. Report each gap.

    `run_auto`, `run_prepare` and `run_actions` do not change a project with a `scan_gap`.
    """
    try:
        with (out_dir / "targets.csv").open(newline="", encoding="utf-8") as fh:
            scanned = {
                row["name"]: scan_gap(row.get("error") or "")
                for row in csv.DictReader(fh)
                if row.get("kind") == "repo" and row.get("name")
            }
    except OSError:
        scanned = {}
    gaps: dict[str, list[str]] = {}
    for p in overview.get("projects", []):
        if p.get("policy") == "ignore":
            continue
        name = p["name"]
        repo = max(
            (t for t in scanned if name == t or name.startswith(t + "/")),
            key=len,
            default="",
        )
        gap = scanned[repo] if repo else "not in the last scan"
        if not gap:
            continue
        p["scan_gap"] = gap
        names = gaps.setdefault(gap, [])
        if (repo or name) not in names:
            names.append(repo or name)
    return [
        event(
            f"scan-failed:{gap}:{','.join(names)}"[:200],
            "auto",
            "action",
            f"{names[0] if len(names) == 1 else counted(len(names), 'repository', 'repositories')}: "
            f"scan incomplete, {gap}",
            "Sjel changes nothing there until a scan completes.\n" + "\n".join(names),
            names[0] if len(names) == 1 else "",
        )
        for gap, names in gaps.items()
    ]


def _event_repo_present(e: dict[str, Any], known_projects: set[str] | None) -> bool:
    """Return False when an event belongs to a repository that is no longer cloned locally."""
    repo = e.get("repo")
    if repo and not Path(repo).exists():
        return False
    proj = e.get("project")
    if proj and known_projects is not None:
        if proj not in known_projects and not any(
            proj.startswith(p + "/") for p in known_projects
        ):
            return False
    return True


def merge_events(
    state: dict[str, Any],
    new: list[dict],
    now: str,
    *,
    expire_auto: bool = True,
    known_projects: set[str] | None = None,
    ran_stages: set[str] | None = None,
    checked: set[str] | None = None,
) -> list[dict]:
    """Record events, return only those not reported before. Old events expire after EVENT_DAYS.

    An event with a DAILY_KEYS key returns again on each later day. A failed stage is resolved
    when it is one of `ran_stages` and `new` does not name it.
    With `expire_auto` (the auto step ran), auto state events missing from `new` are resolved.
    So are events under a `checked` prefix: the advisory is fixed or settled.
    Events for repositories that are no longer locally cloned are pruned immediately.
    """
    reported: dict[str, str] = state.setdefault("reported", {})
    # "auto" events other than commits, and "prepared" events, describe a current state (waits,
    # skipped, a fix ready to land). One that this run no longer reports is resolved.
    current = {e["key"] for e in new}
    stale = {
        e["key"]
        for e in state.get("events", [])
        if not _event_repo_present(e, known_projects)
        or (
            expire_auto
            and e.get("kind") in ("auto", "prepared")
            and not e["key"].startswith("auto-commit:")
            and e["key"] not in current
        )
        or (
            e["key"].startswith("stage-failed:")
            and e["key"].split(":")[1] in (ran_stages or ())
            and e["key"] not in current
        )
        or (e["key"].startswith(tuple(checked or ())) and e["key"] not in current)
    }
    # A notice from before a field existed gets it, such as the advisory that `decide accept` needs.
    latest = {e["key"]: e for e in new}
    state["events"] = [
        {**latest.get(e["key"], {}), **e}
        for e in state.get("events", [])
        if e["key"] not in stale
    ]
    for key in stale:
        reported.pop(key, None)
    fresh = []
    for e in new:
        if last := reported.get(e["key"]):
            if not e["key"].startswith(DAILY_KEYS) or last[:10] >= now[:10]:
                continue
            state["events"] = [o for o in state["events"] if o["key"] != e["key"]]
        reported[e["key"]] = now
        e = {**e, "time": now}
        fresh.append(e)
        if e["kind"] == "upstream":
            # The new count includes the commits of each earlier message about the fork.
            state["events"] = [
                o
                for o in state["events"]
                if (o["kind"], o["project"]) != ("upstream", e["project"])
            ]
        state.setdefault("events", []).append(e)
    cutoff = (dt.datetime.fromisoformat(now) - dt.timedelta(days=EVENT_DAYS)).isoformat(
        timespec="seconds"
    )
    state["events"] = [e for e in state.get("events", []) if e["time"] >= cutoff]
    state["reported"] = {k: v for k, v in reported.items() if v >= cutoff}
    return fresh


def write_output(state: dict[str, Any], out_dir: Path) -> dict[str, Any]:
    acked, acked_keys = state.get("acked", ""), state.get("acked_keys", {})

    def seen(e: dict[str, Any]) -> bool:
        # A daily event that comes back has a newer time, so it counts as new again.
        return e["time"] <= max(acked, acked_keys.get(e["key"], ""))

    events = sorted(state.get("events", []), key=lambda e: e["time"], reverse=True)
    events.sort(key=lambda e: SEVERITY_ORDER.index(e["severity"]))
    payload = {
        "last_run": state.get("last_run", ""),
        "unseen": sum(1 for e in events if not seen(e) and e["severity"] != "info"),
        "summary": state.get("summary", {}),
        "events": [{**e, "seen": seen(e)} for e in events],
    }
    out_dir.mkdir(parents=True, exist_ok=True)
    publish_json(out_dir / "autopilot.json", payload)
    (notes_for(out_dir) / "autopilot.md").write_text(render_summary(payload))
    return payload


SUMMARY_DAYS = 7


def render_summary(payload: dict[str, Any], now: dt.datetime | None = None) -> str:
    """The vault view of the last SUMMARY_DAYS: what changed, what needs me, what else happened."""
    now = now or dt.datetime.now()
    cutoff = (now - dt.timedelta(days=SUMMARY_DAYS)).isoformat(timespec="seconds")
    recent = [e for e in payload.get("events", []) if e.get("time", "") >= cutoff]
    needs = [e for e in recent if e["severity"] != "info"]
    commits = [e for e in recent if e.get("commit")]
    other = [e for e in recent if e["severity"] == "info" and not e.get("commit")]

    def detail(e: dict) -> str:
        text = str(e.get("detail", "")).strip()
        return "".join(
            f"\n  - {line}" for line in text.splitlines()[:8] if line.strip()
        )

    out = [
        "---",
        "type: reference",
        "categories:",
        f'  - "{DASHBOARD_LINK}"',
        f"updated: {payload.get('last_run', '')}",
        "---",
        "",
        "# Autopilot",
        "",
        f"The last {SUMMARY_DAYS} days of `security/autopilot.py`. Each run replaces this file. Last run: {payload.get('last_run') or 'never'}.",
        "",
        f"## Needs you ({len(needs)})",
        "",
    ]
    out += [
        f"- **{e['title']}** ({e['severity']}, {e['time'][:10]}){detail(e)}"
        for e in needs
    ] or ["Nothing."]
    out += ["", f"## Commits ({len(commits)})", ""]
    for e in commits:
        if e.get("undone"):
            out.append(f"- ~~{e['title']}~~ (undone)")
        else:
            out.append(
                f"- {e['title']}, {e['time'][:10]}. Undo: `uv run security/autopilot.py undo --repo {e['repo']} --commit {e['commit']}`{detail(e)}"
            )
    if not commits:
        out.append("None.")
    out += ["", f"## Other ({len(other)})", ""]
    out += [f"- {e['title']} ({e['time'][:10]})" for e in other] or ["Nothing."]
    return "\n".join(out) + "\n"


def notify(fresh: list[dict]) -> None:
    # Commits are reversible and listed in autopilot.md and Sjel; only a decision is worth a ping.
    worth = [e for e in fresh if e["severity"] != "info"]
    if not worth:
        return
    worth.sort(key=lambda e: SEVERITY_ORDER.index(e["severity"]))
    title = f"Sjel autopilot · {len(worth)} update{'s' if len(worth) != 1 else ''}"
    body = "; ".join(e["title"] for e in worth[:3]) + (
        f"; +{len(worth) - 3} more" if len(worth) > 3 else ""
    )
    script = f"display notification {json.dumps(body)} with title {json.dumps(title)}"
    subprocess.run(
        ["/usr/bin/osascript", "-e", script], capture_output=True, timeout=10
    )


# The steps of a run, in order, with the text Sjel shows while each one runs.
STAGE_LABELS = {
    "scan": "Scanning this Mac and your projects",
    "github": "Reading alerts from GitHub",
    "verdicts": "Carrying your verdicts to GitHub",
    "overview": "Checking projects for updates",
    "publish-overview": "Publishing the project overview",
    "cooldown": "Applying the release cooldown",
    "merge": "Merging checked update branches",
    "pulls": "Checking Dependabot pull requests",
    "auto": "Updating eligible projects",
    "prepare": "Preparing branches for review",
    "watch": "Checking watched projects",
    "upstream": "Checking forks against upstream",
    "tools": "Updating global tools",
    "eol": "Checking toolchain end of life",
    "actions": "Checking GitHub Actions",
    "push": "Pushing update branches",
    "scheduled": "Checking scheduled runs on GitHub",
    "client-reports": "Writing client reports",
    "prune-worktrees": "Pruning stale guest worktrees",
    "rescan": "Verifying the fixes",
}


class Progress:
    """Publishes the running step to `path`. A dry run passes no path and publishes nothing."""

    def __init__(
        self, path: Path | None, stages: list[str], expected_seconds: float | None
    ) -> None:
        self.path, self.stages, self.expected = path, stages, expected_seconds
        self.started = dt.datetime.now()
        self.stage_seconds: dict[str, int] = {}
        self._current: tuple[str, float] | None = None

    def _close_stage(self, now: float) -> None:
        if self._current is not None:
            name, start = self._current
            took = round(now - start)
            self.stage_seconds[name] = self.stage_seconds.get(name, 0) + took
            self._current = None

    def step(self, name: str) -> None:
        now = time.monotonic()
        self._close_stage(now)
        self._current = (name, now)
        if name not in self.stages:
            self.stages.append(name)
        if self.path is None:
            return
        self.path.parent.mkdir(parents=True, exist_ok=True)
        publish_json(
            self.path,
            {
                "schema_version": 1,
                "pid": os.getpid(),
                "started": self.started.isoformat(timespec="seconds"),
                "stage": name,
                "label": STAGE_LABELS.get(name, name),
                "index": self.stages.index(name) + 1,
                "total": len(self.stages),
                "stage_started": _now(),
                "expected_seconds": self.expected,
            },
        )

    def elapsed(self) -> int:
        self._close_stage(time.monotonic())
        return round((dt.datetime.now() - self.started).total_seconds())

    def finish(self) -> None:
        if self.path is not None:
            self.path.unlink(missing_ok=True)


def run(
    *,
    apply: bool,
    skip_scan: bool,
    offline: bool,
    out_dir: Path,
    progress_path: Path | None = None,
) -> dict[str, Any]:
    stages = [
        s
        for s in STAGE_LABELS
        if s != "rescan"
        and (s not in ("scan", "publish-overview") or not skip_scan)
        and (s != "client-reports" or apply)
    ]
    expected = load_state().get("last_run_seconds") if apply else None
    progress = Progress(
        (progress_path or PROGRESS_PATH) if apply else None, stages, expected
    )
    try:
        return _run_stages(
            apply=apply,
            skip_scan=skip_scan,
            offline=offline,
            out_dir=out_dir,
            progress=progress,
        )
    finally:
        progress.finish()


def _run_stages(
    *, apply: bool, skip_scan: bool, offline: bool, out_dir: Path, progress: Progress
) -> dict[str, Any]:
    scan = [sys.executable, str(HERE / "scan.py"), "--out", str(out_dir)] + (
        ["--offline"] if offline else []
    )
    events: list[dict] = []

    def stage(name: str, fn: Any, default: Any) -> Any:
        """One failing step must not stop the others, and must not fail silently."""
        progress.step(name)
        try:
            return fn()
        except Exception as exc:
            events.append(
                event(
                    f"stage-failed:{name}:{type(exc).__name__}:{exc}"[:200],
                    "autopilot",
                    "action",
                    f"Autopilot step '{name}' failed",
                    failure_reason(f"{type(exc).__name__}: {exc}"),
                )
            )
            return default

    if not skip_scan:
        stage(
            "scan",
            lambda: run_scan(
                scan + ["--notify-if-actionable", "--skip-overview"], timeout=3600
            ),
            None,
        )
    # A failed scan leaves the previous CSVs in place. Do not act on them.
    can_change = apply and not events
    # Without an answer, the last ALERTS_FILE and the reported alerts stay.
    repos = (
        [] if offline else stage("github", lambda: github_alerts.refresh(out_dir), [])
    )
    verdict_events = (
        stage("verdicts", lambda: run_verdicts(repos, apply=apply), []) if repos else []
    )
    overview = stage(
        "overview",
        lambda: build_projects_overview(check_updates=True, security_dir=out_dir),
        None,
    )

    def publish_overview() -> None:
        with report_lock(out_dir):
            publish_decisions(
                out_dir, read_json(out_dir / "scan.json"), overview=overview
            )

    if not skip_scan and overview is not None and (out_dir / "scan.json").is_file():
        stage("publish-overview", publish_overview, None)
    overview = overview or {"projects": []}
    events += mark_scan_gaps(overview, out_dir)
    events += stage("cooldown", lambda: apply_cooldown(overview, offline=offline), [])
    merged, moved = stage(
        "merge", lambda: run_merge(overview, apply=can_change), ([], {})
    )
    events += merged
    if repos:
        stage("pulls", lambda: run_pulls(repos, overview, apply=can_change), None)
    auto_events, commits = stage(
        "auto",
        lambda: run_auto(overview, apply=can_change, offline=offline),
        ([], []),
    )
    events += auto_events
    events += stage(
        "prepare", lambda: prepare.run_prepare(overview, apply=can_change), []
    )
    checked: set[str] = set()
    events += stage(
        "watch", lambda: run_watch(overview, offline=offline, checked=checked), []
    )
    events += verdict_events + run_github(repos, overview, checked=checked)
    events += stage("upstream", lambda: run_upstream(overview, offline=offline), [])
    events += stage("tools", lambda: run_global_tools(apply=can_change), [])
    events += stage("eol", lambda: run_toolchain_eol(overview, offline=offline), [])
    events += stage(
        "actions", lambda: run_actions(overview, apply=can_change, offline=offline), []
    )
    events += stage(
        "push", lambda: run_push(overview, apply=can_change, offline=offline), []
    )
    events += stage(
        "scheduled",
        lambda: run_scheduled_checks(overview, offline=offline, checked=checked),
        [],
    )
    if apply:
        events += stage(
            "client-reports",
            lambda: run_client_reports(
                overview, offline=offline, out_dir=out_dir, vault=DEFAULT_VAULT
            ),
            [],
        )
    events += stage(
        "prune-worktrees",
        lambda: prune_guest_worktrees(apply=can_change),
        [],
    )
    if commits:
        verification = stage("rescan", lambda: rescan_fixes(scan, commits, out_dir), [])
        events += verification
        for commit in commits:
            evidence = [
                e["title"]
                for e in verification
                if e["key"].split(":")[1] == commit["commit"]
            ]
            if not evidence and commit["fixes"]:
                evidence = ["No verification result. Run a full scan."]
            for e in auto_events:
                if e.get("commit") == commit["commit"]:
                    e["verification"] = evidence

    summary = {
        "commits": len(commits),
        "policies": {
            pol: sum(1 for p in overview["projects"] if p.get("policy") == pol)
            for pol in ("auto", "watch", "upstream", "ignore")
        },
    }
    if not apply:
        return {"dry_run": True, "summary": summary, "events": events}
    with edit_state() as state:
        for e in state.get("events", []):
            # A merged commit is now in the checkout. Undo must revert it there.
            if e.get("branch") == DEPS_BRANCH and e.get("repo") in moved:
                e.update(repo=moved[e["repo"]], branch="")
        now = _now()
        auto_ran = can_change and not any(
            e["key"].startswith(("stage-failed:overview", "stage-failed:auto"))
            for e in events
        )
        known_projects = (
            {p["name"] for p in overview.get("projects", [])}
            | github_alerts.known_names(out_dir)
            if overview.get("projects")
            else None
        )
        state["last_run_seconds"] = progress.elapsed()
        fresh = merge_events(
            state,
            events,
            now,
            expire_auto=auto_ran,
            known_projects=known_projects,
            ran_stages=set(progress.stage_seconds),
            checked=checked,
        )
        state["last_run"] = now
        state["last_stage_seconds"] = progress.stage_seconds
        state["summary"] = summary
        payload = write_output(state, out_dir)
    notify(fresh)
    return {**payload, "new_events": len(fresh)}


def recheck_watch(out_dir: Path) -> dict[str, Any]:
    """Read GitHub and the watched projects again after a new rule, without a scan and without a change to a project."""
    try:
        repos = github_alerts.refresh(out_dir)
        events = run_verdicts(repos, apply=True)
    except (RuntimeError, OSError, subprocess.SubprocessError):
        repos, events = [], []  # The next run carries the verdict to GitHub.
    overview = build_projects_overview(check_updates=True, security_dir=out_dir)
    checked: set[str] = set()
    events += run_watch(overview, offline=False, checked=checked)
    events += run_github(repos, overview, checked=checked)
    with edit_state() as state:
        merge_events(state, events, _now(), expire_auto=False, checked=checked)
        return write_output(state, out_dir)


PULL_KEY_PARTS = 4  # github-pull:<slug>:<number>:<head>, without the state that only a full run knows


def _pull_key(key: str) -> str:
    return ":".join(key.split(":")[:PULL_KEY_PARTS])


def _repo_of_branch_notice(e: dict[str, Any]) -> Path:
    path = Path(e["project"])
    return path if path.is_absolute() else HOME / "Developer" / path


def settled_keys(
    events: list[dict], repos: list[dict], overview: dict[str, Any]
) -> set[str]:
    """Keys of open notices that no longer hold, such as a merged branch or a fixed alert.

    A light read cannot tell what the autopilot handles itself. So it only closes notices and never adds one.
    """
    checked: set[str] = set()
    now = run_github(repos, overview, checked=checked) if repos else []
    now += run_scheduled_checks(overview, offline=False, checked=checked)
    open_keys = {e["key"] for e in now}
    open_pulls = {_pull_key(k) for k in open_keys if k.startswith("github-pull:")}
    settled = set()
    for e in events:
        key = e["key"]
        if key.startswith("auto-branch:"):
            repo = _repo_of_branch_notice(e)
            if repo.is_dir():
                _fetch_origin(repo)
                if deps_branch_event(repo) is None:
                    settled.add(key)
        elif key.startswith("github-pull:"):
            if "github-pull:" in checked and _pull_key(key) not in open_pulls:
                settled.add(key)
        elif key.startswith(tuple(checked)) and key not in open_keys:
            settled.add(key)
    return settled


def settle(out_dir: Path) -> set[str]:
    """Close the notices that were resolved since the last full run. It changes no project."""
    events = load_state().get("events", [])
    if not any(e["severity"] != "info" for e in events):
        return set()
    try:
        repos = github_alerts.refresh(out_dir)
    except (RuntimeError, OSError, subprocess.SubprocessError):
        return set()  # Without an answer nothing is known to be resolved.
    overview = build_projects_overview(check_updates=False, security_dir=out_dir)
    settled = settled_keys(events, repos, overview)
    if not settled:
        return settled
    with edit_state() as state:
        state["events"] = [e for e in state["events"] if e["key"] not in settled]
        for key in settled:
            state.get("reported", {}).pop(key, None)
        write_output(state, out_dir)
    return settled


def set_notices(scope: str, notices: list[dict[str, str]], out_dir: Path) -> list[dict]:
    """Make `notices` the only ones of `scope` in Needs You. Return the new ones.

    For a job outside the autopilot, such as `shell/auto-push`. A repeated call without a change writes nothing.
    """
    prefix = f"{scope}:"
    events = [
        event(prefix + n["key"], "sync", "action", n["title"], n["detail"])
        for n in notices
    ]
    with edit_state() as state:
        held = {
            e["key"] for e in state.get("events", []) if e["key"].startswith(prefix)
        }
        if held == {e["key"] for e in events}:
            return []
        fresh = merge_events(state, events, _now(), expire_auto=False, checked={prefix})
        write_output(state, out_dir)
    return fresh


# --- scheduling ---------------------------------------------------------------------------

RUN_AFTER_HOUR = 9
MIN_HOURS_BETWEEN_RUNS = 20
MIN_BATTERY_PERCENT = 50
LOG_PATH = STATE_DIR / "autopilot.log"


def power_state() -> tuple[bool, int]:
    """(on AC power, battery percent). A Mac without a battery reports AC and 100."""
    out = _run(["/usr/bin/pmset", "-g", "batt"], timeout=10).stdout
    pct = re.search(r"(\d+)%", out)
    return "AC Power" in out or not pct, int(pct.group(1)) if pct else 100


def should_run_now(
    state: dict[str, Any], now: dt.datetime, power: tuple[bool, int]
) -> str:
    """Return "" if a scheduled run may start, else the reason to wait.

    launchd starts `run --scheduled` every hour, so a run missed by sleep or low battery
    happens at the next chance instead of a day later.
    """
    if now.hour < RUN_AFTER_HOUR:
        return f"before {RUN_AFTER_HOUR}:00"
    last = state.get("last_run", "")
    if last and now - dt.datetime.fromisoformat(last) < dt.timedelta(
        hours=MIN_HOURS_BETWEEN_RUNS
    ):
        return f"last run {last}"
    on_ac, pct = power
    if not on_ac and pct < MIN_BATTERY_PERCENT:
        return f"on battery at {pct}%"
    return ""


def rotate_log(
    path: Path = LOG_PATH, max_bytes: int = 5_000_000, keep_bytes: int = 1_000_000
) -> None:
    if path.is_file() and path.stat().st_size > max_bytes:
        tail = path.read_bytes()[-keep_bytes:]
        path.write_bytes(tail)


# --- undo ---------------------------------------------------------------------------------

_BODY_LINE_RE = re.compile(r"^- (\S+): (\S+) (\S*) → (\S+)")
_REINSTALL_FOR = {
    "bun.lock": "bun",
    "bun.lockb": "bun",
    "package-lock.json": "npm",
    "pnpm-lock.yaml": "pnpm",
    "yarn.lock": "yarn",
    "uv.lock": "uv",
}


def undo_commit(
    repo: Path, commit: str, *, pins_path: Path = DEFAULT_PINS_PATH
) -> dict[str, Any]:
    """Revert one autopilot commit and snooze its updates, so the next run does not redo them."""
    message = _git(repo, "log", "-1", "--format=%B", commit)
    if message.returncode != 0:
        raise ValueError(f"no commit {commit} in {repo}")
    if AUTOPILOT_MARK not in message.stdout:
        raise ValueError(f"{commit} is not an autopilot commit")
    if _git(repo, "merge-base", "--is-ancestor", commit, "HEAD").returncode != 0:
        raise ValueError(f"{commit} is not on the current branch")
    files = _git(repo, "show", "--name-only", "--format=", commit).stdout.split()
    if any(
        Path(f).name not in _LOCKFILE_NAMES and not f.startswith(".github/workflows/")
        for f in files
    ):
        raise ValueError(
            f"{commit} touches files other than manifests, lockfiles and workflows"
        )
    status = _git(repo, "status", "--porcelain")
    if status.returncode or status.stdout.strip():
        raise ValueError("Undo requires a clean checkout. No files changed.")
    if (
        GUEST_WORKTREE_DIR in repo.resolve().parents
        and not _git(repo, "branch", "--show-current").stdout.strip()
    ):
        # Sjel's worktree is detached between runs; revert on the branch, then detach again.
        branch = next(
            (
                b
                for b in (GUEST_BRANCH, DEPS_BRANCH)
                if _git(
                    repo, "merge-base", "--is-ancestor", commit, f"refs/heads/{b}"
                ).returncode
                == 0
            ),
            GUEST_BRANCH,
        )
        if _git(repo, "checkout", "-q", branch).returncode != 0:
            raise ValueError(
                f"Cannot check out {branch} in {repo}. Is it checked out elsewhere? No files changed."
            )
        try:
            undone = undo_commit(repo, commit, pins_path=pins_path)
            if branch == DEPS_BRANCH and (failed := push_deps_branch(repo)):
                undone["not_pushed"] = failed["detail"]
            return undone
        finally:
            _git(repo, "checkout", "-q", "--detach")
    rev = _git(repo, "revert", "--no-edit", commit, timeout=120)
    if rev.returncode != 0:
        _git(repo, "revert", "--abort")
        raise RuntimeError(
            "git revert failed (later changes conflict); nothing changed:\n"
            + rev.stderr.strip()[-300:]
        )
    for f in files:
        if label := _REINSTALL_FOR.get(Path(f).name):
            _reinstall(repo / Path(f).parent, label)
    snoozed = []
    for line in message.stdout.splitlines():
        if m := _BODY_LINE_RE.match(line):
            project, package, _, version = m.groups()
            manage_update_pin(
                "add",
                scope="project",
                target=project,
                package=package,
                version=version,
                reason=f"Undid autopilot commit {commit}",
                pins_path=pins_path,
                apply=True,
            )
            snoozed.append(f"{package} {version}")
    with edit_state() as state:
        for e in state.get("events", []):
            if e.get("commit") == commit:
                e["undone"] = True
        write_output(state, DEFAULT_SECURITY_DIR)
    head = _git(repo, "rev-parse", "--short", "HEAD").stdout.strip()
    return {"reverted": commit, "revert_commit": head, "snoozed": snoozed}


def prepared_action(verb: str, key: str) -> dict[str, Any]:
    """Run `prepare`, `land` or `discard` for one fix, then refresh its autopilot event."""
    if verb == "prepare":
        events = prepare.run_prepare(
            build_projects_overview(check_updates=False), apply=True, only=key
        )
        result = prepare.load_prepared().get(key) or {
            "error": f"no manual security fix {key} in an auto project"
        }
    elif verb == "land":
        result = prepare.land(key)
        repo = Path(result["repo"])
        for f in result["files"]:
            if label := _REINSTALL_FOR.get(Path(f).name):
                _reinstall(repo / Path(f).parent, label)
        events = None
    else:
        result = prepare.discard(key)
        manage_update_pin(
            "add",
            scope="project",
            target=result["project"],
            package=result["package"],
            version=result["version"],
            reason="Discarded the agent-prepared fix",
            apply=True,
        )
        events = None
    with edit_state() as state:
        state["events"] = [
            e for e in state.get("events", []) if e.get("prepared") != key
        ]
        for status in ("ready", "nofix", "failed"):
            state.get("reported", {}).pop(f"prep-{status}:{key}", None)
        if events:
            merge_events(
                state,
                [e for e in events if e.get("prepared") == key],
                _now(),
                expire_auto=False,
            )
        write_output(state, DEFAULT_SECURITY_DIR)
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="cmd", required=True)
    p_run = sub.add_parser(
        "run", help="Scan, apply policies, write autopilot.json, notify"
    )
    p_run.add_argument(
        "--dry-run", action="store_true", help="Change nothing; print the events"
    )
    p_run.add_argument(
        "--skip-scan", action="store_true", help="Use the last scan results"
    )
    p_run.add_argument(
        "--offline", action="store_true", help="No fetch, gh, or registry calls"
    )
    p_run.add_argument(
        "--scheduled",
        action="store_true",
        help="Run only if due: after 09:00, 20 h since the last run, power OK",
    )
    p_run.add_argument("--out", type=Path, default=DEFAULT_SECURITY_DIR)
    sub.add_parser("status", help="Print autopilot.json")
    p_watch = sub.add_parser(
        "watch", help="Read the advisories of the watched projects again"
    )
    p_watch.add_argument("--out", type=Path, default=DEFAULT_SECURITY_DIR)
    p_ack = sub.add_parser("ack", help="Mark one event or all events as seen")
    p_ack.add_argument("--key", dest="event", help="Event key. Without it, all events.")
    p_ack.add_argument("--time", help="With --key: the time of the event that was seen")
    p_ack.add_argument("--out", type=Path, default=DEFAULT_SECURITY_DIR)
    p_notice = sub.add_parser(
        "notice",
        help="Replace the notices of another job with the JSON list on standard input",
    )
    p_notice.add_argument("--scope", required=True, help="such as sync:notes")
    p_notice.add_argument("--out", type=Path, default=DEFAULT_SECURITY_DIR)
    p_undo = sub.add_parser(
        "undo", help="Revert an autopilot commit and snooze its updates"
    )
    p_undo.add_argument("--repo", type=Path, required=True)
    p_undo.add_argument("--commit", required=True)
    for verb, text in (
        ("prepare", "Let the agent prepare one manual security fix on its own branch"),
        ("land", "Bring a prepared fix into the checkout"),
        ("discard", "Drop a prepared fix and snooze its version"),
    ):
        sub.add_parser(verb, help=text).add_argument(
            "--key", required=True, help="project:package:version"
        )
    p_brew = sub.add_parser(
        "brew-plan", help="Risk of each outdated formula, from saved brew JSON"
    )
    p_brew.add_argument(
        "--outdated",
        type=Path,
        required=True,
        help="Output of `brew outdated --json=v2`",
    )
    p_brew.add_argument(
        "--installed",
        type=Path,
        required=True,
        help="Output of `brew info --json=v2 --installed`",
    )
    args = parser.parse_args()

    if args.cmd == "brew-plan":
        plan = classify_brew_formulae(
            json.loads(args.outdated.read_text()),
            json.loads(args.installed.read_text()),
        )
        print(json.dumps(plan))
        return
    if args.cmd == "status":
        path = DEFAULT_SECURITY_DIR / "autopilot.json"
        print(path.read_text() if path.is_file() else "{}")
        return
    if args.cmd == "ack":
        if (args.event is None) != (args.time is None) or args.event == "":
            parser.error("--key and --time belong together, and the key is not empty")
        with edit_state() as state:
            if args.event:
                state.setdefault("acked_keys", {})[args.event] = args.time
            else:
                state["acked"] = _now()
                state.pop("acked_keys", None)
            unseen = write_output(state, args.out)["unseen"]
        print(json.dumps({"unseen": unseen}))
        return

    if args.cmd == "notice":
        notify(set_notices(args.scope, json.load(sys.stdin), args.out))
        return

    if args.cmd == "watch":
        print(json.dumps({"unseen": recheck_watch(args.out)["unseen"]}))
        return

    STATE_DIR.mkdir(parents=True, exist_ok=True)
    with LOCK_PATH.open("w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            sys.exit("Another autopilot run is in progress.")
        if args.cmd == "undo":
            try:
                print(
                    json.dumps(
                        undo_commit(args.repo.expanduser().resolve(), args.commit),
                        indent=2,
                    )
                )
            except (ValueError, RuntimeError) as exc:
                print(json.dumps({"error": str(exc)}), file=sys.stderr)
                sys.exit(1)
            return
        if args.cmd in ("prepare", "land", "discard"):
            try:
                print(json.dumps(prepared_action(args.cmd, args.key), indent=2))
            except (ValueError, RuntimeError) as exc:
                print(json.dumps({"error": str(exc)}), file=sys.stderr)
                sys.exit(1)
            return
        if args.scheduled:
            rotate_log()
            reason = should_run_now(load_state(), dt.datetime.now(), power_state())
            if reason:
                print(f"{_now()} not due: {reason}")
                for key in sorted(settle(args.out)):
                    print(f"{_now()} resolved: {key}")
                return
        result = run(
            apply=not args.dry_run,
            skip_scan=args.skip_scan,
            offline=args.offline,
            out_dir=args.out,
        )
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
