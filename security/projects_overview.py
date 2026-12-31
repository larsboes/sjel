#!/usr/bin/env python3
"""Grouped overview of local ~/Developer projects and upgradeable libraries/packages.

Combines fast local git/ecosystem discovery with existing Sjel Security scan data
(`targets.csv`, `findings.csv`, `Security.md`) and optional live `bun outdated` /
`npm outdated` library checks. Read-only: never mutates repositories or lockfiles.

Usage:
  uv run --directory security projects_overview.py [--json] [--check-updates] [--group NAME]
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import functools
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import threading
import time
import tomllib
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

from report import counted, publish_decisions, publish_json, read_json, report_lock
from report_paths import DEFAULT_SECURITY_DIR
from triage import parse_verdicts_map

HOME = Path.home()
DEFAULT_DEV_ROOT = HOME / "Developer"
DEFAULT_GROUPS_CONFIG = HOME / ".config" / "sjel" / "project-groups.json"
DEFAULT_PINS_PATH = HOME / ".local" / "state" / "sjel" / "security" / "update-pins.json"
DEFAULT_CACHE_SIZES_PATH = (
    HOME / ".local" / "state" / "sjel" / "security" / "cache-sizes.json"
)
CACHE_SIZES_TTL_SECONDS = 24 * 3600

DEFAULT_POLICY_CONFIG = HOME / ".config" / "sjel" / "update-policy.json"

# What Sjel may do without asking, per group. `~/.config/sjel/update-policy.json` overrides it:
# {"groups": {"Personal & Home": "watch"}, "projects": {"clients/Foo": "auto"}}
#   auto     apply security fixes and minor updates on clean repos, commit locally
#   watch    never change; notify on new advisories, fixes, and upstream lockfile changes
#   upstream (forks) never change; notify on new upstream commits
#   ignore   no update checks
# "merge": {"<repository>": "<branch>"} lets the autopilot merge its checked `autopilot/deps`
# branch into that local branch. Without an entry the branch waits for the owner.
UPDATE_POLICIES = ("auto", "watch", "upstream", "ignore")
DEFAULT_GROUP_POLICY = {
    "Sjel & Tools": "auto",
    "Personal & Home": "auto",
    "Forks": "auto",
    "Collaboration": "auto",
    "Clients": "auto",
    "Archived": "ignore",
}

# The first folder under ~/Developer states who owns the code. A folder not listed here is
# OWN_GROUP if the repository belongs to your GitHub account, else "Other", which gets `watch`.
OWN_GROUP = "Personal & Home"
FOLDER_GROUPS = {
    "sjel": "Sjel & Tools",
    "own": OWN_GROUP,
    "forks": "Forks",
    "collab": "Collaboration",
    "clients": "Clients",
    "_archive": "Archived",
}

# Other people work on these repositories. The autopilot commits there only on GUEST_BRANCH,
# and it reports their advisories and Dependabot alerts like a `watch` project.
GUEST_GROUPS = ("Collaboration", "Clients")
DEFAULT_GUEST_BRANCH = "sjel-updates"


def guest_branch(config_path: Path = DEFAULT_POLICY_CONFIG) -> str:
    """`guest_branch` in the policy file, or the default. A shared branch is never a valid value."""
    try:
        name = json.loads(config_path.read_text(encoding="utf-8")).get("guest_branch")
    except (OSError, ValueError, AttributeError):
        return DEFAULT_GUEST_BRANCH
    if name is None:
        return DEFAULT_GUEST_BRANCH
    valid = isinstance(name, str) and re.fullmatch(r"[A-Za-z0-9][\w./-]*", name)
    if not valid or name in ("main", "master", "dev", "develop", "HEAD"):
        raise ValueError(f"guest_branch in {config_path} must be a branch of your own")
    return name


GUEST_BRANCH = guest_branch()


def load_update_policy(
    config_path: Path = DEFAULT_POLICY_CONFIG,
) -> dict[str, dict[str, str]]:
    policy: dict[str, dict[str, str]] = {
        "groups": dict(DEFAULT_GROUP_POLICY),
        "projects": {},
        "merge": {},
    }
    if not config_path.is_file():
        return policy
    try:
        data = json.loads(config_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return policy
    for section in ("groups", "projects"):
        for name, value in (data.get(section) or {}).items():
            if value in UPDATE_POLICIES:
                policy[section][str(name)] = value
    for name, branch in (data.get("merge") or {}).items():
        if isinstance(branch, str):
            policy["merge"][str(name)] = branch
    return policy


def policy_for(name: str, group: str, policy: dict[str, dict[str, str]]) -> str:
    """Policy of a project. Unknown groups get `watch`: notify, never change."""
    if name in policy["projects"]:
        return policy["projects"][name]
    if "/" in name and name.split("/")[0] in policy["projects"]:
        return policy["projects"][name.split("/")[0]]
    return policy["groups"].get(group, "watch")


GROUP_ORDER = [
    "Sjel & Tools",
    "Personal & Home",
    "Forks",
    "Collaboration",
    "Clients",
    "Archived",
    "Other",
]

_ANSI_RE = re.compile(r"\x1b\[[0-9;]*m")
_SEMVER_RE = re.compile(r"(\d+)(?:\.(\d+))?(?:\.(\d+))?")
_VERS_PREFIX_RE = re.compile(r"^vers:[a-z0-9._+-]+/", re.IGNORECASE)


def normalize_version_display(raw: str) -> str:
    """Clean CycloneDX/OSV version strings like 'vers:golang/>=1.24.13' or 'go1.23.12' into '1.24.13' / '1.23.12'."""
    s = raw.strip()
    if not s:
        return ""
    if s.lower() == "remove":
        return "remove"
    # Take the first range segment if separated by '|' or ',' or ';'
    s = re.split(r"[|;,]", s)[0].strip()
    s = _VERS_PREFIX_RE.sub("", s).strip()
    # Strip leading comparison operators / prefixes
    s = re.sub(r"^(?:>=|<=|==|!=|>|<|=|\^|~)+", "", s).strip()
    if s.lower().startswith("go") and len(s) > 2 and s[2].isdigit():
        s = s[2:]
    elif s.lower().startswith("v") and len(s) > 1 and s[1].isdigit():
        s = s[1:]
    return s


def pick_fix_version(current: str, fixed_in: str) -> str:
    """Choose the fix version for `current` from an advisory's list of fixed versions.

    Advisories list one fix per release line (`5.2.8;6.2.4;7.5.11;8.21.1`). The fix is the
    lowest listed version on the current line, else the lowest version above `current`.
    Never a downgrade. Returns "" if no listed version is newer than `current`.
    """
    candidates = [
        normalize_version_display(seg)
        for seg in re.split(r"[|;,]", fixed_in)
        if seg.strip()
    ]
    cur = _parse_semver(normalize_version_display(current))
    parsed = [(v, _parse_semver(v)) for v in candidates if v]
    if cur is None:
        return candidates[0] if candidates else ""
    newer = sorted((sv, v) for v, sv in parsed if sv is not None and sv > cur)
    if not newer:
        return ""
    line = (cur[0], cur[1]) if cur[0] == 0 else (cur[0],)
    same_line = [(sv, v) for sv, v in newer if sv[: len(line)] == line]
    return (same_line or newer)[0][1]


def load_update_pins(pins_path: Path = DEFAULT_PINS_PATH) -> list[dict[str, Any]]:
    """Load snoozed/pinned package versions from `~/.local/state/sjel/security/update-pins.json`."""
    if not pins_path.is_file():
        return []
    try:
        data = json.loads(pins_path.read_text(encoding="utf-8"))
        if isinstance(data, list):
            return [r for r in data if isinstance(r, dict)]
    except Exception:
        return []
    return []


def is_update_pinned(
    pins: list[dict[str, Any]],
    *,
    scope: str,
    package: str,
    version: str,
    target: str = "",
) -> bool:
    for pin in pins:
        if pin.get("scope") != scope:
            continue
        if pin.get("package") != package:
            continue
        pin_target = str(pin.get("target", ""))
        if pin_target and target and pin_target != target:
            continue
        pin_ver = str(pin.get("version", ""))
        if not pin_ver or pin_ver == version or pin_ver == "*":
            return True
    return False


def _parse_semver(raw: str) -> tuple[int, int, int] | None:
    cleaned = normalize_version_display(raw)
    m = _SEMVER_RE.match(cleaned)
    if not m:
        return None
    return (int(m.group(1)), int(m.group(2) or 0), int(m.group(3) or 0))


def classify_semver_bump(current: str, latest: str) -> str:
    """Return 'patch', 'minor', 'major', or 'unknown' for a version transition."""
    if not current or not latest:
        return "unknown"
    if latest.strip().lower() == "remove":
        return "major"
    c = _parse_semver(current)
    l = _parse_semver(latest)
    if c is None or l is None:
        return "unknown"
    if l[0] != c[0]:
        return "major" if l[0] > c[0] else "patch"
    if l[1] != c[1]:
        # Pre-1.0 minor bumps can contain breaking changes per semver.
        if c[0] == 0:
            return "major"
        return "minor" if l[1] > c[1] else "patch"
    if l[2] != c[2]:
        return "patch"
    return "patch"


def changelog_url_for(ecosystem: str, package: str, fallback_url: str = "") -> str:
    if fallback_url:
        return fallback_url
    eco = ecosystem.lower()
    if eco in ("bun", "npm", "pnpm", "yarn"):
        return f"https://www.npmjs.com/package/{package}?activeTab=versions"
    if eco in ("uv", "python", "python/uv", "pip"):
        return f"https://pypi.org/project/{package}/#history"
    if eco in ("cargo", "rust"):
        return f"https://crates.io/crates/{package}/versions"
    if eco in ("go", "golang") or package.startswith("golang.org/"):
        return f"https://pkg.go.dev/{package}"
    return ""


def classify_update_impact(
    update: dict[str, Any],
    *,
    dirty_count: int = 0,
    is_dev: bool = False,
) -> dict[str, Any]:
    """Compute human-friendly risk tier ('safe'|'review'|'breaking'), semver bump, and impact reasons."""
    current = str(update.get("current", ""))
    latest = str(update.get("latest", ""))
    kind = str(update.get("kind", "routine"))
    severity = str(update.get("severity", "")).lower()
    vuln = str(update.get("vuln", ""))
    ecosystem = str(update.get("ecosystem", ""))
    package = str(update.get("package", ""))
    fallback_url = str(update.get("url", ""))

    bump = classify_semver_bump(current, latest)
    reasons: list[str] = []

    if kind == "security":
        if latest.lower() == "remove":
            reasons.append("Malicious package advisory — remove or replace")
        elif vuln:
            sev_label = severity.upper() if severity else "Security"
            reasons.append(f"Fixes {sev_label} {vuln}")
        else:
            reasons.append("Fixes security advisory")

    if bump == "major" and update.get("in_range"):
        # The lock resolver proposed it, so every dependent's declared range accepts it.
        risk = "review"
        reasons.append("Major version number, but inside the declared ranges")
    elif bump == "major":
        risk = "breaking"
        if latest.lower() != "remove":
            reasons.append("Major version jump — check for breaking API changes")
    elif bump == "minor":
        if is_dev:
            risk = "safe"
            reasons.append("Minor dev-dependency bump")
        else:
            risk = "review"
            reasons.append("Minor version bump")
    elif bump == "patch":
        risk = "safe"
        reasons.append(
            "Patch update (backwards-compatible)"
            if not is_dev
            else "Dev-dependency patch"
        )
    else:
        risk = "review"
        reasons.append("Version format unclear — verify before upgrading")

    if dirty_count > 0:
        if risk == "safe":
            risk = "review"
        reasons.append(f"{counted(dirty_count, 'uncommitted git change')} in repo")

    auto_updatable = package.lower() != "stdlib" and latest.lower() != "remove"

    return {
        "risk": risk,
        "bump": bump,
        "is_dev": is_dev,
        "auto_updatable": auto_updatable,
        "impact_reasons": reasons,
        "changelog_url": changelog_url_for(ecosystem, package, fallback_url),
    }


_CACHE_DIR_NAMES = ("node_modules", ".venv", ".build", "target")


def _dir_size_bytes(path: Path) -> int:
    total = 0
    stack = [path]
    while stack:
        cur = stack.pop()
        try:
            with os.scandir(cur) as it:
                for entry in it:
                    try:
                        if entry.is_symlink():
                            continue
                        if entry.is_dir(follow_symlinks=False):
                            stack.append(Path(entry.path))
                        else:
                            total += entry.stat(follow_symlinks=False).st_size
                    except OSError:
                        continue
        except OSError:
            continue
    return total


def _load_cache_sizes(path: Path) -> dict[str, dict[str, Any]]:
    raw = read_json(path)
    return {
        k: v
        for k, v in raw.items()
        if isinstance(k, str)
        and isinstance(v, dict)
        and isinstance(v.get("mtime_ns"), int)
        and isinstance(v.get("size"), int)
        and isinstance(v.get("ts"), (int, float))
    }


def _save_cache_sizes(path: Path, data: dict[str, dict[str, Any]], now: float) -> None:
    cutoff = now - 7 * CACHE_SIZES_TTL_SECONDS
    fresh = {k: v for k, v in data.items() if float(v.get("ts", 0)) >= cutoff}
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        publish_json(path, fresh)
    except OSError:
        pass


def scan_reclaimable_caches(
    project_dir: Path,
    *,
    cache: dict[str, dict[str, Any]] | None = None,
    cache_lock: threading.Lock | None = None,
    cache_path: Path | None = None,
    refresh: bool = False,
    ttl: int = CACHE_SIZES_TTL_SECONDS,
    now: float | None = None,
    dirty_flag: list[bool] | None = None,
) -> tuple[list[str], int]:
    """Measure regeneratable build/dependency cache directories directly inside a project."""
    now_ts = time.time() if now is None else now
    own_cache = cache is None and cache_path is not None
    store = (
        ({} if refresh else _load_cache_sizes(cache_path))
        if own_cache and cache_path is not None
        else cache
    )
    resolved_project = str(project_dir.resolve()) if store is not None else ""
    dirs: list[str] = []
    total = 0
    changed = False
    for name in _CACHE_DIR_NAMES:
        candidate = project_dir / name
        try:
            st = candidate.lstat()
        except OSError:
            continue
        if not stat.S_ISDIR(st.st_mode):
            continue
        size: int | None = None
        key = f"{resolved_project}::{name}" if store is not None else ""
        if store is not None and not refresh:
            if cache_lock is not None:
                with cache_lock:
                    entry = store.get(key)
            else:
                entry = store.get(key)
            if (
                entry is not None
                and entry.get("mtime_ns") == st.st_mtime_ns
                and isinstance(entry.get("size"), int)
                and (now_ts - float(entry.get("ts", 0))) < ttl
            ):
                size = entry["size"]
        if size is None:
            size = _dir_size_bytes(candidate)
            if store is not None:
                record = {"mtime_ns": st.st_mtime_ns, "size": size, "ts": now_ts}
                if cache_lock is not None:
                    with cache_lock:
                        store[key] = record
                else:
                    store[key] = record
                changed = True
        if size > 0:
            dirs.append(name)
            total += size
    if changed:
        if dirty_flag is not None:
            dirty_flag[0] = True
        if own_cache and cache_path is not None and store is not None:
            _save_cache_sizes(cache_path, store, now_ts)
    return dirs, total


def is_dormant_commit(last_commit: str, *, threshold_days: int = 90) -> bool:
    if not last_commit:
        return False
    try:
        commit_date = dt.date.fromisoformat(last_commit.strip()[:10])
    except ValueError:
        return False
    return (dt.date.today() - commit_date).days >= threshold_days


_MANIFEST_FILES = (
    "bun.lock",
    "bun.lockb",
    "pnpm-lock.yaml",
    "yarn.lock",
    "package.json",
    "pyproject.toml",
    "Cargo.toml",
    "Package.swift",
    "go.mod",
)
_SKIP_WALK_DIRS = {
    ".git",
    ".venv",
    "node_modules",
    ".build",
    "target",
    "dist",
    "__pycache__",
}


def is_linked_worktree(directory: Path) -> bool:
    """True for a `git worktree add` checkout. A submodule also has a `.git` file, but is none."""
    try:
        text = (directory / ".git").read_text(encoding="utf-8").strip()
    except (OSError, ValueError):  # no `.git`, or a folder
        return False
    gitdir = Path(text.removeprefix("gitdir:").strip())
    return text.startswith("gitdir:") and gitdir.parent.name == "worktrees"


def _has_manifest(directory: Path) -> bool:
    return any((directory / m).is_file() for m in _MANIFEST_FILES)


def iter_subfolders(directory: Path, depth: int) -> list[Path]:
    """The folders down to `depth` that can hold project files, each parent before its children."""
    if depth < 1:
        return []
    return [
        d
        for child in sorted(directory.iterdir(), key=lambda p: p.name.lower())
        if child.is_dir()
        and not child.is_symlink()
        and not child.name.startswith(".")
        and child.name not in _SKIP_WALK_DIRS
        and not is_linked_worktree(child)
        for d in (child, *iter_subfolders(child, depth - 1))
    ]


def _iter_subproject_dirs(project_dir: Path) -> list[Path]:
    """Folders at depth 1-2 with their own manifest, a package inside a package included."""
    try:
        return [d for d in iter_subfolders(project_dir, 2) if _has_manifest(d)]
    except OSError:
        return []


def platform_package_parent(node_modules: Path, package: str) -> str:
    """Return the package that installs `package` as an optional dependency, else `package`.

    Native binaries ship as per-platform packages (`@esbuild/darwin-arm64`,
    `@typescript/typescript-darwin-arm64`). Only their parent (`esbuild`, `typescript`) is a
    dependency that a package manager can update.
    """
    try:
        manifests = list(node_modules.glob("*/package.json")) + list(
            node_modules.glob("@*/*/package.json")
        )
    except OSError:
        return package
    for manifest in manifests:
        try:
            data = json.loads(manifest.read_text(encoding="utf-8", errors="ignore"))
        except (OSError, json.JSONDecodeError):
            continue
        optional = data.get("optionalDependencies") if isinstance(data, dict) else None
        if (
            isinstance(optional, dict)
            and package in optional
            and data.get("name") != package
        ):
            return str(data.get("name") or package)
    return "esbuild" if package.startswith("@esbuild/") else package


@functools.lru_cache(maxsize=None)
def npm_latest_version(package: str) -> str | None:
    """Latest version of an npm package from the registry, or None when offline."""
    url = f"https://registry.npmjs.org/{urllib.parse.quote(package, safe='@')}/latest"
    try:
        with urllib.request.urlopen(url, timeout=10) as resp:
            return str(json.load(resp).get("version") or "") or None
    except (OSError, ValueError):
        return None


def embedded_fix_route(
    owner_dir: Path, owner: str, package: str, fix: str
) -> dict[str, Any]:
    """Decide how a fix inside a compiled binary (Go `stdlib` in esbuild) can arrive.

    Only a newer release of the npm package that ships the binary can bring it. Returns
    `owner_target` when a newer release exists (it may be outside the declared range), or
    `auto_updatable: False` with `blocked_reason` when the installed release is the latest.
    Returns {} when either version is unknown, so the in-range update still runs.
    """
    if not (owner_dir / "package.json").is_file():
        return {}
    try:
        installed = str(
            json.loads(
                (owner_dir / "node_modules" / owner / "package.json").read_text(
                    encoding="utf-8"
                )
            ).get("version", "")
        )
    except (OSError, ValueError):
        return {}
    latest = npm_latest_version(owner)
    inst_v, latest_v = _parse_semver(installed), _parse_semver(latest or "")
    if inst_v is None or latest_v is None:
        return {}
    if inst_v >= latest_v:
        return {
            "auto_updatable": False,
            "owner_installed": installed,
            "blocked_reason": f"waits for upstream: {owner} {installed} is the latest release, and only a newer one can ship {package} {fix}",
        }
    return {"owner_installed": installed, "owner_target": latest}


ROUTES = ("automatic", "you", "upstream", "report", "ignored", "routine", "snoozed")


def route_update(policy: str, update: dict[str, Any]) -> tuple[str, str]:
    """Who acts on one update, and why. Sjel for Mac groups by this and keeps no copy of the rule.

    `automatic`: the autopilot applies it. `you`: a security fix no rule can apply. `upstream`:
    only a newer release of the owning package can ship it. `report`: the project's policy only
    reports. `routine`: a non-security update the autopilot cannot apply; nobody is asked.
    """
    if update.get("snoozed"):
        return "snoozed", ""
    if policy != "auto":
        return (
            ("ignored", "")
            if policy == "ignore"
            else ("report", f"The {policy} policy only reports updates.")
        )
    if update.get("auto_updatable", True):
        return "automatic", ""
    if update.get("kind") != "security":
        return "routine", ""
    blocked = str(update.get("blocked_reason") or "")
    if blocked.startswith("waits for upstream"):
        return "upstream", blocked
    if blocked:
        return "you", blocked
    if str(update.get("latest", "")).lower() == "remove":
        return "you", "Remove this dependency, run the project check and rescan."
    if str(update.get("package", "")).lower() == "stdlib":
        return "you", "Update the toolchain, rebuild the affected binary and rescan."
    return (
        "you",
        "No automatic update exists. Raise the version in the manifest that pulls it in, then rescan.",
    )


# A security finding names its lockfile, not its package manager.
LOCKFILE_MANAGERS = {
    "uv.lock": "uv",
    "Cargo.lock": "cargo",
    "go.mod": "go",
    "go.sum": "go",
}

MINOR_SEVERITIES = ("medium", "low", "unknown")
SEVERITY_RANK = {s: i for i, s in enumerate(("critical", "high", *MINOR_SEVERITIES))}


def same_release_line(current: str, latest: str) -> bool:
    """No major change, and no minor change of a 0.x version."""
    return classify_semver_bump(current, latest) in ("patch", "minor")


def _applies_in_line(update: dict[str, Any]) -> bool:
    """The autopilot can apply this non-urgent fix without a new release line."""
    if update["route"] == "snoozed":
        return True
    if update["route"] != "automatic":
        return False
    if update["owner_package"] == update["package"]:
        return True
    # The fix arrives inside another package. That package must stay on its line too.
    return same_release_line(
        str(update.get("owner_installed", "")), str(update.get("owner_target", ""))
    )


def _actionable(project: dict[str, Any]) -> list[dict[str, Any]]:
    """Updates Sjel can apply: not snoozed, and an owning manifest can take them."""
    return [
        u
        for u in project["updates"]
        if not u.get("snoozed") and u.get("auto_updatable", True)
    ]


def python_distribution(site_packages: Path, member: Path) -> str:
    """Name of the installed Python package that contains the file `member`, or ""."""
    for record in site_packages.glob("*.dist-info/RECORD"):
        try:
            with record.open(encoding="utf-8", newline="") as rows:
                owns = any(
                    row and row[0] == member.as_posix() for row in csv.reader(rows)
                )
        except (OSError, csv.Error, UnicodeDecodeError):
            continue
        if owns:
            name = record.parent.name.removesuffix(".dist-info").rpartition("-")[0]
            return re.sub(r"[-_.]+", "-", name).lower()
    return ""


def resolve_update_owner(
    project_dir: Path, package: str, location: str = ""
) -> tuple[str, str, str]:
    """Resolve `(owner_path, owner_package, owner_label)` for a finding inside a repo or monorepo.

    Maps compiled binary findings (e.g. Go `stdlib` / `golang.org/*` inside `node_modules/@esbuild/...`)
    and monorepo subproject lockfiles to the exact subproject directory and package name that can be updated.
    """
    pkg = package.strip()
    loc = location.strip().lstrip("/")

    # 1. If we have an explicit relative location from grype/osv, walk up to its owning subproject.
    if loc:
        loc_path = (project_dir / loc).resolve()
        if not loc_path.is_relative_to(project_dir.resolve()):
            return "", "", ""
        parts = Path(loc).parts
        owner_pkg = pkg
        cur = loc_path.parent
        if "node_modules" in parts:
            # The manifest that owns an installed package is the one above node_modules.
            nm_idx = parts.index("node_modules")
            nm_root = (project_dir / Path(*parts[:nm_idx])).resolve()
            cur = nm_root
            if nm_idx + 1 < len(parts):
                nm_pkg = parts[nm_idx + 1]
                if nm_pkg.startswith("@") and nm_idx + 2 < len(parts):
                    nm_pkg = f"{nm_pkg}/{parts[nm_idx + 2]}"
                owner_pkg = platform_package_parent(nm_root / "node_modules", nm_pkg)
        elif ".venv" in parts and "site-packages" in parts:
            # A library inside a wheel. Only a newer release of that wheel can bring its fix.
            site = parts.index("site-packages") + 1
            member = Path(*parts[site:])
            cur = (project_dir / Path(*parts[: parts.index(".venv")])).resolve()
            owner_pkg = (
                python_distribution(project_dir / Path(*parts[:site]), member) or pkg
            )
        resolved_root = project_dir.resolve()
        while True:
            if _has_manifest(cur):
                rel = (
                    cur.relative_to(resolved_root).as_posix()
                    if cur != resolved_root
                    else ""
                )
                if rel and owner_pkg != pkg:
                    label = f"{rel} · via {owner_pkg}"
                elif rel:
                    label = rel
                elif owner_pkg != pkg:
                    label = f"via {owner_pkg}"
                else:
                    label = ""
                return str(cur), owner_pkg, label
            if cur == resolved_root or cur.parent == cur:
                break
            cur = cur.parent

    # 2. If root itself has a manifest, check if it's a Go binary finding inside a JS repo (e.g. esbuild).
    is_go_binary_pkg = pkg.lower() == "stdlib" or pkg.startswith("golang.org/")
    if _has_manifest(project_dir):
        if is_go_binary_pkg and not (project_dir / "go.mod").is_file():
            if (project_dir / "node_modules" / "@esbuild").is_dir() or (
                project_dir / "node_modules" / "esbuild"
            ).is_dir():
                return str(project_dir), "esbuild", "via esbuild"
            return "", "", ""
        return str(project_dir), pkg, ""

    # 3. Monorepo root without direct manifest: search subprojects (depth 1-2).
    subprojects = _iter_subproject_dirs(project_dir)
    if is_go_binary_pkg:
        for sub in subprojects:
            if (sub / "go.mod").is_file():
                rel = sub.relative_to(project_dir).as_posix()
                return str(sub), pkg, rel
        for sub in subprojects:
            if (sub / "node_modules" / "@esbuild").is_dir() or (
                sub / "node_modules" / "esbuild"
            ).is_dir():
                rel = sub.relative_to(project_dir).as_posix()
                return str(sub), "esbuild", f"{rel} · via esbuild"
            pkg_json = sub / "package.json"
            if pkg_json.is_file():
                try:
                    if '"esbuild"' in pkg_json.read_text(
                        encoding="utf-8", errors="ignore"
                    ):
                        rel = sub.relative_to(project_dir).as_posix()
                        return str(sub), "esbuild", f"{rel} · via esbuild"
                except OSError:
                    pass
        return "", "", ""

    low_pkg = pkg.lower()
    for sub in subprojects:
        for mf in (
            "package.json",
            "pyproject.toml",
            "Cargo.toml",
            "go.mod",
            "bun.lock",
            "uv.lock",
        ):
            mf_path = sub / mf
            if not mf_path.is_file():
                continue
            try:
                if (
                    low_pkg
                    in mf_path.read_text(encoding="utf-8", errors="ignore").lower()
                ):
                    rel = sub.relative_to(project_dir).as_posix()
                    return str(sub), pkg, rel
            except OSError:
                continue
    return "", "", ""


def worktree_check_setup(project: str) -> tuple[list[str], list[str]]:
    """Read setup only from the owner's policy, never a project manifest or cached overview."""
    if not DEFAULT_POLICY_CONFIG.exists():
        return [], []
    path = DEFAULT_POLICY_CONFIG.resolve()
    info = path.stat()
    if (
        path != DEFAULT_POLICY_CONFIG
        or not path.is_file()
        or info.st_uid != os.getuid()
        or info.st_mode & 0o022
        or info.st_nlink != 1
    ):
        raise ValueError("Use an owner-controlled policy file, not a link.")
    policy = json.loads(path.read_bytes())
    checks = policy.get("checks", {}) if isinstance(policy, dict) else None
    options = checks.get(project, {}) if isinstance(checks, dict) else None
    if not isinstance(options, dict) or options.keys() - {"copy", "setup"}:
        raise ValueError("Invalid project check configuration.")
    copies = options.get("copy", [])
    command = options.get("setup", [])
    for values in (copies, command):
        if not isinstance(values, list) or not all(
            isinstance(s, str) and s for s in values
        ):
            raise ValueError("Expected a list of strings.")
    if "setup" in options and (not command or not Path(command[0]).is_absolute()):
        raise ValueError("Use an absolute executable path for setup.")
    return copies, command


def detect_smoke_test_command(project_dir: Path, ecosystems: list[str]) -> list[str]:
    """Detect a fast, read-only local test/build verification command for a project.

    A project without a `test` or `build` script can declare its check. The declaration never
    replaces a check that Sjel finds itself:
    - package.json: `"sjel": {"check": "<script>"}` names one of its scripts
    - pyproject.toml: `[tool.sjel]` with `check = ["<command>", "<argument>"]`
    """
    pkg_json = project_dir / "package.json"
    if pkg_json.is_file():
        try:
            data = json.loads(pkg_json.read_text(encoding="utf-8", errors="ignore"))
            scripts = data.get("scripts") if isinstance(data, dict) else None
            scripts = scripts if isinstance(scripts, dict) else {}
            runner = (
                "bun"
                if "Bun" in ecosystems and shutil.which("bun")
                else "npm"
                if shutil.which("npm")
                else ""
            )
            # `bun test` starts Bun's own test runner; `bun run test` runs the package script.
            sjel = data.get("sjel") if isinstance(data, dict) else None
            declared = sjel.get("check") if isinstance(sjel, dict) else None
            for script in ("test", "build", str(declared or "")):
                body = str(scripts.get(script, ""))
                if runner and body and "no test specified" not in body.lower():
                    return [runner, "run", script]
        except Exception:
            pass
    if "Python/uv" in ecosystems and (project_dir / "pyproject.toml").is_file():
        # A pytest suite (config or dependency) needs pytest even when it is only an extra.
        pyproject = (project_dir / "pyproject.toml").read_text(
            encoding="utf-8", errors="ignore"
        )
        if (
            "pytest" in pyproject
            or (project_dir / "pytest.ini").is_file()
            or (project_dir / "conftest.py").is_file()
        ):
            return [
                "uv",
                "run",
                "--with",
                "pytest",
                "pytest",
                "-q",
                "-p",
                "no:cacheprovider",
            ]
        # discover does not enter a `tests/` folder without __init__.py, so start there.
        if any(project_dir.glob("test_*.py")):
            return ["uv", "run", "python", "-m", "unittest", "discover", "-s", "."]
        if (project_dir / "tests").is_dir():
            return ["uv", "run", "python", "-m", "unittest", "discover", "-s", "tests"]
        try:
            declared = tomllib.loads(pyproject)["tool"]["sjel"]["check"]
        except (tomllib.TOMLDecodeError, KeyError, TypeError):
            declared = None
        if (
            isinstance(declared, list)
            and declared
            and all(isinstance(a, str) and a for a in declared)
        ):
            return declared
    if "Rust" in ecosystems and (project_dir / "Cargo.toml").is_file():
        return ["cargo", "test", "--quiet"]
    if "Swift" in ecosystems and (project_dir / "Package.swift").is_file():
        return ["swift", "test"]
    if "Go" in ecosystems and (project_dir / "go.mod").is_file():
        return ["go", "build", "./..."]
    return []


def load_custom_groups(config_path: Path = DEFAULT_GROUPS_CONFIG) -> dict[str, str]:
    """Load optional `{repo_rel_name: group_name}` overrides from `~/.config/sjel/project-groups.json`.

    A name that ends in "/" is a folder under `~/Developer`, for a layout that differs from FOLDER_GROUPS.
    """
    if not config_path.is_file():
        return {}
    try:
        data = json.loads(config_path.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            return {str(k): str(v) for k, v in data.items() if k and v}
    except Exception:
        return {}
    return {}


def classify_project_group(
    rel_name: str, custom_groups: dict[str, str] | None = None
) -> str:
    """Assign a repository or subproject to a calm human-facing group."""
    if custom_groups and rel_name in custom_groups:
        return custom_groups[rel_name]
    # A key that ends in "/" names a whole folder.
    folder = rel_name.split("/")[0] + "/"
    if custom_groups and folder in custom_groups:
        return custom_groups[folder]
    lower = rel_name.lower()
    if (
        lower.startswith("_archive/")
        or lower.endswith("-archive")
        or "/_archive/" in lower
    ):
        return "Archived"
    return FOLDER_GROUPS.get(lower.split("/")[0], "Other")


def github_owner(repo_dir: Path) -> str:
    """Owner of the GitHub `origin` remote, or "" for a local or non-GitHub repository."""
    rc, out, _ = _run_cmd(["git", "remote", "get-url", "origin"], repo_dir, timeout=5)
    m = re.search(r"github\.com[:/]([^/\s]+)/", out.strip()) if rc == 0 else None
    return m.group(1).lower() if m else ""


@functools.cache
def own_github_owner() -> str:
    """The GitHub account that owns this Sjel checkout. Repositories of other owners are guests."""
    return github_owner(Path(__file__).resolve().parents[1])


def project_group(
    rel_name: str, project_dir: Path, custom_groups: dict[str, str] | None = None
) -> str:
    """Group of a project: by name, then by the owner of its GitHub `origin`.

    A repository without a GitHub `origin` or of another owner stays in "Other".
    """
    group = classify_project_group(rel_name, custom_groups)
    if group == "Other":
        owner = github_owner(project_dir)
        if owner and owner == own_github_owner():
            return OWN_GROUP
    return group


def commit_branch_for(group: str, repo_dir: Path) -> str:
    """Branch the autopilot may commit to. "" means the branch that is checked out.

    A repository whose `origin` belongs to another owner always gets `GUEST_BRANCH`, so a
    client or team repository filed in the wrong folder never gets commits on a shared branch.
    """
    if group in GUEST_GROUPS:
        return GUEST_BRANCH
    owner = github_owner(repo_dir)
    if owner and own_github_owner() and owner != own_github_owner():
        return GUEST_BRANCH
    return ""


def detect_ecosystems(project_dir: Path) -> list[str]:
    """Detect package ecosystems present directly in `project_dir` (and common immediate subdirs)."""
    found: list[str] = []
    if (project_dir / "bun.lock").is_file() or (project_dir / "bun.lockb").is_file():
        found.append("Bun")
    elif (project_dir / "pnpm-lock.yaml").is_file():
        found.append("pnpm")
    elif (project_dir / "yarn.lock").is_file():
        found.append("Yarn")
    elif (project_dir / "package.json").is_file():
        found.append("npm")
    if (project_dir / "pyproject.toml").is_file() or (
        project_dir / "uv.lock"
    ).is_file():
        found.append("Python/uv")
    if (
        (project_dir / "Package.swift").is_file()
        or list(project_dir.glob("*.xcodeproj"))
        or (project_dir / "project.yml").is_file()
    ):
        found.append("Swift")
    if (project_dir / "Cargo.toml").is_file():
        found.append("Rust")
    if (project_dir / "go.mod").is_file():
        found.append("Go")
    if not found:
        # Check immediate children for monorepo stacks (e.g. sjel, family-homeserver)
        child_tags: set[str] = set()
        try:
            for child in project_dir.iterdir():
                if (
                    not child.is_dir()
                    or child.name.startswith(".")
                    or child.name in ("node_modules", ".venv", ".build")
                ):
                    continue
                if (child / "Package.swift").is_file() or (
                    child / "project.yml"
                ).is_file():
                    child_tags.add("Swift")
                if (child / "pyproject.toml").is_file():
                    child_tags.add("Python/uv")
                if (child / "Cargo.toml").is_file():
                    child_tags.add("Rust")
                if (child / "go.mod").is_file():
                    child_tags.add("Go")
                if (child / "bun.lock").is_file():
                    child_tags.add("Bun")
                elif (child / "pnpm-lock.yaml").is_file():
                    child_tags.add("pnpm")
                elif (child / "yarn.lock").is_file():
                    child_tags.add("Yarn")
                elif (child / "package.json").is_file():
                    child_tags.add("npm")
        except OSError:
            pass
        found = sorted(child_tags)
    return found


def _run_cmd(args: list[str], cwd: Path, timeout: int = 20) -> tuple[int, str, str]:
    try:
        proc = subprocess.run(
            args,
            cwd=str(cwd),
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout,
        )
        return proc.returncode, proc.stdout, proc.stderr
    except Exception as exc:
        return 1, "", str(exc)


def read_git_summary(repo_dir: Path) -> dict[str, Any]:
    """Read branch, dirty count, ahead count, and last commit date without network access."""
    branch = ""
    dirty = 0
    ahead = 0
    last_commit = ""

    rc, out, _ = _run_cmd(
        ["git", "status", "--porcelain=v1", "-b"], repo_dir, timeout=5
    )
    if rc == 0:
        lines = out.splitlines()
        if lines and lines[0].startswith("## "):
            hdr = lines[0][3:]
            branch = hdr.split("...")[0].split(" ")[0].strip()
            m_ahead = re.search(r"ahead (\d+)", hdr)
            if m_ahead:
                ahead = int(m_ahead.group(1))
        dirty = sum(1 for ln in lines[1:] if ln.strip())

    rc2, out2, _ = _run_cmd(["git", "log", "-1", "--format=%cs"], repo_dir, timeout=5)
    if rc2 == 0:
        last_commit = out2.strip()

    return {
        "branch": branch,
        "dirty_count": dirty,
        "ahead_count": ahead,
        "last_commit": last_commit,
    }


def parse_bun_outdated(raw_output: str) -> list[dict[str, Any]]:
    """Parse `bun outdated` box-drawing table output into structured update dicts."""
    clean = _ANSI_RE.sub("", raw_output)
    updates: list[dict[str, Any]] = []
    for line in clean.splitlines():
        if "│" not in line and "|" not in line:
            continue
        sep = "│" if "│" in line else "|"
        cells = [c.strip() for c in line.split(sep) if c.strip()]
        if len(cells) < 4:
            continue
        pkg, current, update_ver, latest = (
            cells[0],
            cells[1].rstrip(" *"),
            cells[2].rstrip(" *"),
            cells[3].rstrip(" *"),
        )
        if pkg.lower() == "package" or set(pkg) <= {"-", "─", "━"}:
            continue
        # Detect and strip trailing "(dev)" / "(optional)" label from package name
        is_dev = bool(re.search(r"\s+\(dev\)$", pkg))
        pkg_clean = re.sub(r"\s+\((?:dev|peer|optional)\)$", "", pkg)
        if not pkg_clean or current == latest:
            continue
        updates.append(
            {
                "package": pkg_clean,
                "current": current,
                "wanted": update_ver,
                "latest": latest,
                "ecosystem": "bun",
                "kind": "routine",
                "is_dev": is_dev,
            }
        )
    return updates


def parse_npm_outdated(
    raw_json: str, dev_deps: set[str] | None = None
) -> list[dict[str, Any]]:
    """Parse `npm outdated --json` output into structured update dicts."""
    if not raw_json.strip():
        return []
    try:
        data = json.loads(raw_json)
    except json.JSONDecodeError:
        return []
    if not isinstance(data, dict):
        return []
    dev_set = dev_deps or set()
    updates: list[dict[str, Any]] = []
    for pkg, info in sorted(data.items()):
        if not isinstance(info, dict):
            continue
        current = str(info.get("current", ""))
        wanted = str(info.get("wanted", ""))
        latest = str(info.get("latest", ""))
        if not latest or current == latest:
            continue
        updates.append(
            {
                "package": str(pkg),
                "current": current,
                "wanted": wanted,
                "latest": latest,
                "ecosystem": "npm",
                "kind": "routine",
                "is_dev": str(pkg) in dev_set,
            }
        )
    return updates


_LOCK_UPDATE_RE = re.compile(
    r"^\s*(?:Update|Updating)\s+(\S+)\s+v(\S+)\s+->\s+v(\S+)\s*$"
)


def uv_cooldown(project_dir: Path) -> list[str]:
    """uv arguments that keep the release cooldown that `uv.lock` records.

    Otherwise uv writes the setting of this Mac into the lockfile, and the project's CI rejects it.
    """
    try:
        lock = tomllib.loads((project_dir / "uv.lock").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    span = lock.get("options", {}).get("exclude-newer-span")
    return ["--exclude-newer", str(span)] if span else []


def parse_lock_dry_run(raw_output: str, ecosystem: str) -> list[dict[str, Any]]:
    """Parse `uv lock --upgrade --dry-run` or `cargo update --dry-run` output.

    Both list the in-range updates that the update command would apply, as
    `Update <name> v<old> -> v<new>` (uv) or `Updating <name> v<old> -> v<new>` (cargo).
    """
    updates: list[dict[str, Any]] = []
    for line in _ANSI_RE.sub("", raw_output).splitlines():
        m = _LOCK_UPDATE_RE.match(line)
        if not m or m.group(2) == m.group(3):
            continue
        updates.append(
            {
                "package": m.group(1),
                "current": m.group(2),
                "wanted": m.group(3),
                "latest": m.group(3),
                "ecosystem": ecosystem,
                "kind": "routine",
                "is_dev": False,
                "in_range": True,
            }
        )
    return updates


def parse_go_list_updates(raw_output: str) -> list[dict[str, Any]]:
    """Parse lines `<module> <version> <update>` from `go list -m -u -f ... all`."""
    updates: list[dict[str, Any]] = []
    for line in raw_output.splitlines():
        parts = line.split()
        if len(parts) != 3:
            continue
        updates.append(
            {
                "package": parts[0],
                "current": parts[1].lstrip("v"),
                "wanted": parts[2].lstrip("v"),
                "latest": parts[2].lstrip("v"),
                "ecosystem": "go",
                "kind": "routine",
                "is_dev": False,
            }
        )
    return updates


def _read_dev_dependencies(project_dir: Path) -> set[str]:
    pkg_json = project_dir / "package.json"
    if not pkg_json.is_file():
        return set()
    try:
        data = json.loads(pkg_json.read_text(encoding="utf-8", errors="ignore"))
        dev = data.get("devDependencies")
        if isinstance(dev, dict):
            return {str(k) for k in dev.keys()}
    except Exception:
        pass
    return set()


# Containers whose children discover_projects lists as projects of their own.
_SUBPROJECT_CONTAINERS = ("packages", "apps", "plugins")
_GO_DIRECT_UPDATES = "{{if and (not .Main) (not .Indirect) .Update}}{{.Path}} {{.Version}} {{.Update.Version}}{{end}}"


def _live_updates_in(directory: Path) -> tuple[list[dict[str, Any]], list[str]]:
    """Outdated packages of the manifest in `directory`. Read-only: dry runs only."""
    updates: list[dict[str, Any]] = []
    notes: list[str] = []
    if (directory / "bun.lock").is_file() or (directory / "bun.lockb").is_file():
        bun = shutil.which("bun")
        if not bun:
            notes.append("bun not installed")
        elif not (directory / "node_modules").is_dir():
            notes.append(f"{directory.name}: node_modules not installed")
        else:
            _, out, err = _run_cmd([bun, "outdated"], directory, timeout=25)
            updates.extend(parse_bun_outdated(out + "\n" + err))
    elif (directory / "package.json").is_file() and (
        directory / "package-lock.json"
    ).is_file():
        npm = shutil.which("npm")
        if not npm:
            notes.append("npm not installed")
        elif not (directory / "node_modules").is_dir():
            notes.append(f"{directory.name}: node_modules not installed")
        else:
            _, out, _ = _run_cmd([npm, "outdated", "--json"], directory, timeout=25)
            updates.extend(
                parse_npm_outdated(out, dev_deps=_read_dev_dependencies(directory))
            )

    if (directory / "uv.lock").is_file() and (uv := shutil.which("uv")):
        _, out, err = _run_cmd(
            [uv, "lock", "--upgrade", "--dry-run", *uv_cooldown(directory)],
            directory,
            timeout=60,
        )
        updates.extend(parse_lock_dry_run(out + "\n" + err, "uv"))
    if (directory / "Cargo.lock").is_file() and (cargo := shutil.which("cargo")):
        _, out, err = _run_cmd([cargo, "update", "--dry-run"], directory, timeout=90)
        updates.extend(parse_lock_dry_run(out + "\n" + err, "cargo"))
    if (directory / "go.mod").is_file() and (go := shutil.which("go")):
        rc, out, _ = _run_cmd(
            [go, "list", "-m", "-u", "-f", _GO_DIRECT_UPDATES, "all"],
            directory,
            timeout=90,
        )
        if rc == 0:
            updates.extend(parse_go_list_updates(out))
    return updates, notes


def check_live_package_updates(project_dir: Path) -> tuple[list[dict[str, Any]], str]:
    """Query package managers for outdated packages without mutating anything.

    A monorepo root without a manifest is checked per subproject (depth 1-2). Each update then
    carries the manifest `location`, so it maps to the subproject that owns it.
    """
    if _has_manifest(project_dir):
        dirs = [project_dir]
    else:
        dirs = [
            d
            for d in _iter_subproject_dirs(project_dir)
            if d.relative_to(project_dir).parts[0] not in _SUBPROJECT_CONTAINERS
        ]
    updates: list[dict[str, Any]] = []
    notes: list[str] = []
    for d in dirs:
        found, d_notes = _live_updates_in(d)
        notes += d_notes
        if d != project_dir:
            rel = d.relative_to(project_dir).as_posix()
            for u in found:
                u["location"] = f"{rel}/{_manifest_name(d)}"
        updates += found
    return updates, "; ".join(notes)


def _manifest_name(directory: Path) -> str:
    return next((m for m in _MANIFEST_FILES if (directory / m).is_file()), "")


def suggested_upgrade_command(
    project_dir: Path, ecosystems: list[str], has_updates: bool
) -> str:
    if not has_updates:
        return ""
    rel = str(project_dir).replace(str(HOME), "~")
    if "Bun" in ecosystems and (
        (project_dir / "bun.lock").is_file() or (project_dir / "package.json").is_file()
    ):
        return f"cd {rel} && bun update"
    if "pnpm" in ecosystems and (project_dir / "pnpm-lock.yaml").is_file():
        return f"cd {rel} && pnpm update"
    if "Yarn" in ecosystems and (project_dir / "yarn.lock").is_file():
        return f"cd {rel} && yarn upgrade"
    if "npm" in ecosystems and (project_dir / "package.json").is_file():
        return f"cd {rel} && npm update"
    if "Python/uv" in ecosystems and (project_dir / "pyproject.toml").is_file():
        return f"cd {rel} && uv lock --upgrade"
    if "Rust" in ecosystems and (project_dir / "Cargo.toml").is_file():
        return f"cd {rel} && cargo update"
    if "Swift" in ecosystems and (project_dir / "Package.swift").is_file():
        return f"cd {rel} && swift package update"
    if "Go" in ecosystems and (project_dir / "go.mod").is_file():
        return f"cd {rel} && go get -u ./... && go mod tidy"
    return ""


def discover_projects(
    dev_root: Path = DEFAULT_DEV_ROOT,
) -> list[tuple[str, Path, bool]]:
    """Discover git repos under `dev_root` (depth 3) and the packages in their container folders.

    A linked worktree is a second checkout of a listed repository, not a project.
    """
    found: list[tuple[str, Path, bool]] = []
    seen_paths: set[Path] = set()

    def walk(directory: Path, depth: int) -> None:
        if depth > 3 or not directory.is_dir():
            return
        try:
            entries = sorted(directory.iterdir(), key=lambda p: p.name.lower())
        except OSError:
            return
        for entry in entries:
            if not entry.is_dir() or entry.is_symlink():
                continue
            if entry.name.startswith(".") and entry.name != ".git":
                continue
            if entry.name in ("node_modules", ".venv", ".build", "target", "dist"):
                continue
            # Skip bare mirror repos like vault-history.git
            if entry.name.endswith(".git") and (entry / "HEAD").is_file():
                continue
            if is_linked_worktree(entry):
                continue
            if (entry / ".git").exists():
                rel = entry.relative_to(dev_root).as_posix()
                resolved = entry.resolve()
                if resolved not in seen_paths:
                    seen_paths.add(resolved)
                    found.append((rel, entry, False))
                # Surface standalone workspace subprojects under common monorepo containers
                for container in _SUBPROJECT_CONTAINERS:
                    c_dir = entry / container
                    if not c_dir.is_dir() or c_dir.is_symlink():
                        continue
                    for sub in sorted(c_dir.iterdir(), key=lambda p: p.name.lower()):
                        if (
                            sub.is_dir()
                            and not sub.is_symlink()
                            and any(
                                (sub / mf).is_file()
                                for mf in (
                                    "package.json",
                                    "pyproject.toml",
                                    "Cargo.toml",
                                    "go.mod",
                                )
                            )
                        ):
                            sub_rel = sub.relative_to(dev_root).as_posix()
                            sub_resolved = sub.resolve()
                            if sub_resolved not in seen_paths:
                                seen_paths.add(sub_resolved)
                                found.append((sub_rel, sub, True))
                continue
            walk(entry, depth + 1)

    walk(dev_root, 1)
    return found


# Written by `github_alerts.py`: Dependabot alerts that the scan missed, as rows like those of findings.csv.
ALERTS_FILE = "github-alerts.json"


def _load_security_context(
    security_dir: Path,
) -> tuple[
    dict[str, dict[str, str]],
    dict[str, list[dict[str, str]]],
    dict[str, dict[str, Any]],
]:
    targets: dict[str, dict[str, str]] = {}
    findings_by_target: dict[str, list[dict[str, str]]] = {}

    t_path = security_dir / "targets.csv"
    if t_path.is_file():
        try:
            with t_path.open(newline="", encoding="utf-8") as fh:
                for row in csv.DictReader(fh):
                    if row.get("name"):
                        targets[row["name"]] = row
        except Exception:
            pass

    f_path = security_dir / "findings.csv"
    if f_path.is_file():
        try:
            with f_path.open(newline="", encoding="utf-8") as fh:
                for row in csv.DictReader(fh):
                    t = row.get("target", "")
                    if t:
                        findings = findings_by_target.setdefault(t, [])
                        findings.append(row)
                        try:
                            locations = json.loads(row.get("extra_locations") or "[]")
                        except ValueError:
                            continue
                        for location in locations:
                            findings.append(row | {"location": location})
        except Exception:
            pass

    for row in read_json(security_dir / ALERTS_FILE).get("findings", []):
        findings_by_target.setdefault(row["target"], []).append(row)

    verdicts = parse_verdicts_map(security_dir / "Security.md")
    return targets, findings_by_target, verdicts


def build_projects_overview(
    *,
    dev_root: Path = DEFAULT_DEV_ROOT,
    security_dir: Path = DEFAULT_SECURITY_DIR,
    groups_config: Path = DEFAULT_GROUPS_CONFIG,
    pins_path: Path = DEFAULT_PINS_PATH,
    check_updates: bool = False,
    group_filter: str = "",
    project_filter: str = "",
    policy_config: Path = DEFAULT_POLICY_CONFIG,
    cache_sizes_path: Path | None = DEFAULT_CACHE_SIZES_PATH,
    refresh_caches: bool = False,
) -> dict[str, Any]:
    """Build a grouped inventory of local projects with git, security, and library upgrade status."""
    custom_groups = load_custom_groups(groups_config)
    update_policy = load_update_policy(policy_config)
    pins = load_update_pins(pins_path)
    sec_targets, sec_findings, verdicts = _load_security_context(security_dir)
    cache_now = time.time()
    cache_store: dict[str, dict[str, Any]] | None = (
        None
        if cache_sizes_path is None
        else ({} if refresh_caches else _load_cache_sizes(cache_sizes_path))
    )
    cache_lock = threading.Lock()
    cache_dirty = [False]
    discovered = discover_projects(dev_root)
    # Filter before inspection: the live outdated check is the slow part.
    if group_filter:
        discovered = [
            d
            for d in discovered
            if project_group(d[0], d[1], custom_groups).lower() == group_filter.lower()
        ]
    if project_filter:
        discovered = [d for d in discovered if d[0] == project_filter]

    def inspect_one(item: tuple[str, Path, bool]) -> dict[str, Any]:
        rel_name, proj_path, is_subproject = item
        group = project_group(rel_name, proj_path, custom_groups)
        proj_policy = policy_for(rel_name, group, update_policy)
        commit_branch = commit_branch_for(group, proj_path)
        ecosystems = detect_ecosystems(proj_path)
        if is_subproject:
            parent_git = read_git_summary(proj_path.parent.parent)
            git_info = {
                "branch": f"{proj_path.parent.parent.name}/{parent_git['branch'] or 'main'}",
                "dirty_count": 0,
                "ahead_count": 0,
                "last_commit": parent_git["last_commit"],
            }
        else:
            git_info = read_git_summary(proj_path)

        t_row = sec_targets.get(rel_name, {})
        verdict_row = verdicts.get(rel_name, {})
        sec_verdict = str(verdict_row.get("verdict", ""))
        sec_why = str(verdict_row.get("why", ""))

        # Security-flagged fixable package updates (always available offline from findings.csv)
        dev_deps = _read_dev_dependencies(proj_path)
        security_updates: list[dict[str, Any]] = []
        by_pkg: dict[tuple[str, ...], dict[str, Any]] = {}
        for f in sec_findings.get(rel_name, []):
            fixed_in = str(f.get("fixed_in", "")).strip()
            sev = str(f.get("severity", "")).lower()
            is_kev = str(f.get("kev", "")).lower() == "true"
            is_mal = str(f.get("malicious", "")).lower() == "true"
            if not fixed_in and not is_mal:
                continue
            urgent = is_mal or is_kev or sev in ("critical", "high")
            if not urgent and (sev not in MINOR_SEVERITIES or proj_policy != "auto"):
                continue
            pkg = str(f.get("package", ""))
            cur = normalize_version_display(str(f.get("version", "")))
            clean_fix = pick_fix_version(cur, fixed_in) if fixed_in else "remove"
            if not clean_fix:
                continue
            if not urgent and not same_release_line(cur, clean_fix):
                continue
            location = str(f.get("location", ""))
            owner = resolve_update_owner(proj_path, pkg, location)
            key = (pkg, cur, *owner, LOCKFILE_MANAGERS.get(Path(location).name, ""))
            known = by_pkg.get(key)
            if known:
                known["minor"] = known["minor"] and not urgent
                known["kev"] |= is_kev
                worst = "critical" if is_mal else sev
                if SEVERITY_RANK.get(worst, 9) < SEVERITY_RANK.get(
                    known["severity"], 9
                ):
                    known["severity"] = worst
                # One update must fix every advisory: keep the highest fix version.
                if clean_fix == "remove" or (
                    known["latest"] != "remove"
                    and (_parse_semver(clean_fix) or (0, 0, 0))
                    > (_parse_semver(known["latest"]) or (0, 0, 0))
                ):
                    known["latest"] = known["wanted"] = clean_fix
                    known["vuln"] = str(f.get("vuln", ""))
                    known["aliases"] = f.get("aliases", "")
                    known["url"] = str(f.get("url", ""))
                continue
            by_pkg[key] = {
                "owner": owner,
                "package": pkg,
                "current": cur,
                "wanted": clean_fix,
                "latest": clean_fix,
                "ecosystem": str(f.get("source", "security")),
                "kind": "security",
                "severity": "critical" if is_mal else sev,
                "vuln": str(f.get("vuln", "")),
                "aliases": f.get("aliases", ""),
                "url": str(f.get("url", "")),
                "location": location,
                "is_dev": pkg in dev_deps,
                "minor": not urgent,
                "kev": is_kev,
            }
        security_updates = list(by_pkg.values())

        routine_updates: list[dict[str, Any]] = []
        update_note = ""
        # Routine bumps matter only where Sjel updates: a fork follows upstream, a client its owner.
        # Their security advisories still show.
        if check_updates and proj_policy == "auto":
            routine_updates, update_note = check_live_package_updates(proj_path)

        # Merge security + routine updates without duplicating package names
        raw_merged = list(security_updates)
        sec_pkg_names = {u["package"] for u in security_updates}
        for ru in routine_updates:
            if ru["package"] not in sec_pkg_names:
                raw_merged.append(ru)

        merged_updates: list[dict[str, Any]] = []
        dirty_count = int(git_info["dirty_count"])
        for u in raw_merged:
            impact = classify_update_impact(
                u,
                dirty_count=dirty_count,
                is_dev=bool(u.get("is_dev", False)),
            )
            owner_path, owner_pkg, owner_label = u.pop(
                "owner", None
            ) or resolve_update_owner(
                proj_path,
                str(u["package"]),
                str(u.get("location", "")),
            )
            snoozed = is_update_pinned(
                pins,
                scope="project",
                package=str(u["package"]),
                version=str(u["latest"]),
                target=rel_name,
            )
            enriched = dict(u)
            enriched.update(impact)
            if owner_pkg and owner_pkg != u["package"] and impact["risk"] == "breaking":
                # The fix arrives by updating the package that ships the binary, inside its
                # declared range. The jump of the embedded library says nothing about that.
                enriched["risk"] = "review"
                enriched["impact_reasons"] = [
                    r
                    for r in impact["impact_reasons"]
                    if not r.startswith("Major version")
                ] + [
                    f"Updates {owner_pkg} inside its declared range; the follow-up scan shows if that fixes it"
                ]
            enriched["owner_path"] = owner_path
            enriched["owner_package"] = owner_pkg or str(u["package"])
            enriched["owner_label"] = owner_label
            # Auto-updatable if we resolved an owning manifest directory and an updatable package
            if (
                owner_path
                and owner_pkg
                and owner_pkg.lower() != "stdlib"
                and str(u.get("latest", "")).lower() != "remove"
            ):
                enriched["auto_updatable"] = True
            else:
                enriched["auto_updatable"] = False
            if (
                check_updates
                and enriched["auto_updatable"]
                and owner_pkg != u["package"]
            ):
                enriched.update(
                    embedded_fix_route(
                        Path(owner_path),
                        owner_pkg,
                        str(u["package"]),
                        str(u.get("latest", "")),
                    )
                )
                if enriched.get(
                    "blocked_reason"
                ):  # the in-range update note no longer applies
                    enriched["impact_reasons"] = [
                        r for r in enriched["impact_reasons"] if r.startswith("Fixes ")
                    ] + [
                        enriched["blocked_reason"][0].upper()
                        + enriched["blocked_reason"][1:]
                    ]
            enriched["snoozed"] = snoozed
            enriched["route"], enriched["reason"] = route_update(proj_policy, enriched)
            if enriched.pop("minor", False) and not _applies_in_line(enriched):
                # Not worth a decision. The routine update of the package counts again.
                raw_merged += [
                    ru
                    for ru in routine_updates
                    if ru["package"] == u["package"] and ru not in raw_merged
                ]
                continue
            merged_updates.append(enriched)

        # Counts cover only what Sjel can apply. An update that waits for upstream or needs a
        # manual fix is counted apart, so a badge never promises an update that cannot run.
        open_updates = [u for u in merged_updates if not u.get("snoozed")]
        active_updates = [u for u in open_updates if u.get("auto_updatable", True)]
        waiting_count = len(open_updates) - len(active_updates)
        safe_count = sum(1 for u in active_updates if u["risk"] == "safe")
        review_count = sum(1 for u in active_updates if u["risk"] == "review")
        breaking_count = sum(1 for u in active_updates if u["risk"] == "breaking")
        smoke_test_cmd = detect_smoke_test_command(proj_path, ecosystems)
        reclaim_dirs, reclaim_bytes = scan_reclaimable_caches(
            proj_path,
            cache=cache_store,
            cache_lock=cache_lock,
            refresh=refresh_caches,
            now=cache_now,
            dirty_flag=cache_dirty,
        )
        dormant = is_dormant_commit(str(git_info["last_commit"]))

        upgrade_cmd = suggested_upgrade_command(
            proj_path, ecosystems, bool(active_updates)
        )
        return {
            "name": rel_name,
            "display_name": proj_path.name if is_subproject else rel_name,
            "group": group,
            "policy": proj_policy,
            "commit_branch": commit_branch,
            # Never for a repository where only the guest branch may get commits.
            "merge_into": ""
            if commit_branch or is_subproject
            else update_policy["merge"].get(rel_name, ""),
            "path": str(proj_path),
            "is_subproject": is_subproject,
            "ecosystems": ecosystems,
            "branch": git_info["branch"],
            "dirty_count": dirty_count,
            "ahead_count": git_info["ahead_count"],
            "last_commit": git_info["last_commit"],
            "is_dormant": dormant,
            "reclaimable_dirs": reclaim_dirs,
            "reclaimable_bytes": reclaim_bytes,
            "security_verdict": sec_verdict,
            "security_note": sec_why,
            "secrets_count": int(t_row["secrets"])
            if t_row.get("secrets", "").isdigit()
            else 0,
            "security_update_count": sum(
                1 for u in active_updates if u["kind"] == "security"
            ),
            "routine_update_count": sum(
                1 for u in active_updates if u["kind"] != "security"
            ),
            "safe_update_count": safe_count,
            "review_update_count": review_count,
            "breaking_update_count": breaking_count,
            "waiting_update_count": waiting_count,
            "smoke_test_command": " ".join(smoke_test_cmd),
            "updates": merged_updates,
            "upgrade_command": upgrade_cmd,
            "update_check_note": update_note,
        }

    with ThreadPoolExecutor(max_workers=6) as pool:
        projects = list(pool.map(inspect_one, discovered))
    if cache_sizes_path is not None and cache_store is not None and cache_dirty[0]:
        _save_cache_sizes(cache_sizes_path, cache_store, cache_now)

    def group_rank(g: str) -> tuple[int, str]:
        try:
            return (GROUP_ORDER.index(g), g)
        except ValueError:
            return (len(GROUP_ORDER), g)

    projects.sort(
        key=lambda p: (
            group_rank(p["group"]),
            -p["security_update_count"],
            -len(p["updates"]),
            p["name"].lower(),
        )
    )

    groups_summary: list[dict[str, Any]] = []
    by_group: dict[str, list[dict[str, Any]]] = {}
    for p in projects:
        by_group.setdefault(p["group"], []).append(p)
    for g in sorted(by_group, key=group_rank):
        items = by_group[g]
        groups_summary.append(
            {
                "name": g,
                "project_count": len(items),
                "projects_with_updates": sum(1 for i in items if _actionable(i)),
                "security_updates": sum(i["security_update_count"] for i in items),
                "routine_updates": sum(i["routine_update_count"] for i in items),
                "dirty_projects": sum(1 for i in items if i["dirty_count"] > 0),
            }
        )

    return {
        "dev_root": str(dev_root),
        "checked_live_updates": check_updates,
        "total_projects": len(projects),
        "projects_with_updates": sum(1 for p in projects if _actionable(p)),
        # What `remediate.py update-all` (max risk "review") would apply: auto policy, not breaking.
        "update_all_count": sum(
            1
            for p in projects
            if p["policy"] == "auto"
            for u in _actionable(p)
            if u.get("risk") != "breaking"
        ),
        "total_security_updates": sum(p["security_update_count"] for p in projects),
        "total_routine_updates": sum(p["routine_update_count"] for p in projects),
        "total_safe_updates": sum(p["safe_update_count"] for p in projects),
        "groups": groups_summary,
        "projects": projects,
    }


def render_text_overview(data: dict[str, Any]) -> str:
    lines = [
        f"Sjel Projects & Packages ({data['total_projects']} projects · "
        f"{data['projects_with_updates']} with updates · "
        f"{data['total_security_updates']} security / {data['total_routine_updates']} routine)",
        "",
    ]
    by_group: dict[str, list[dict[str, Any]]] = {}
    for p in data["projects"]:
        by_group.setdefault(p["group"], []).append(p)

    for g in data["groups"]:
        g_name = g["name"]
        lines.append(f"## {g_name} ({g['project_count']})")
        for p in by_group.get(g_name, []):
            stack = ", ".join(p["ecosystems"]) if p["ecosystems"] else "misc"
            dirty = f" · {p['dirty_count']} dirty" if p["dirty_count"] else ""
            verdict = (
                f" · verdict:{p['security_verdict']}" if p["security_verdict"] else ""
            )
            upd_count = len(p["updates"])
            upd_label = f" · {counted(upd_count, 'update')}" if upd_count else ""
            lines.append(
                f"- {p['name']} [{stack}] ({p['branch'] or 'local'}{dirty}{verdict}{upd_label})"
            )
            for u in p["updates"][:5]:
                tag = "SEC" if u["kind"] == "security" else u["ecosystem"]
                lines.append(
                    f"    [{tag}] {u['package']}: {u['current']} -> {u['latest']}"
                )
            if len(p["updates"]) > 5:
                lines.append(f"    ... +{len(p['updates']) - 5} more")
            if p["upgrade_command"]:
                lines.append(f"    cmd: {p['upgrade_command']}")
        lines.append("")
    return "\n".join(lines).rstrip() + "\n"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--dev-root", type=Path, default=DEFAULT_DEV_ROOT)
    parser.add_argument("--security-dir", type=Path, default=DEFAULT_SECURITY_DIR)
    parser.add_argument("--groups-config", type=Path, default=DEFAULT_GROUPS_CONFIG)
    parser.add_argument("--group", default="", help="Filter to one group name")
    parser.add_argument(
        "--publish-queue",
        action="store_true",
        help="Refresh the local package decision snapshot",
    )
    parser.add_argument(
        "--check-updates",
        action="store_true",
        help="Query bun/npm for routine outdated libraries",
    )
    parser.add_argument(
        "--refresh-caches",
        action="store_true",
        help="Ignore cached build/dependency directory sizes and rescan disk",
    )
    parser.add_argument("--json", action="store_true", dest="as_json")
    args = parser.parse_args()

    if args.publish_queue and args.group:
        parser.error("--publish-queue needs all projects")
    try:
        overview = build_projects_overview(
            dev_root=args.dev_root,
            security_dir=args.security_dir,
            groups_config=args.groups_config,
            check_updates=args.check_updates,
            group_filter=args.group,
            refresh_caches=args.refresh_caches,
        )
        if args.publish_queue and args.security_dir.is_dir():
            with report_lock(args.security_dir):
                published = publish_decisions(
                    args.security_dir,
                    read_json(args.security_dir / "scan.json"),
                    overview=overview,
                )
            if not published:
                print(
                    "No decision snapshot for the current scan. Run scan.py first.",
                    file=sys.stderr,
                )
        if args.as_json:
            print(json.dumps(overview, indent=2))
        else:
            print(render_text_overview(overview), end="")
    except Exception as exc:
        print(json.dumps({"error": str(exc)}), file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
