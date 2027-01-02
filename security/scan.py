"""Scan my repositories, installed software, and macOS posture for the vault dashboard.

Scanners:
- grype: known vulnerabilities in dependencies and compiled binaries. CycloneDX output gives
  both component count and vulnerabilities in one run (https://github.com/anchore/grype).
  A component count of 0 means "nothing scannable", not "clean".
- osv-scanner (optional): OpenSSF MAL-* malicious-package advisories and lockfile vulns
  (https://github.com/google/osv-scanner).
- gitleaks: secrets in git history (and local dotfiles). Always run with --redact, so no
  secret value enters a file or the terminal (https://github.com/gitleaks/gitleaks).
- spctl + codesign: Gatekeeper verdict, Team ID, Hardened Runtime, and risky entitlements.
- Local checks (checks.py, triage.py): install hooks, non-registry deps, build.rs exec/net,
  missing lockfiles, unpinned GitHub Actions & npx/uvx runners, package-manager guardrails,
  credential file permissions, LaunchAgents/Daemons inventory, exposed listening sockets,
  CISA KEV enrichment, scan-to-scan diffing, and Security.md verdict expiry/drift.

Usage: uv run scan.py [--only repos|apps|installed|posture] [--target PATH] [--out DIR] [--offline]
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import functools
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from typing import Any
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict, dataclass, field, fields
from pathlib import Path

from checks import (
    PersistenceItem,
    PostureIssue,
    SupplyChainIssue,
    check_git_hooks,
    check_macos_posture,
    check_homebrew_taps,
    check_pkg_manager_hygiene,
    check_sensitive_file_perms,
    check_stale_firewall_rules,
    BTM_SKIPPED_NOTE,
    collect_btm_persistence,
    collect_exposed_listeners,
    collect_persistence,
    inspect_app_signing,
    scan_agent_configs,
    scan_target_supply_chain,
)
from projects_overview import build_projects_overview
from report import (
    OSV_NO_PACKAGES,
    OSV_UNAVAILABLE,
    SCOPES,
    coverage,
    publish_decisions,
    report_lock,
    publish_json,
    read_json,
    scan_gap,
)
from report_paths import DEFAULT_SECURITY_DIR, DEFAULT_VAULT, notes_for
from triage import (
    advisory_ids,
    brew_outdated_formulae,
    build_digest,
    check_verdicts,
    compute_delta,
    compute_priority,
    load_decision_memory,
    load_kev,
    load_previous_snapshot,
    parse_osv_json,
    render_digest_markdown,
)

HOME = Path.home()
DEVELOPER = HOME / "Developer"

# Build output holds copies of dependencies and, in Xcode's case, the build environment.
# Lockfiles in the source tree already describe the dependencies.
GRYPE_EXCLUDES = ["**/.build/**", "**/target/**", "**/DerivedData/**", "**/.git/**"]
OSV_EXCLUDES = [".git", "target", ".build", "DerivedData"]
# Installed Ruby gems ship their own development Gemfile.lock. The installed gem versions
# come from specifications/*.gemspec; these lockfiles never load, and upgrading cannot fix them.
INSTALLED_GRYPE_EXCLUDES = ["**/gems/*/Gemfile.lock"]

# Installed software outside any repository: (name, kind, path).
INSTALLED = [
    ("homebrew", "brew", Path("/opt/homebrew/Cellar")),
    ("homebrew-caskroom", "cask", Path("/opt/homebrew/Caskroom")),
    ("npm-global", "npm", Path("/opt/homebrew/lib/node_modules")),
    ("pi-packages", "pi", HOME / ".pi/agent/packages"),
    ("pi-npm", "pi", HOME / ".pi/agent/npm"),
    ("uv-tools", "uv", HOME / ".local/share/uv/tools"),
    ("local-bin", "bin", HOME / ".local/bin"),
    ("go-bin", "go", HOME / "go/bin"),
    ("cargo-bin", "cargo", HOME / ".cargo/bin"),
    ("rex-server", "app", HOME / "Library/Application Support/com.superlogical.rex"),
    ("obsidian-plugins", "plugin", DEFAULT_VAULT / ".obsidian/plugins"),
    ("vscode-extensions", "plugin", HOME / ".vscode/extensions"),
    ("cursor-extensions", "plugin", HOME / ".cursor/extensions"),
]

DOTFILE_SECRET_TARGETS = [
    HOME / ".zshenv",
    HOME / ".zshrc",
    HOME / ".zprofile",
]

SEVERITIES = ["critical", "high", "medium", "low", "unknown"]
PRIORITIES = ["urgent", "review", "low"]


@dataclass
class Target:
    name: str
    kind: str  # repo, app, brew, cask, npm, pi, uv, bin, go, cargo, plugin
    path: str
    visibility: str = ""  # repos: public, private, local
    gatekeeper: str = ""  # apps: notarized, developer-id, rejected, ...
    components: int = 0
    critical: int = 0
    high: int = 0
    medium: int = 0
    low: int = 0
    unknown: int = 0
    secrets: int = -1  # -1: not scanned
    error: str = ""
    version: str = ""
    team_id: str = ""
    hardened_runtime: str = ""
    risky_entitlements: str = ""
    supply_chain_issues: int = 0


def add_error(target: Target, text: str) -> None:
    """Note a scanner error. An earlier error of another scanner stays."""
    target.error = f"{target.error} {text}".strip()


@dataclass
class Finding:
    target: str
    package: str
    version: str
    vuln: str
    severity: str
    fixed_in: str
    epss: str
    url: str
    source: str = "grype"
    kev: bool = False
    malicious: bool = False
    priority: str = "low"
    location: str = ""
    extra_locations: str = ""
    aliases: str = ""

    def locations(self) -> list[str]:
        return ([self.location] if self.location else []) + json.loads(
            self.extra_locations or "[]"
        )

    def set_locations(self, paths: list[str]) -> None:
        unique = list(dict.fromkeys(paths))
        if unique:
            self.location = unique[0]
            self.extra_locations = json.dumps(unique[1:]) if len(unique) > 1 else ""


@dataclass
class Leak:
    repo: str
    visibility: str
    rule: str
    file: str
    line: int
    commit: str
    date: str


@dataclass
class Result:
    target: Target
    findings: list[Finding] = field(default_factory=list)
    leaks: list[Leak] = field(default_factory=list)
    supply_chain: list[SupplyChainIssue] = field(default_factory=list)
    posture: list[PostureIssue] = field(default_factory=list)


# The scanners are Go programs that start one thread per core. With 4 parallel jobs, one
# gitleaks run on a large history used 9 cores. Cap each scanner at 2 threads and clamp it
# to utility QoS, so macOS gives the foreground apps priority.
HEAVY_SCANNERS = {"gitleaks", "grype", "osv-scanner"}
SCANNER_THREADS = "2"
_TASKPOLICY = shutil.which("taskpolicy")
# main() updates the grype database once per scan. Without this, every grype call checks
# the update listing again, which cost up to 3 s per target.
GRYPE_NO_UPDATE_CHECK = {
    "GRYPE_DB_AUTO_UPDATE": "false",
    "GRYPE_CHECK_FOR_APP_UPDATE": "false",
}


def run(cmd: list[str], timeout: int = 900) -> subprocess.CompletedProcess:
    env = None
    if Path(cmd[0]).name in HEAVY_SCANNERS:
        env = {**os.environ, "GOMAXPROCS": SCANNER_THREADS}
        if Path(cmd[0]).name == "grype" and cmd[1:2] != ["db"]:
            env.update(GRYPE_NO_UPDATE_CHECK)
        if _TASKPOLICY:
            cmd = [_TASKPOLICY, "-c", "utility", *cmd]
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env)


def require(tool: str) -> str:
    path = shutil.which(tool)
    if not path:
        sys.exit(
            f"ERROR: {tool} is not installed. Install it with: brew install {tool}"
        )
    return path


# --- discovery ---------------------------------------------------------------------------


def discover_repos(dev_root: Path = DEVELOPER) -> list[Target]:
    """Every git repository under ~/Developer, to depth 3, bare repositories included."""
    repos: list[Target] = []
    if not dev_root.is_dir():
        return repos
    for root, dirs, _files in os.walk(dev_root):
        depth = Path(root).relative_to(dev_root).parts
        if ".git" in dirs or (root.endswith(".git") and Path(root, "HEAD").exists()):
            repos.append(
                Target(
                    name=str(Path(root).relative_to(dev_root)), kind="repo", path=root
                )
            )
            dirs[:] = []
            continue
        dirs[:] = [d for d in dirs if not d.startswith(".") or d.endswith(".git")]
        dirs[:] = [d for d in dirs if d not in ("node_modules", "target", "build")]
        if len(depth) >= 3:
            dirs[:] = []
    return sorted(repos, key=lambda t: t.name)


def select_repos(repos: list[Target], paths: list[Path]) -> list[Target]:
    """Return the repositories that contain one of `paths` (a repo root or a subproject)."""
    wanted = [p.resolve() for p in paths]
    selected = []
    for repo in repos:
        root = Path(repo.path).resolve()
        if any(p == root or root in p.parents for p in wanted):
            selected.append(repo)
    return selected


def discover_apps() -> list[Target]:
    apps = []
    for base in (Path("/Applications"), HOME / "Applications"):
        if base.is_dir():
            apps += [
                Target(name=p.stem, kind="app", path=str(p))
                for p in sorted(base.glob("*.app"))
            ]
    return apps


def discover_installed() -> list[Target]:
    return [Target(name=n, kind=k, path=str(p)) for n, k, p in INSTALLED if p.exists()]


# --- repository visibility ---------------------------------------------------------------

_GITHUB = re.compile(r"github\.com[:/]([^/\s]+/[^/\s]+?)(?:\.git)?/?$")
VISIBILITY_CACHE = HOME / ".local/state/sjel/security/repo-visibility.json"
VISIBILITY_TTL_SECONDS = 24 * 3600
_KNOWN_VISIBILITIES = frozenset({"public", "private", "internal"})
_VISIBILITY_LOCK = threading.Lock()


def _load_visibility_cache(
    cache_path: Path = VISIBILITY_CACHE,
) -> dict[str, dict[str, Any]]:
    raw = read_json(cache_path)
    return {
        k.lower(): v
        for k, v in raw.items()
        if isinstance(k, str)
        and isinstance(v, dict)
        and v.get("visibility") in _KNOWN_VISIBILITIES
        and isinstance(v.get("ts"), (int, float))
    }


def _save_visibility_cache(
    data: dict[str, dict[str, Any]],
    cache_path: Path = VISIBILITY_CACHE,
    *,
    now: float | None = None,
) -> None:
    now_ts = time.time() if now is None else now
    cutoff = now_ts - 7 * VISIBILITY_TTL_SECONDS
    fresh = {k: v for k, v in data.items() if float(v.get("ts", 0)) >= cutoff}
    try:
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        publish_json(cache_path, fresh)
    except OSError:
        pass


def _github_slug(repo: Path) -> str | None:
    remote = run(["git", "-C", str(repo), "remote", "get-url", "origin"])
    match = _GITHUB.search(remote.stdout.strip())
    if remote.returncode != 0 or not match:
        return None
    return match.group(1)


def _prefetch_github_visibilities(
    repos: list[Target],
    cache: dict[str, dict[str, Any]],
    *,
    now: float,
    ttl: int = VISIBILITY_TTL_SECONDS,
) -> bool:
    """Batch-fetch GitHub visibility via one `gh repo list` call when uncached repos exist."""
    if not repos or not shutil.which("gh"):
        return False
    need_fetch = False
    for target in repos:
        slug = _github_slug(Path(target.path))
        if not slug:
            continue
        entry = cache.get(slug.lower())
        if not entry or (now - float(entry.get("ts", 0))) >= ttl:
            need_fetch = True
            break
    if not need_fetch:
        return False
    res = run(
        ["gh", "repo", "list", "--limit", "1000", "--json", "nameWithOwner,visibility"],
        timeout=30,
    )
    if res.returncode != 0 or not res.stdout.strip():
        return False
    try:
        items = json.loads(res.stdout)
    except ValueError:
        return False
    if not isinstance(items, list):
        return False
    updated = False
    for item in items:
        if not isinstance(item, dict):
            continue
        name = str(item.get("nameWithOwner", "")).strip().lower()
        vis = str(item.get("visibility", "")).strip().lower()
        if name and vis in _KNOWN_VISIBILITIES:
            cache[name] = {"visibility": vis, "ts": now}
            updated = True
    return updated


def visibility(
    repo: Path,
    offline: bool = False,
    *,
    cache: dict[str, dict[str, Any]] | None = None,
    cache_path: Path | None = None,
    ttl: int = VISIBILITY_TTL_SECONDS,
    now: float | None = None,
    dirty_flag: list[bool] | None = None,
) -> str:
    slug = _github_slug(repo)
    if not slug:
        return "local"
    now_ts = time.time() if now is None else now
    key = slug.lower()
    own_cache = cache is None
    path = cache_path or VISIBILITY_CACHE
    store = _load_visibility_cache(path) if own_cache else cache
    if store is not None:
        with _VISIBILITY_LOCK:
            entry = store.get(key)
        if (
            entry is not None
            and entry.get("visibility") in _KNOWN_VISIBILITIES
            and (now_ts - float(entry.get("ts", 0))) < ttl
        ):
            return str(entry["visibility"])
    if offline or not shutil.which("gh"):
        return "unknown"
    res = run(
        [
            "gh",
            "repo",
            "view",
            slug,
            "--json",
            "visibility",
            "-q",
            ".visibility",
        ]
    )
    vis = res.stdout.strip().lower() or "unknown"
    if vis in _KNOWN_VISIBILITIES and store is not None:
        with _VISIBILITY_LOCK:
            store[key] = {"visibility": vis, "ts": now_ts}
        if dirty_flag is not None:
            dirty_flag[0] = True
        if own_cache:
            _save_visibility_cache(store, path, now=now_ts)
    return vis


# --- scanners ----------------------------------------------------------------------------


# Components that name a toolchain, not installed code, by purl type. Every Flutter iOS app's
# Podfile.lock lists the `Flutter` pod as 1.0.0, and a pubspec.lock `sdks:` section lists the minimum
# Flutter and Dart versions. Advisories for these concern the installed SDK, which no lockfile records.
TOOLCHAIN_PLACEHOLDERS = {"cocoapods": {"flutter"}, "pub": {"flutter", "dart"}}


def is_toolchain_placeholder(purl: str) -> bool:
    kind, _, rest = purl.removeprefix("pkg:").partition("/")
    name = rest.split("@", 1)[0].split("?", 1)[0].rsplit("/", 1)[-1]
    return name.lower() in TOOLCHAIN_PLACEHOLDERS.get(kind.lower(), set())


def active_lockfiles(target: Target, findings: list[Finding]) -> list[Finding]:
    """Discard only paths Cargo confirms belong to a different workspace lockfile."""
    if target.kind != "repo":
        return findings
    root = Path(target.path).resolve()

    @functools.cache
    def ignored(location: str) -> bool:
        if Path(location).name != "Cargo.lock":
            return False
        manifest = (root / location).with_name("Cargo.toml").resolve()
        if (
            manifest.parent == root
            or not manifest.is_relative_to(root)
            or not manifest.is_file()
        ):
            return False
        # Pass the manifest explicitly. Do not start Cargo inside the scanned project.
        try:
            result = subprocess.run(
                [
                    "cargo",
                    "locate-project",
                    "--workspace",
                    "--frozen",
                    "--message-format",
                    "plain",
                    "--manifest-path",
                    str(manifest),
                ],
                cwd=Path(__file__).parent,
                capture_output=True,
                text=True,
                timeout=10,
            )
        except (OSError, subprocess.SubprocessError):
            return False
        workspace = Path(result.stdout.strip())
        return (
            result.returncode == 0
            and workspace.name == "Cargo.toml"
            and workspace.is_relative_to(root)
            and workspace != manifest
        )

    kept = []
    for finding in findings:
        paths = finding.locations()
        active = [p for p in paths if not ignored(p)]
        if paths and not active:
            continue
        if active != paths:
            finding.set_locations(active)
        kept.append(finding)
    return kept


def nested_worktrees(target: Target) -> list[str]:
    """Linked worktrees inside a repository, relative to it. Each is a second checkout of the same project."""
    if target.kind != "repo" or not Path(target.path, ".git/worktrees").is_dir():
        return []
    try:
        res = subprocess.run(
            ["git", "-C", target.path, "worktree", "list", "--porcelain", "-z"],
            capture_output=True,
            text=True,
            timeout=10,
        )
    except (OSError, subprocess.SubprocessError):
        return []
    root = Path(target.path).resolve()
    paths = [
        Path(line.removeprefix("worktree ")).resolve()
        for line in res.stdout.split("\0")
        if line.startswith("worktree ")
    ]
    return [str(p.relative_to(root)) for p in paths if root in p.parents]


def grype(target: Target) -> list[Finding]:
    cmd = ["grype", f"dir:{target.path}", "-o", "cyclonedx-json", "-q"]
    excludes = GRYPE_EXCLUDES + (
        INSTALLED_GRYPE_EXCLUDES if target.kind != "repo" else []
    )
    excludes = excludes + [f"./{path}/**" for path in nested_worktrees(target)]
    for pattern in excludes:
        cmd += ["--exclude", pattern]
    try:
        res = run(cmd)
    except subprocess.TimeoutExpired:
        add_error(target, "grype timed out")
        return []
    if res.returncode != 0:
        lines = res.stderr.strip().splitlines()
        add_error(target, (lines or ["grype failed"])[-1][:200])
        return []
    bom = json.loads(res.stdout or "{}")
    components = {c.get("bom-ref"): c for c in bom.get("components", [])}
    target.components = len(components)
    findings = []
    for vuln in bom.get("vulnerabilities", []):
        severity = next(
            (r["severity"] for r in vuln.get("ratings", []) if r.get("severity")),
            "unknown",
        ).lower()
        if severity not in SEVERITIES:
            severity = "unknown"
        epss = next(
            (
                str(r["score"])
                for r in vuln.get("ratings", [])
                if r.get("source", {}).get("name") == "FIRST"
            ),
            "",
        )
        url = next((a["url"] for a in vuln.get("advisories", []) if a.get("url")), "")
        vid, aliases = advisory_ids(
            vuln.get("id", ""),
            [ref.get("id", "") for ref in vuln.get("references", [])],
        )
        for affect in vuln.get("affects", []):
            comp = components.get(affect.get("ref"), {})
            if is_toolchain_placeholder(comp.get("purl", "")):
                continue
            fixed = [
                v.get("range", "")
                for v in affect.get("versions", [])
                if v.get("status") == "unaffected"
            ]
            finding = Finding(
                target=attribute(target, comp),
                package=comp.get("name", affect.get("ref", "")),
                version=comp.get("version", ""),
                vuln=vid,
                aliases=aliases,
                severity=severity,
                fixed_in=";".join(fixed),
                epss=epss,
                url=url,
                source="grype",
                malicious=vid.startswith("MAL-"),
            )
            finding.set_locations(component_locations(comp))
            findings.append(finding)
    return merge_findings(active_lockfiles(target, findings), [])


def osv_scan(target: Target, offline: bool = False) -> list[Finding]:
    """Run osv-scanner to catch OpenSSF MAL-* advisories and lockfile vulns."""
    if not shutil.which("osv-scanner"):
        add_error(target, OSV_UNAVAILABLE)
        return []
    cmd = [
        "osv-scanner",
        "scan",
        "source",
        "--recursive",
        "--format",
        "json",
        "--verbosity",
        "error",
        "--allow-no-lockfiles",
    ]
    if offline:
        cmd.append("--offline")
    # osv-scanner resolves a relative path against the current folder, so name the full path.
    worktrees = [str(Path(target.path, path)) for path in nested_worktrees(target)]
    for excl in OSV_EXCLUDES + worktrees:
        cmd += ["--x-exclude", excl]
    cmd.append(target.path)
    try:
        res = run(cmd, timeout=300)
    except subprocess.TimeoutExpired:
        add_error(target, "OSV timed out")
        return []
    except (OSError, subprocess.SubprocessError):
        add_error(target, "OSV failed")
        return []
    if (
        res.returncode == 128
    ):  # no packages: not evidence that an earlier advisory disappeared
        add_error(target, OSV_NO_PACKAGES)
        return []
    try:
        valid = isinstance(json.loads(res.stdout).get("results"), list)
    except (ValueError, AttributeError):
        valid = False
    if res.returncode not in (0, 1) or not valid:
        add_error(target, "OSV incomplete")
        if not valid:
            return []
    findings = [
        Finding(**row)
        for row in parse_osv_json(target.name, res.stdout, Path(target.path))
    ]
    if res.returncode == 1 and not findings:
        add_error(target, "OSV results unreadable")
    return active_lockfiles(target, findings)


def merge_findings(primary: list[Finding], secondary: list[Finding]) -> list[Finding]:
    """Merge grype and OSV findings, keeping grype's EPSS while preserving MAL-* flags."""
    findings = primary + secondary
    # OSV can supply the CVE for a GHSA that grype reports under its original ID.
    canonical = {
        (f.target, f.package, f.version, alias): f.vuln
        for f in findings
        if f.vuln.startswith("CVE-")
        for alias in f.aliases.split()
        if alias.startswith("GHSA-")
    }
    merged: dict[tuple[str, str, str, str], Finding] = {}
    for f in findings:
        package = (f.target, f.package, f.version)
        if cve := canonical.get((*package, f.vuln)):
            f.vuln, f.aliases = advisory_ids(cve, [f.vuln, *f.aliases.split()])
        key = (*package, f.vuln)
        if key in merged:
            existing = merged[key]
            existing.aliases = " ".join(
                sorted(set(existing.aliases.split() + f.aliases.split()))
            )
            if SEVERITIES.index(f.severity) < SEVERITIES.index(existing.severity):
                existing.severity = f.severity
            if not existing.epss:
                existing.epss = f.epss
            if f.malicious:
                existing.malicious = True
            if not existing.fixed_in and f.fixed_in:
                existing.fixed_in = f.fixed_in
            existing.set_locations(existing.locations() + f.locations())
        else:
            merged[key] = f
    return list(merged.values())


def component_locations(component: dict) -> list[str]:
    """Relative paths from all catalogers that identified this component."""
    paths = []
    for prop in component.get("properties", []):
        name = prop.get("name", "")
        if name.startswith("syft:location:") and name.endswith(":path"):
            val = str(prop.get("value", "")).lstrip("/")
            if val:
                paths.append(val)
    return paths


def attribute(target: Target, component: dict) -> str:
    """For the Homebrew Cellar, name the formula that holds the component."""
    if target.kind != "brew":
        return target.name
    for prop in component.get("properties", []):
        if prop.get("name", "").startswith("syft:location:") and prop["name"].endswith(
            ":path"
        ):
            parts = Path(prop["value"]).parts
            if len(parts) > 1:
                return f"brew/{parts[1]}"
    return target.name


# Time for one repository per scan. A larger history continues in the next scan.
GITLEAKS_SECONDS = 900
GITLEAKS_COMMITS = 25
GITLEAKS_CACHE = HOME / ".cache/sjel-security/gitleaks"
# Fields kept from a gitleaks finding. --redact already removes the match; the cache keeps
# no author or e-mail either.
_LEAK_FIELDS = ("RuleID", "File", "StartLine", "Commit", "Date")


def _ref_tips(repo: str) -> list[str] | None:
    """Commit IDs of all refs and HEAD. Equal tips mean no new history since the last scan."""
    res = run(["git", "-C", repo, "for-each-ref", "--format=%(objectname)"], timeout=60)
    if res.returncode != 0:
        return None
    head = run(["git", "-C", repo, "rev-parse", "--verify", "-q", "HEAD"], timeout=60)
    return sorted(set(res.stdout.split()) | set(head.stdout.split()))


def _commits_exist(repo: str, tips: list[str]) -> bool:
    res = subprocess.run(
        ["git", "-C", repo, "cat-file", "--batch-check"],
        input="\n".join(tips) + "\n",
        capture_output=True,
        text=True,
        timeout=60,
    )
    return res.returncode == 0 and "missing" not in res.stdout


def _new_commits(repo: str, old_tips: list[str]) -> list[list[str]] | None:
    """[commit, *parents] of each commit that `old_tips` do not contain, parents first."""
    cmd = ["git", "-C", repo, "rev-list", "--all", "--topo-order", "--reverse"]
    res = run([*cmd, "--parents", "--not", *old_tips], timeout=120)
    return None if res.returncode else [ln.split() for ln in res.stdout.splitlines()]


def _run_gitleaks(path: str, log_opts: str, timeout: float) -> list[dict] | None:
    with tempfile.TemporaryDirectory() as tmp:
        report = Path(tmp, "report.json")
        cmd = [
            "gitleaks",
            "git",
            "--redact",
            "--no-banner",
            "-l",
            "error",
            "-f",
            "json",
            "-r",
            str(report),
            "--log-opts",
            log_opts,
            path,
        ]
        res = run(cmd, timeout=timeout)
        # gitleaks also exits with 0 when its `git log` fails. Only its error log shows that.
        if res.returncode not in (0, 1) or res.stderr.strip():
            return None
        data = json.loads(report.read_text() or "[]") if report.exists() else []
    return [{k: d.get(k, "") for k in _LEAK_FIELDS} for d in data]


def _new_leaks(target: Target, log_opts: str, timeout: float) -> list[dict] | None:
    """Run gitleaks on a repository. A failure becomes the target's error and returns None."""
    try:
        leaks = _run_gitleaks(target.path, log_opts, timeout)
    except subprocess.TimeoutExpired:
        add_error(target, "gitleaks timed out")
        return None
    except (OSError, ValueError):
        leaks = None
    if leaks is None:
        add_error(target, "gitleaks failed")
    return leaks


def gitleaks(
    target: Target,
    cache_dir: Path | None = None,
    tool_version: str = "",
    force_full: bool = False,
) -> list[Leak]:
    """Scan git history for secrets. Rescan only the commits added since the cached scan.

    The commits go to gitleaks in slices, parents first, and the cache is saved after each one.
    A scan that runs out of time continues there the next time. Until then the target has an error.

    The cache key is the set of ref tips. If an old tip is gone (rewritten history or gc),
    the cache is discarded and the full history is scanned again.
    """
    cache_dir = cache_dir or GITLEAKS_CACHE
    cache_file = cache_dir / (
        hashlib.sha256(target.path.encode()).hexdigest()[:20] + ".json"
    )
    tips = _ref_tips(target.path)
    cached: dict = {}
    if tips is not None and cache_file.is_file() and not force_full:
        try:
            cached = json.loads(cache_file.read_text())
        except (OSError, json.JSONDecodeError):
            cached = {}
        if cached.get("version") != tool_version:
            cached = {}

    old_tips = cached.get("tips") or []
    if old_tips and not _commits_exist(target.path, old_tips):
        cached, old_tips = {}, []
    data = cached.get("leaks", [])

    def save(scanned: list[str]) -> None:
        cache_dir.mkdir(parents=True, exist_ok=True)
        cache_file.write_text(
            json.dumps(
                {
                    "path": target.path,
                    "version": tool_version,
                    "tips": scanned,
                    "leaks": data,
                }
            )
        )

    if tips is None or old_tips != tips:
        commits = None if tips is None else _new_commits(target.path, old_tips)
        if commits is None:
            add_error(target, "gitleaks failed")
            return []
        deadline = time.monotonic() + GITLEAKS_SECONDS
        # The scanned commits that are no parent of a scanned commit. `--not` them leaves the rest.
        heads = set(old_tips)
        for start in range(0, len(commits), GITLEAKS_COMMITS):
            part = commits[start : start + GITLEAKS_COMMITS]
            new = _new_leaks(
                target,
                " ".join(["--no-walk=unsorted", *(commit for commit, *_ in part)]),
                max(deadline - time.monotonic(), 1),
            )
            if new is None:
                return []
            data = data + new
            for commit, *parents in part:
                heads.add(commit)
                heads.difference_update(parents)
            save(sorted(heads))
        save(tips)
    target.secrets = len(data)
    # Keep where and when, never the match, the author or the e-mail address.
    return [
        Leak(
            repo=target.name,
            visibility=target.visibility,
            rule=d.get("RuleID", ""),
            file=d.get("File", ""),
            line=d.get("StartLine", 0),
            commit=d.get("Commit", "")[:10],
            date=d.get("Date", "")[:10],
        )
        for d in data
    ]


def gitleaks_dotfiles(paths: list[Path], failed: list[str] | None = None) -> list[Leak]:
    """Scan local shell dotfiles for plaintext secrets with --redact.

    `failed` receives the `~/name` of each file whose scan did not finish.
    """
    failed = [] if failed is None else failed
    leaks: list[Leak] = []
    existing = [p for p in paths if p.is_file()]
    if not existing:
        return leaks
    with tempfile.TemporaryDirectory() as tmp:
        for p in existing:
            report = Path(tmp, f"{p.name}.json")
            cmd = [
                "gitleaks",
                "dir",
                "--redact",
                "--no-banner",
                "-l",
                "error",
                "-f",
                "json",
                "-r",
                str(report),
                # gitleaks skips a symlink without an error. `shell/link` makes these files symlinks.
                str(p.resolve()),
            ]
            try:
                finished = run(cmd, timeout=60).returncode in (0, 1)
            except subprocess.TimeoutExpired:
                finished = False
            if not finished or not report.exists():
                failed.append(f"~/{p.name}")
                continue
            data = json.loads(report.read_text() or "[]")
            for d in data:
                leaks.append(
                    Leak(
                        repo="dotfiles",
                        visibility="local",
                        rule=d.get("RuleID", ""),
                        file=f"~/{p.name}",
                        line=d.get("StartLine", 0),
                        commit="working-tree",
                        date=dt.date.today().isoformat(),
                    )
                )
    return leaks


def gatekeeper(app: Path) -> str:
    res = run(["spctl", "-a", "-vv", "-t", "exec", str(app)], timeout=60)
    text = res.stderr
    if res.returncode != 0:
        return "rejected"
    source = re.search(r"source=(.+)", text)
    return source.group(1).strip().lower().replace(" ", "-") if source else "accepted"


# --- per target --------------------------------------------------------------------------


def scan(
    target: Target,
    offline: bool = False,
    gitleaks_version: str = "",
    rescan_secrets: bool = False,
    visibility_cache: dict[str, dict[str, Any]] | None = None,
    visibility_dirty: list[bool] | None = None,
) -> Result:
    result = Result(target)
    if target.kind == "repo":
        target.visibility = visibility(
            Path(target.path),
            offline=offline,
            cache=visibility_cache,
            dirty_flag=visibility_dirty,
        )
        result.leaks = gitleaks(
            target, tool_version=gitleaks_version, force_full=rescan_secrets
        )
        if not Path(target.path, "HEAD").exists():  # a bare repository has no work tree
            g_findings = grype(target)
            o_findings = osv_scan(target, offline=offline)
            result.findings = merge_findings(g_findings, o_findings)
            result.supply_chain = scan_target_supply_chain(
                target.name, Path(target.path), target.kind
            )
    else:
        if target.kind == "app" and target.path.endswith(".app"):
            app_path = Path(target.path)
            target.gatekeeper = gatekeeper(app_path)
            signing = inspect_app_signing(app_path)
            target.version = signing.version
            target.team_id = signing.team_id
            target.hardened_runtime = signing.hardened_runtime
            target.risky_entitlements = signing.risky_entitlements
            if signing.hardened_runtime == "no":
                result.posture.append(
                    PostureIssue(
                        category="app-signing",
                        severity="medium",
                        subject=target.name,
                        detail="Hardened Runtime not enabled",
                    )
                )
            if signing.risky_entitlements:
                sev = (
                    "high"
                    if any(
                        e in signing.risky_entitlements
                        for e in ("get-task-allow", "disable-library-validation")
                    )
                    else "medium"
                )
                result.posture.append(
                    PostureIssue(
                        category="app-signing",
                        severity=sev,
                        subject=target.name,
                        detail=f"risky entitlements: {signing.risky_entitlements}",
                    )
                )
        g_findings = grype(target)
        o_findings = (
            osv_scan(target, offline=offline)
            if target.kind in ("npm", "pi", "uv", "plugin")
            else []
        )
        result.findings = merge_findings(g_findings, o_findings)
        if target.kind in ("npm", "pi", "plugin"):
            result.supply_chain = scan_target_supply_chain(
                target.name, Path(target.path), target.kind
            )

    target.supply_chain_issues = len(result.supply_chain)
    for f in result.findings:
        if f.target == target.name:
            setattr(target, f.severity, getattr(target, f.severity) + 1)

    print(f"  {target.kind:6} {target.name}: {summary(target)}", file=sys.stderr)
    return result


def summary(t: Target) -> str:
    parts = [f"{t.components} components"]
    parts += [f"{getattr(t, s)} {s}" for s in SEVERITIES if getattr(t, s)]
    if t.secrets > 0:
        parts.append(f"{t.secrets} secrets")
    if t.supply_chain_issues > 0:
        parts.append(f"{t.supply_chain_issues} supply-chain")
    if t.error:
        parts.append(f"error: {t.error}")
    return ", ".join(parts)


# --- output ------------------------------------------------------------------------------


def write_csv(path: Path, rows: list, cls) -> None:
    names = list(cls.__dataclass_fields__)
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        staged = Path(tmp) / path.name
        with staged.open("w", newline="", encoding="utf-8") as fh:
            writer = csv.DictWriter(fh, fieldnames=names)
            writer.writeheader()
            writer.writerows(asdict(r) for r in rows)
        staged.replace(path)


def brew_version(formula: str, opt: Path = Path("/opt/homebrew/opt")) -> str:
    """The linked keg version, such as 1.17.0_1. A verdict can name it, so it ends on an upgrade."""
    link = opt / formula
    return link.resolve().name if link.is_symlink() else ""


def split_brew(results: list[Result]) -> list[Target]:
    """Turn the one Cellar scan into one row per formula that has a finding."""
    targets = []
    for r in results:
        if r.target.kind != "brew":
            targets.append(r.target)
            continue
        formulas: dict[str, Target] = {}
        for f in r.findings:
            t = formulas.get(f.target)
            if t is None:
                formula = f.target[5:]
                t = formulas[f.target] = Target(
                    name=f.target,
                    kind="brew",
                    path=f"{r.target.path}/{formula}",
                    version=brew_version(formula),
                )
            setattr(t, f.severity, getattr(t, f.severity) + 1)
        r.target.name = "homebrew (all)"
        for s in SEVERITIES:
            setattr(r.target, s, sum(getattr(t, s) for t in formulas.values()))
        targets.append(r.target)
        targets += sorted(formulas.values(), key=lambda t: t.name)
    return targets


SLOWEST_TARGETS = 5


def scan_timing(wall: float, seconds: dict[str, float]) -> dict[str, Any]:
    """Wall time of the target scan, summed target time and the slowest targets."""
    slowest = sorted(seconds.items(), key=lambda kv: -kv[1])[:SLOWEST_TARGETS]
    return {
        "wall_seconds": round(wall, 1),
        "target_seconds": round(sum(seconds.values()), 1),
        "slowest": [{"target": k, "seconds": v} for k, v in slowest],
    }


def _tool_version(cmd: list[str], json_key: str | None = None) -> str:
    if not shutil.which(cmd[0]):
        return ""
    try:
        out = run(cmd, timeout=15).stdout.strip()
        if json_key:
            return str(json.loads(out).get(json_key, "")) if out else ""
        return out.splitlines()[0] if out else ""
    except Exception:
        return ""


def _target_belongs_to_scope(kind: str, scope: str) -> bool:
    if scope == "repos":
        return kind == "repo"
    if scope == "apps":
        return kind == "app"
    if scope == "installed":
        return kind not in ("repo", "app")
    return False


def merge_partial_snapshot(
    prev: dict[str, list[dict[str, Any]]],
    curr: dict[str, list[dict[str, Any]]],
    only: str | None,
    scanned_names: set[str] | None = None,
) -> dict[str, list[dict[str, Any]]]:
    """Preserve unscanned categories from the previous snapshot when `--only` is set.

    `scanned_names` limits the replacement to these targets (`--target`); all other targets
    of the scope keep their previous rows.
    """
    if only is None:
        return curr

    merged: dict[str, list[dict[str, Any]]] = {}
    if only == "posture":
        merged["targets"] = list(prev.get("targets", []))
        merged["findings"] = list(prev.get("findings", []))
        # Preserve repo secrets; replace dotfile secrets.
        prev_repo_secrets = [
            s for s in prev.get("secrets", []) if s.get("repo") != "dotfiles"
        ]
        merged["secrets"] = prev_repo_secrets + list(curr.get("secrets", []))
        # Preserve non-agent-config supply-chain issues; replace agent-configs.
        prev_sc = [
            i
            for i in prev.get("supply_chain", [])
            if i.get("target") != "agent-configs"
        ]
        merged["supply_chain"] = prev_sc + list(curr.get("supply_chain", []))
        # Preserve app-signing posture issues; replace local posture checks.
        prev_app_posture = [
            i for i in prev.get("posture", []) if i.get("category") == "app-signing"
        ]
        merged["posture"] = prev_app_posture + list(curr.get("posture", []))
        merged["persistence"] = list(curr.get("persistence", []))
        return merged

    def replaced(t: dict[str, Any]) -> bool:
        if scanned_names is not None:
            return str(t.get("name", "")) in scanned_names
        return _target_belongs_to_scope(str(t.get("kind", "")), only)

    kept_targets = [t for t in prev.get("targets", []) if not replaced(t)]
    kept_target_names = {str(t.get("name", "")) for t in kept_targets}
    merged["targets"] = kept_targets + list(curr.get("targets", []))

    kept_findings = [
        f
        for f in prev.get("findings", [])
        if str(f.get("target", "")) in kept_target_names
    ]
    merged["findings"] = kept_findings + list(curr.get("findings", []))

    if only == "repos":
        kept_secrets = [
            s
            for s in prev.get("secrets", [])
            if s.get("repo") == "dotfiles"
            or (scanned_names is not None and s.get("repo") not in scanned_names)
        ]
        merged["secrets"] = kept_secrets + list(curr.get("secrets", []))
    else:
        merged["secrets"] = list(prev.get("secrets", []))

    kept_sc = [
        i
        for i in prev.get("supply_chain", [])
        if i.get("target") == "agent-configs"
        or str(i.get("target", "")) in kept_target_names
    ]
    merged["supply_chain"] = kept_sc + list(curr.get("supply_chain", []))

    if only == "apps":
        kept_posture = [
            i for i in prev.get("posture", []) if i.get("category") != "app-signing"
        ]
        merged["posture"] = kept_posture + list(curr.get("posture", []))
    else:
        merged["posture"] = list(prev.get("posture", []))

    merged["persistence"] = list(prev.get("persistence", []))
    return merged


def _rows_from_dicts(items: list[dict[str, Any]], cls: type) -> list[Any]:
    out = []
    for raw in items:
        kwargs: dict[str, Any] = {}
        for f in fields(cls):
            val = raw.get(f.name)
            if val is None:
                continue
            if isinstance(f.default, bool):
                kwargs[f.name] = (
                    val if isinstance(val, bool) else str(val).lower() == "true"
                )
            elif isinstance(f.default, int):
                try:
                    kwargs[f.name] = int(val)
                except (TypeError, ValueError):
                    kwargs[f.name] = f.default
            elif isinstance(f.default, float):
                try:
                    kwargs[f.name] = float(val)
                except (TypeError, ValueError):
                    kwargs[f.name] = f.default
            else:
                kwargs[f.name] = str(val)
        out.append(cls(**kwargs))
    return out


def keep_previous_rows(result: Result, prev: dict[str, list[dict[str, Any]]]) -> None:
    """Keep the last known rows of a repository whose scan did not finish.

    Without them a timeout looks like a clean result, and a known leak or advisory disappears.
    """
    target = result.target
    gap = scan_gap(target.error)
    if target.kind != "repo" or not gap:
        return

    def last(part: str, column: str, cls: type) -> list[Any]:
        kept = [r for r in prev.get(part, []) if r.get(column) == target.name]
        return _rows_from_dicts(kept, cls)

    if target.secrets < 0:
        result.leaks = last("secrets", "repo", Leak)
    if not re.sub(r"gitleaks (failed|timed out)", "", gap).strip():
        return  # only the secret scan failed
    known = {(f.package, f.version, f.vuln): f for f in result.findings}
    for f in last("findings", "target", Finding):
        if current := known.get((f.package, f.version, f.vuln)):
            current.set_locations(current.locations() + f.locations())
        elif f.severity in SEVERITIES:
            result.findings.append(f)
            setattr(target, f.severity, getattr(target, f.severity) + 1)
    if not result.supply_chain:
        result.supply_chain = last("supply_chain", "target", SupplyChainIssue)
        target.supply_chain_issues = len(result.supply_chain)


ONLY_CHOICES = SCOPES


def send_macos_notification(title: str, body: str) -> bool:
    """Deliver a concise macOS notification using argv (no AppleScript interpolation)."""
    script = "on run {t, b}\ndisplay notification b with title t\nend run"
    try:
        proc = subprocess.run(
            ["/usr/bin/osascript", "-e", script, title, body],
            capture_output=True,
            text=True,
            timeout=10,
        )
        return proc.returncode == 0
    except Exception:
        return False


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--only", choices=ONLY_CHOICES)
    parser.add_argument(
        "--dev-root",
        type=Path,
        default=DEVELOPER,
        help="Folder to discover repositories in",
    )
    parser.add_argument("--out", type=Path, default=DEFAULT_SECURITY_DIR)
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument(
        "--offline",
        action="store_true",
        help="Skip network DB updates, KEV fetch, and gh queries",
    )
    parser.add_argument(
        "--target",
        action="append",
        default=[],
        metavar="PATH",
        help="With --only repos: scan only the repository that contains PATH. Repeatable.",
    )
    parser.add_argument(
        "--rescan-secrets",
        action="store_true",
        help="Ignore the gitleaks cache and scan the full history of each repository",
    )
    parser.add_argument(
        "--notify-if-actionable",
        action="store_true",
        help="Send a macOS notification only when digest.should_notify is true (silent otherwise)",
    )
    parser.add_argument(
        "--skip-overview",
        action="store_true",
        help="Skip building projects_overview for decisions.json (when caller builds it next)",
    )
    args = parser.parse_args()
    if args.target and args.only != "repos":
        parser.error("--target needs --only repos")

    if args.only != "posture":
        for tool in ("grype", "gitleaks"):
            require(tool)
        if not args.offline:
            print("Updating the grype vulnerability database", file=sys.stderr)
            try:
                updated = run(["grype", "db", "update"]).returncode == 0
            except subprocess.TimeoutExpired:
                updated = False
            if not updated:
                print(
                    "WARNING: grype db update failed. The scan uses the installed database.",
                    file=sys.stderr,
                )

    kev_cves = load_kev(fetch=not args.offline)

    targets: list[Target] = []
    repo_paths: list[Path] = []
    scanned_names: set[str] | None = None
    if args.only in (None, "repos"):
        repos = discover_repos(args.dev_root)
        if args.target:
            repos = select_repos(repos, [Path(p).expanduser() for p in args.target])
            if not repos:
                sys.exit(
                    f"ERROR: no repository under {args.dev_root} contains {', '.join(args.target)}"
                )
            scanned_names = {r.name for r in repos}
        targets += repos
        repo_paths = [Path(r.path) for r in repos if not Path(r.path, "HEAD").exists()]
    if args.only in (None, "apps"):
        targets += discover_apps()
    if args.only in (None, "installed"):
        targets += discover_installed()

    # A version change discards the cache, because new rules can match old commits.
    gitleaks_version = _tool_version(["gitleaks", "version"])
    vis_now = time.time()
    vis_cache: dict[str, dict[str, Any]] | None = None
    vis_dirty = [False]
    repo_targets = [t for t in targets if t.kind == "repo"]
    if repo_targets:
        # Online, ask GitHub again: a cached "private" would hide a repository that became public.
        vis_cache = _load_visibility_cache(VISIBILITY_CACHE) if args.offline else {}
        if not args.offline and _prefetch_github_visibilities(
            repo_targets, vis_cache, now=vis_now
        ):
            vis_dirty[0] = True
    results: list[Result] = []
    seconds: dict[str, float] = {}

    def timed_scan(t: Target) -> Result:
        start = time.monotonic()
        try:
            kwargs: dict[str, Any] = {
                "offline": args.offline,
                "gitleaks_version": gitleaks_version,
                "rescan_secrets": args.rescan_secrets,
            }
            if vis_cache is not None and t.kind == "repo":
                kwargs["visibility_cache"] = vis_cache
                kwargs["visibility_dirty"] = vis_dirty
            result = scan(t, **kwargs)
        except (OSError, ValueError, subprocess.SubprocessError) as exc:
            # One target must not stop the others. The error marks its scan as incomplete.
            add_error(t, f"scan stopped: {type(exc).__name__}")
            result = Result(t)
        seconds[f"{t.kind}:{t.name}"] = round(time.monotonic() - start, 1)
        return result

    scan_started = time.monotonic()
    if targets:
        print(f"Scanning {len(targets)} targets", file=sys.stderr)
        with ThreadPoolExecutor(max_workers=args.jobs) as pool:
            results = list(pool.map(timed_scan, targets))
    if vis_cache is not None and vis_dirty[0]:
        _save_visibility_cache(vis_cache, VISIBILITY_CACHE, now=vis_now)
    timing = scan_timing(time.monotonic() - scan_started, seconds)
    print(
        f"Target scan took {timing['wall_seconds']} s. Slowest: "
        + ", ".join(f"{t['target']} {t['seconds']} s" for t in timing["slowest"]),
        file=sys.stderr,
    )

    # Load the previous snapshot before overwriting it: failed targets, partial `--only` runs
    # and delta.json need it.
    prev = load_previous_snapshot(args.out)
    for r in results:
        keep_previous_rows(r, prev)

    rows = split_brew(results)
    findings = [f for r in results for f in r.findings]
    for f in findings:
        f.kev = f.vuln in kev_cves or any(a in kev_cves for a in f.aliases.split())
        f.priority = compute_priority(
            f.severity, f.fixed_in, f.epss, f.kev, f.malicious
        )
    findings.sort(
        key=lambda f: (
            PRIORITIES.index(f.priority),
            SEVERITIES.index(f.severity),
            f.target,
            f.package,
        )
    )

    leaks = [leak for r in results for leak in r.leaks]
    supply_chain = [issue for r in results for issue in r.supply_chain]
    posture = [issue for r in results for issue in r.posture]
    persistence: list[PersistenceItem] = []
    btm_skipped = False
    failed_dotfiles: list[str] = []

    if args.only in (None, "posture"):
        print("Running local posture, hygiene, and persistence checks", file=sys.stderr)
        supply_chain += scan_agent_configs(HOME)
        posture += check_pkg_manager_hygiene(HOME)
        posture += check_sensitive_file_perms(HOME, repo_paths)
        posture += check_git_hooks(HOME, repo_paths)
        posture += check_macos_posture()
        posture += check_stale_firewall_rules()
        posture += check_homebrew_taps()
        posture += collect_exposed_listeners()
        btm = collect_btm_persistence()
        if btm is None:
            btm_skipped = True
            print(BTM_SKIPPED_NOTE, file=sys.stderr)
        persistence = collect_persistence(HOME) + (btm or [])
        if shutil.which("gitleaks"):
            leaks += gitleaks_dotfiles(DOTFILE_SECRET_TARGETS, failed_dotfiles)
            leaks += _rows_from_dicts(
                [
                    s
                    for s in prev.get("secrets", [])
                    if s.get("repo") == "dotfiles" and s.get("file") in failed_dotfiles
                ],
                Leak,
            )

    sev_order = {"high": 0, "medium": 1, "low": 2}
    supply_chain.sort(
        key=lambda i: (sev_order.get(i.severity, 3), i.target, i.category, i.location)
    )
    posture.sort(key=lambda i: (sev_order.get(i.severity, 3), i.category, i.subject))

    raw_curr = {
        "targets": [asdict(r) for r in rows],
        "findings": [asdict(f) for f in findings],
        "secrets": [asdict(leak) for leak in leaks],
        "supply_chain": [asdict(i) for i in supply_chain],
        "posture": [asdict(i) for i in posture],
        "persistence": [asdict(p) for p in persistence],
    }
    if btm_skipped:
        # Keep the last known Login Items so a skipped read does not drop them and a later read does not report them as new.
        kept_btm = [
            r for r in prev.get("persistence", []) if r.get("scope") == "btm-login-item"
        ]
        raw_curr["persistence"] += kept_btm
        persistence += _rows_from_dicts(kept_btm, PersistenceItem)
    curr_snapshot = merge_partial_snapshot(prev, raw_curr, args.only, scanned_names)
    if args.only is not None:
        rows = _rows_from_dicts(curr_snapshot["targets"], Target)
        findings = _rows_from_dicts(curr_snapshot["findings"], Finding)
        leaks = _rows_from_dicts(curr_snapshot["secrets"], Leak)
        supply_chain = _rows_from_dicts(curr_snapshot["supply_chain"], SupplyChainIssue)
        posture = _rows_from_dicts(curr_snapshot["posture"], PostureIssue)
        persistence = _rows_from_dicts(curr_snapshot["persistence"], PersistenceItem)
    delta = compute_delta(prev, curr_snapshot)
    verdict_alerts = check_verdicts(
        notes_for(args.out) / "Security.md",
        delta,
        present_targets={t.name for t in rows},
        versions={t.name: t.version for t in rows if t.version},
    )
    delta["verdict_alerts"] = verdict_alerts
    # The digest ranks the kept rows too, so a scan of one repository also needs this.
    # Without it, each formula with a finding looks upgradable.
    outdated_brew = None if args.offline else brew_outdated_formulae()
    digest = build_digest(
        curr_snapshot,
        delta,
        security_md_path=notes_for(args.out) / "Security.md",
        memory_rules=load_decision_memory(),
        outdated_brew=outdated_brew,
    )

    grype_version = _tool_version(
        ["grype", "version", "-o", "json"], json_key="version"
    )
    osv_version = _tool_version(["osv-scanner", "--version"])

    args.out.mkdir(parents=True, exist_ok=True)
    scan_path = args.out / "scan.json"
    with report_lock(args.out):
        write_csv(args.out / "targets.csv", rows, Target)
        write_csv(args.out / "findings.csv", findings, Finding)
        write_csv(args.out / "secrets.csv", leaks, Leak)
        write_csv(args.out / "supply_chain.csv", supply_chain, SupplyChainIssue)
        write_csv(args.out / "posture.csv", posture, PostureIssue)
        write_csv(args.out / "persistence.csv", persistence, PersistenceItem)

        # The chart view draws one bar per row and allows 120 bars (interactive README).
        chart = sorted(
            (
                {"target": t.name, "critical_high": t.critical + t.high}
                for t in rows
                if t.critical + t.high and t.name != "homebrew (all)"
            ),
            key=lambda c: -c["critical_high"],
        )[:120]
        with (args.out / "chart.csv").open("w", newline="") as fh:
            writer = csv.DictWriter(fh, fieldnames=["target", "critical_high"])
            writer.writeheader()
            writer.writerows(chart)

        publish_json(args.out / "delta.json", delta)
        summary = {
            **coverage(
                read_json(scan_path), args.only, bool(args.target), raw_curr["targets"]
            ),
            "findings_sha256": hashlib.sha256(
                (args.out / "findings.csv").read_bytes()
            ).hexdigest(),
            "scanned": dt.datetime.now().isoformat(timespec="seconds"),
            "grype": grype_version,
            "osv_scanner": osv_version,
            "gitleaks": gitleaks_version,
            "kev_catalog_size": len(kev_cves),
            "targets": len(rows),
            "findings": len(findings),
            "urgent_findings": sum(1 for f in findings if f.priority == "urgent"),
            "kev_findings": sum(1 for f in findings if f.kev),
            "malicious_findings": sum(1 for f in findings if f.malicious),
            "secrets": len(leaks),
            "public_repo_secrets": sum(
                1 for leak in leaks if leak.visibility == "public"
            ),
            "untriaged_public_repo_secrets": digest["untriaged_public_repo_secrets"],
            "actionable_items": digest["actionable_count"],
            "digest_status": digest["status"],
            "should_notify": digest["should_notify"],
            "supply_chain_issues": len(supply_chain),
            "posture_issues": len(posture),
            "persistence_items": len(persistence),
            "verdict_alerts": len(verdict_alerts),
            "delta": {
                "has_previous": delta["has_previous"],
                "new_targets": len(delta["new_targets"]),
                "version_changes": len(delta["version_changes"]),
                "team_id_changes": len(delta["team_id_changes"]),
                "new_urgent_findings": len(delta["new_urgent_findings"]),
                "resolved_findings": delta["resolved_findings_count"],
                "new_secrets": len(delta["new_secrets"]),
                "new_supply_chain_issues": len(delta["new_supply_chain_issues"]),
                "new_persistence_items": len(delta["new_persistence_items"]),
                "modified_persistence_items": len(delta["modified_persistence_items"]),
                "new_exposed_listeners": len(delta["new_exposed_listeners"]),
            },
            "errors": [f"{t.name}: {t.error}" for t in rows if t.error]
            + [f"{name}: gitleaks failed or timed out" for name in failed_dotfiles],
            "timing": timing,
        }
        publish_json(scan_path, summary)
        (notes_for(args.out) / "digest.md").write_text(render_digest_markdown(digest))
        publish_decisions(args.out, summary, digest=digest)
    if not args.skip_overview:
        overview = build_projects_overview(security_dir=args.out)
        with report_lock(args.out):
            publish_decisions(args.out, summary, overview=overview)
    if args.notify_if_actionable and digest["should_notify"]:
        send_macos_notification("Sjel Security", digest["headline"])
    print(f"Wrote {args.out}", file=sys.stderr)


if __name__ == "__main__":
    main()
