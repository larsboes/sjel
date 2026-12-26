"""Agent-prepared security fixes: the autopilot's step for fixes it cannot apply by rule.

A security fix in an `auto` project is "manual" when no rule can apply it: a major or SDK
upgrade, a package that no manifest owns, or a fix that needs code changes. This step gives
each such fix to an agent in its own git worktree and branch (`autopilot/<package>-<version>`),
inside agent-config's `contain` sandbox. It runs the project's smoke test on the result and commits
it on that branch. The main checkout does not change until I choose **Land** in Sjel
(`autopilot.py land`). **Discard** (`autopilot.py discard`) removes the branch and snoozes the
version, so the next run does not prepare it again.

Configure it in `~/.config/sjel/update-policy.json`:

    {"prepare": {"agent": "pi", "max_per_run": 2, "allow": ["opencode.ai"]}}

`agent` is `off` by default: the scheduled run prepares nothing until I turn it on. The
**Prepare** button in Sjel runs one fix with pi even when it is off. `allow` adds the agent's
model provider to the sandbox's egress allowlist (profile `dev` is always included).
"""

from __future__ import annotations

import datetime as dt
import json
import re
import shutil
import subprocess
from pathlib import Path
from typing import Any

from projects_overview import (
    DEFAULT_POLICY_CONFIG,
    detect_ecosystems,
    detect_smoke_test_command,
)
from remediate import _run_smoke_test

HOME = Path.home()
SJEL = Path(__file__).resolve().parent.parent
CONTAIN = SJEL.parent / "agent-config/contain/contain"
STATE_DIR = HOME / ".local/state/sjel/security"
PREPARED_PATH = STATE_DIR / "prepared.json"
WORKTREE_DIR = STATE_DIR / "worktrees"
BRANCH_PREFIX = "autopilot/"
NOTE_FILE = ".autopilot-note.md"
PREPARE_MARK = "Prepared by Sjel autopilot agent. Review before landing."

DEFAULT_SETTINGS: dict[str, Any] = {
    "agent": "off",
    "max_per_run": 2,
    "timeout_minutes": 30,
    "allow": [],
    # The agent's own state and the package caches that installs write to.
    "write": ["~/.pi/agent", "~/.npm", "~/.bun", "~/.cache", "~/Library/Caches"],
}
AGENTS = {"pi": lambda prompt: ["pi", "-p", "--no-session", prompt]}


def load_settings(config_path: Path = DEFAULT_POLICY_CONFIG) -> dict[str, Any]:
    settings = dict(DEFAULT_SETTINGS)
    try:
        data = json.loads(config_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return settings
    for key, value in (data.get("prepare") or {}).items():
        if key in settings and isinstance(value, type(settings[key])):
            settings[key] = value
    return settings


def _git(
    repo: Path | str, *args: str, timeout: int = 120
) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["git", "-C", str(repo), *args],
        capture_output=True,
        text=True,
        timeout=timeout,
        stdin=subprocess.DEVNULL,
    )


def load_prepared(path: Path = PREPARED_PATH) -> dict[str, dict[str, Any]]:
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return {}


def save_prepared(data: dict[str, dict[str, Any]], path: Path = PREPARED_PATH) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2) + "\n")


def candidate_key(project: str, package: str, version: str) -> str:
    return f"{project}:{package}:{version}"


def find_candidates(overview: dict[str, Any]) -> list[dict[str, Any]]:
    """Security fixes in `auto` projects that no rule can apply and that do not wait for upstream."""
    out = []
    for p in overview.get("projects", []):
        if p.get("policy") != "auto":
            continue
        for u in p.get("updates", []):
            if (
                u.get("kind") != "security"
                or u.get("snoozed")
                or u.get("auto_updatable", True)
            ):
                continue
            if str(u.get("blocked_reason") or "").startswith("waits for upstream"):
                continue
            out.append(
                {
                    "key": candidate_key(p["name"], u["package"], u.get("latest", "")),
                    "project": p["name"],
                    "path": p["path"],
                    "scan_gap": p.get("scan_gap", ""),
                    "package": u["package"],
                    "current": u.get("current", ""),
                    "fix": u.get("latest", ""),
                    "vuln": u.get("vuln", ""),
                    "severity": u.get("severity", ""),
                    "location": u.get("location", ""),
                    "url": u.get("url", ""),
                    "reason": u.get("blocked_reason")
                    or "; ".join(u.get("impact_reasons", [])),
                }
            )
    rank = {"critical": 0, "high": 1}
    out.sort(
        key=lambda c: (
            rank.get(str(c["severity"]).lower(), 2),
            c["project"],
            c["package"],
        )
    )
    return out


def build_prompt(c: dict[str, Any], subdir: str, smoke: list[str]) -> str:
    test = " ".join(smoke) if smoke else "none found; build the project if you can"
    return f"""Sjel autopilot found a security fix that it cannot apply on its own. You work in a git worktree of the project.

Project folder: {subdir or "."}
Package: {c["package"]} {c["current"]} -> {c["fix"]} ({c["severity"]} {c["vuln"]})
Found in: {c["location"] or "the project's dependencies"}
Why it is manual: {c["reason"] or "no rule applies"}
Advisory: {c["url"]}

1. Make the smallest change that removes the advisory: the manifest and lockfile, or the SDK or tool version pin. Do not change unrelated code.
2. If the upgrade breaks code, make only the changes that it needs. Run the smoke test: {test}.
3. If the finding is a false positive or no safe fix exists, change no files.
4. In every case, write at most 3 lines to {NOTE_FILE}: what you changed and why, or why you changed nothing.
5. Do not commit, push, or edit files outside this worktree."""


def _slug(text: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]+", "-", text).strip("-")[:60]


def _remove_worktree(repo: Path, worktree: Path, branch: str) -> None:
    _git(repo, "worktree", "remove", "--force", str(worktree))
    if worktree.exists():
        shutil.rmtree(worktree, ignore_errors=True)
    _git(repo, "worktree", "prune")
    _git(repo, "branch", "-D", branch)


def prepare_one(
    c: dict[str, Any],
    settings: dict[str, Any],
    *,
    agent: str,
    run: Any = subprocess.run,
    worktree_dir: Path = WORKTREE_DIR,
) -> dict[str, Any]:
    """Let the agent prepare one fix on its own branch. Returns the record for prepared.json."""
    now = dt.datetime.now().isoformat(timespec="seconds")
    top = _git(c["path"], "rev-parse", "--show-toplevel")
    if top.returncode != 0:
        return {**c, "status": "failed", "time": now, "note": "Not a git repository."}
    repo = Path(top.stdout.strip())
    branch = BRANCH_PREFIX + _slug(f"{c['package']}-{c['fix']}")
    worktree = worktree_dir / _slug(f"{repo.name}-{c['package']}-{c['fix']}")
    record = {
        **c,
        "repo": str(repo),
        "branch": branch,
        "worktree": str(worktree),
        "time": now,
    }
    if _git(repo, "rev-parse", "--verify", "--quiet", branch).returncode == 0:
        return {
            **record,
            "status": "failed",
            "note": f"Branch {branch} exists already. Land or delete it first.",
        }
    worktree_dir.mkdir(parents=True, exist_ok=True)
    add = _git(repo, "worktree", "add", "-b", branch, str(worktree), "HEAD")
    if add.returncode != 0:
        return {**record, "status": "failed", "note": add.stderr.strip()[-300:]}

    subdir = (
        str(Path(c["path"]).resolve().relative_to(repo.resolve()))
        if Path(c["path"]).resolve() != repo.resolve()
        else ""
    )
    work = worktree / subdir
    smoke = detect_smoke_test_command(work, detect_ecosystems(work))
    cmd = [str(CONTAIN), "--workspace", str(worktree), "--profile", "dev"]
    cmd += [a for d in settings["allow"] for a in ("--allow", d)]
    cmd += [
        a for w in settings["write"] for a in ("--write", str(Path(w).expanduser()))
    ]
    cmd += ["--", *AGENTS[agent](build_prompt(c, subdir, smoke))]
    try:
        res = run(
            cmd,
            cwd=str(work),
            capture_output=True,
            text=True,
            timeout=int(settings["timeout_minutes"]) * 60,
            stdin=subprocess.DEVNULL,
        )
        agent_failed = res.returncode != 0
        agent_tail = ((res.stdout or "") + (res.stderr or "")).strip()[-300:]
    except subprocess.TimeoutExpired:
        agent_failed, agent_tail = (
            True,
            f"The agent ran longer than {settings['timeout_minutes']} minutes.",
        )

    note_path = worktree / NOTE_FILE
    note = (
        note_path.read_text(errors="replace").strip()[:600]
        if note_path.is_file()
        else ""
    )
    note_path.unlink(missing_ok=True)
    changed = _git(worktree, "status", "--porcelain").stdout.strip()
    if not changed:
        _remove_worktree(repo, worktree, branch)
        if agent_failed:
            return {
                **record,
                "status": "failed",
                "note": note or agent_tail or "The agent failed.",
            }
        return {
            **record,
            "status": "no-fix",
            "note": note or "The agent changed nothing and gave no reason.",
        }

    tests = "no smoke test"
    if smoke:
        passed, _, _ = _run_smoke_test(smoke, work)
        tests = f"{' '.join(smoke)} {'passes' if passed else 'FAILS'}"
    _git(worktree, "add", "-A")
    line = f"- {c['project']}: {c['package']} {c['current']} → {c['fix']} (security, {c['vuln']})"
    message = f"deps: {c['package']} {c['fix']} ({c['vuln']})\n\n{PREPARE_MARK}\nSmoke test: {tests}.\n{line}\n\n{note}".strip()
    commit = _git(worktree, "commit", "--no-verify", "-m", message, timeout=300)
    if commit.returncode != 0:
        _remove_worktree(repo, worktree, branch)
        return {
            **record,
            "status": "failed",
            "note": (commit.stderr or commit.stdout).strip()[-300:],
        }
    stat = (
        _git(worktree, "show", "--stat", "--format=", "HEAD")
        .stdout.strip()
        .splitlines()
    )
    return {
        **record,
        "status": "ready",
        "tests": tests,
        "commit": _git(worktree, "rev-parse", "--short", "HEAD").stdout.strip(),
        "files": stat[-1].strip() if stat else "",
        "note": note,
    }


def run_prepare(
    overview: dict[str, Any],
    *,
    apply: bool,
    settings: dict[str, Any] | None = None,
    only: str = "",
    agent: str = "",
    prepared_path: Path = PREPARED_PATH,
    run: Any = subprocess.run,
    worktree_dir: Path = WORKTREE_DIR,
) -> list[dict[str, Any]]:
    """Prepare new candidates and return events for every open record.

    `only` (a candidate key) prepares that one fix, even with the scheduled agent off.
    """
    settings = settings or load_settings()
    agent = agent or settings["agent"]
    prepared = load_prepared(prepared_path)
    found = find_candidates(overview)
    if overview.get("projects"):
        # A finding that is gone (fixed, snoozed, or now automatic) resolves its open note.
        current = {c["key"] for c in found}
        for key, r in prepared.items():
            if r["status"] in ("no-fix", "failed") and key not in current:
                r["status"] = "resolved"
    if only:
        # An explicit request retries a fix that failed or found nothing before.
        candidates = [
            c
            for c in found
            if c["key"] == only and prepared.get(only, {}).get("status") != "ready"
        ]
        agent = agent if agent in AGENTS else "pi"
    else:
        # A repository without a completed scan waits (`mark_scan_gaps` in autopilot.py).
        candidates = [
            c for c in found if c["key"] not in prepared and not c["scan_gap"]
        ]
    if apply:
        if agent in AGENTS:
            for c in candidates[: 1 if only else int(settings["max_per_run"])]:
                prepared[c["key"]] = prepare_one(
                    c, settings, agent=agent, run=run, worktree_dir=worktree_dir
                )
        save_prepared(prepared, prepared_path)
    return [ev for r in prepared.values() if (ev := record_event(r))]


def record_event(r: dict[str, Any]) -> dict[str, Any] | None:
    """The autopilot event for an open record. Landed and discarded records have none."""
    name, what = r["project"], f"{r['package']} {r['fix']}"
    base = {
        "kind": "prepared",
        "severity": "action",
        "project": name,
        "prepared": r["key"],
    }
    if r["status"] == "ready":
        detail = "\n".join(
            x for x in (r.get("tests", ""), r.get("files", ""), r.get("note", "")) if x
        )
        return {
            **base,
            "key": f"prep-ready:{r['key']}",
            "title": f"{name}: {what} fix is ready to review",
            "detail": detail,
            "repo": r["repo"],
            "branch": r["branch"],
        }
    if r["status"] == "no-fix":
        return {
            **base,
            "key": f"prep-nofix:{r['key']}",
            "title": f"{name}: agent found no safe fix for {what}",
            "detail": r.get("note", ""),
        }
    if r["status"] == "failed":
        return {
            **base,
            "key": f"prep-failed:{r['key']}",
            "title": f"{name}: preparing {what} failed",
            "detail": r.get("note", ""),
        }
    return None


def land(key: str, *, prepared_path: Path = PREPARED_PATH) -> dict[str, Any]:
    """Bring a ready branch into the main checkout, then remove its worktree and branch."""
    prepared = load_prepared(prepared_path)
    r = prepared.get(key)
    if not r or r.get("status") != "ready":
        raise ValueError(f"no prepared fix ready to land: {key}")
    repo, branch = Path(r["repo"]), r["branch"]
    if not branch.startswith(BRANCH_PREFIX):
        raise ValueError(f"{branch} is not an autopilot branch")
    files = _git(repo, "diff", "--name-only", f"HEAD...{branch}").stdout.split()
    dirty = (
        _git(repo, "status", "--porcelain", "--", *files).stdout.strip()
        if files
        else ""
    )
    if dirty:
        raise ValueError(
            "These files have uncommitted changes in the checkout. Commit them first:\n"
            + dirty
        )
    if _git(repo, "merge", "--ff-only", branch).returncode != 0:
        pick = _git(repo, "cherry-pick", branch, timeout=300)
        if pick.returncode != 0:
            _git(repo, "cherry-pick", "--abort")
            raise RuntimeError(
                "The branch conflicts with later commits. Nothing changed:\n"
                + pick.stderr.strip()[-300:]
            )
    _remove_worktree(repo, Path(r["worktree"]), branch)
    r["status"] = "landed"
    save_prepared(prepared, prepared_path)
    return {
        "landed": key,
        "commit": _git(repo, "rev-parse", "--short", "HEAD").stdout.strip(),
        "files": files,
        "repo": str(repo),
    }


def discard(key: str, *, prepared_path: Path = PREPARED_PATH) -> dict[str, Any]:
    """Remove a prepared fix's worktree and branch. The caller snoozes the version."""
    prepared = load_prepared(prepared_path)
    r = prepared.get(key)
    if not r:
        raise ValueError(f"no prepared fix: {key}")
    if r.get("status") == "ready":
        _remove_worktree(Path(r["repo"]), Path(r["worktree"]), r["branch"])
    r["status"] = "discarded"
    save_prepared(prepared, prepared_path)
    return {
        "discarded": key,
        "project": r["project"],
        "package": r["package"],
        "version": r["fix"],
    }
