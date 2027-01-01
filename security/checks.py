"""Local supply-chain, hygiene, and macOS posture checks for security/scan.py.

All checks are read-only and never execute target software or expose secret values.
"""

from __future__ import annotations

import ctypes
import hashlib
import json
import os
import plistlib
import re
import stat
import subprocess
import urllib.parse
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any
from pathlib import Path

# Entitlements that weaken app isolation or allow unsigned code / dylib injection.
RISKY_ENTITLEMENTS = (
    "com.apple.security.cs.disable-library-validation",
    "com.apple.security.cs.allow-unsigned-executable-memory",
    "com.apple.security.cs.allow-jit",
    "com.apple.security.cs.disable-executable-page-protection",
    "com.apple.security.get-task-allow",
)

INSTALL_HOOK_NAMES = ("preinstall", "install", "postinstall", "prepare")

_UNPINNED_ACTION = re.compile(r"^\s*-?\s*uses:\s*([^\s#@]+)@([^\s#]+)")
_SHA40 = re.compile(r"^[0-9a-fA-F]{40}$")
_BUILD_RS_RISKY = re.compile(
    r"\b(Command::new|std::process|TcpStream|reqwest|ureq|curl|wget)\b"
)
_NON_REGISTRY_PY = re.compile(r"(git\+|https?://)", re.IGNORECASE)
_UNPINNED_RUNNER = re.compile(
    r"\b(npx\s+(?:-y\s+|--yes\s+)?([@\w./=-]+)|uvx\s+([@\w./=-]+)|curl\b[^|\n]*\|\s*(?:ba)?sh)\b"
)
_PINNED_SPEC = re.compile(r"@[0-9]|==[0-9]")

_SKIP_DIRS = {
    ".git",
    "target",
    ".build",
    "DerivedData",
    "dist",
    "build",
    ".venv",
    "venv",
    "__pycache__",
}


@dataclass
class SupplyChainIssue:
    target: str
    category: str  # install-hook, non-registry-dep, build-script, missing-lockfile, unpinned-action, unpinned-runner
    severity: str  # high, medium, low
    location: str
    detail: str


@dataclass
class PostureIssue:
    category: str  # pkg-config, file-perms, exposed-listener, app-signing
    severity: str  # high, medium, low
    subject: str
    detail: str
    path: str = ""  # exposed-listener: the executable the kernel reports


@dataclass
class PersistenceItem:
    scope: str  # user-agent, system-agent, system-daemon
    label: str
    path: str
    program: str
    run_at_load: bool
    keep_alive: bool
    sha256: str


@dataclass
class AppSigningInfo:
    version: str = ""
    team_id: str = ""
    hardened_runtime: str = ""  # yes, no, unknown
    risky_entitlements: str = ""  # semicolon-separated


def _run(cmd: list[str], timeout: int = 60) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)


# --- App bundle signing & entitlements ---------------------------------------------------


def read_bundle_version(app: Path) -> str:
    plist_path = app / "Contents" / "Info.plist"
    if not plist_path.is_file():
        return ""
    try:
        with plist_path.open("rb") as fh:
            data = plistlib.load(fh)
        return str(
            data.get("CFBundleShortVersionString") or data.get("CFBundleVersion") or ""
        )
    except Exception:
        return ""


def parse_codesign_output(dv_stderr: str, ent_stdout: str) -> AppSigningInfo:
    """Parse `codesign -dv` stderr and `codesign -d --entitlements - --xml` stdout."""
    info = AppSigningInfo()
    team_match = re.search(r"^TeamIdentifier=(.+)$", dv_stderr, re.MULTILINE)
    if team_match:
        val = team_match.group(1).strip()
        info.team_id = "" if val == "not set" else val

    flags_match = re.search(
        r"^CodeDirectory\b.*\bflags=0x[0-9a-fA-F]+\(([^)]*)\)", dv_stderr, re.MULTILINE
    )
    if flags_match:
        flags = {f.strip() for f in flags_match.group(1).split(",")}
        info.hardened_runtime = "yes" if "runtime" in flags else "no"
    elif "CodeDirectory" in dv_stderr:
        info.hardened_runtime = "no"
    else:
        info.hardened_runtime = "unknown"

    risky: list[str] = []
    xml_start = ent_stdout.find("<?xml")
    if xml_start != -1:
        try:
            ent = plistlib.loads(
                ent_stdout[xml_start:].encode("utf-8", errors="ignore")
            )
            if isinstance(ent, dict):
                for key in RISKY_ENTITLEMENTS:
                    if ent.get(key) is True:
                        risky.append(key.removeprefix("com.apple.security."))
        except Exception:
            pass
    info.risky_entitlements = ";".join(risky)
    return info


def inspect_app_signing(app: Path) -> AppSigningInfo:
    dv = _run(["codesign", "-dv", str(app)], timeout=30)
    ent = _run(["codesign", "-d", "--entitlements", "-", "--xml", str(app)], timeout=30)
    info = parse_codesign_output(dv.stderr, ent.stdout)
    info.version = read_bundle_version(app)
    return info


# --- Supply-chain static checks ----------------------------------------------------------


def _check_package_json_hooks(
    target_name: str, pkg_json: Path, base: Path
) -> list[SupplyChainIssue]:
    issues: list[SupplyChainIssue] = []
    try:
        data = json.loads(pkg_json.read_text(errors="ignore"))
    except Exception:
        return issues
    scripts = data.get("scripts")
    if not isinstance(scripts, dict):
        return issues
    rel = (
        str(pkg_json.relative_to(base))
        if pkg_json.is_relative_to(base)
        else str(pkg_json)
    )
    is_dep = "node_modules" in pkg_json.parts
    for hook in INSTALL_HOOK_NAMES:
        val = scripts.get(hook)
        if isinstance(val, str) and val.strip():
            # Third-party postinstall hooks inside node_modules are higher risk than first-party scripts.
            sev = (
                "high"
                if (is_dep and hook in ("preinstall", "install", "postinstall"))
                else "low"
            )
            issues.append(
                SupplyChainIssue(
                    target=target_name,
                    category="install-hook",
                    severity=sev,
                    location=rel,
                    detail=f"{hook}: {val.strip()[:120]}",
                )
            )
    return issues


def _check_github_workflows(target_name: str, root: Path) -> list[SupplyChainIssue]:
    issues: list[SupplyChainIssue] = []
    wf_dir = root / ".github" / "workflows"
    if not wf_dir.is_dir():
        return issues
    for wf in sorted(list(wf_dir.glob("*.yml")) + list(wf_dir.glob("*.yaml"))):
        try:
            lines = wf.read_text(errors="ignore").splitlines()
        except Exception:
            continue
        rel = str(wf.relative_to(root))
        for lineno, line in enumerate(lines, 1):
            m = _UNPINNED_ACTION.match(line)
            if not m:
                continue
            action, ref = m.group(1), m.group(2)
            if action.startswith("./") or action.startswith("docker://"):
                continue
            if not _SHA40.match(ref):
                issues.append(
                    SupplyChainIssue(
                        target=target_name,
                        category="unpinned-action",
                        severity="medium",
                        location=f"{rel}:{lineno}",
                        detail=f"{action}@{ref}",
                    )
                )
    return issues


def _check_lockfiles(target_name: str, root: Path) -> list[SupplyChainIssue]:
    issues: list[SupplyChainIssue] = []
    checks = [
        (
            "package.json",
            (
                "package-lock.json",
                "pnpm-lock.yaml",
                "yarn.lock",
                "bun.lock",
                "bun.lockb",
            ),
        ),
        ("Cargo.toml", ("Cargo.lock",)),
        ("pyproject.toml", ("uv.lock", "poetry.lock", "pdm.lock", "Pipfile.lock")),
    ]
    for manifest, locks in checks:
        mpath = root / manifest
        if not mpath.is_file():
            continue
        # Only flag pyproject.toml if it actually declares dependencies.
        if manifest == "pyproject.toml":
            text = mpath.read_text(errors="ignore")
            if "dependencies" not in text or re.search(
                r"dependencies\s*=\s*\[\s*\]", text
            ):
                continue
        if manifest == "package.json":
            try:
                data = json.loads(mpath.read_text(errors="ignore"))
                if not data.get("dependencies") and not data.get("devDependencies"):
                    continue
            except Exception:
                continue
        if not any((root / lock).exists() for lock in locks):
            issues.append(
                SupplyChainIssue(
                    target=target_name,
                    category="missing-lockfile",
                    severity="medium",
                    location=manifest,
                    detail=f"manifest present without lockfile ({'/'.join(locks[:3])})",
                )
            )
    return issues


def _check_non_registry_deps(target_name: str, root: Path) -> list[SupplyChainIssue]:
    issues: list[SupplyChainIssue] = []
    # Cargo.lock non-registry sources
    cargo_lock = root / "Cargo.lock"
    if cargo_lock.is_file():
        for lineno, line in enumerate(
            cargo_lock.read_text(errors="ignore").splitlines(), 1
        ):
            stripped = line.strip()
            if stripped.startswith("source = ") and "crates.io" not in stripped:
                issues.append(
                    SupplyChainIssue(
                        target=target_name,
                        category="non-registry-dep",
                        severity="medium",
                        location=f"Cargo.lock:{lineno}",
                        detail=stripped[:120],
                    )
                )
    # Cargo.toml [patch]
    cargo_toml = root / "Cargo.toml"
    if cargo_toml.is_file():
        for lineno, line in enumerate(
            cargo_toml.read_text(errors="ignore").splitlines(), 1
        ):
            if line.strip().startswith("[patch"):
                issues.append(
                    SupplyChainIssue(
                        target=target_name,
                        category="non-registry-dep",
                        severity="medium",
                        location=f"Cargo.toml:{lineno}",
                        detail=line.strip()[:120],
                    )
                )
    # pyproject.toml / requirements*.txt git+ or direct URL deps
    for py_file in [root / "pyproject.toml", *sorted(root.glob("requirements*.txt"))]:
        if not py_file.is_file():
            continue
        in_deps = py_file.name != "pyproject.toml"
        for lineno, line in enumerate(
            py_file.read_text(errors="ignore").splitlines(), 1
        ):
            s = line.strip()
            if py_file.name == "pyproject.toml":
                if s.startswith("dependencies") or s.startswith(
                    "[project.optional-dependencies"
                ):
                    in_deps = True
                elif s.startswith("[") and not s.startswith(
                    "[project.optional-dependencies"
                ):
                    in_deps = False
            if in_deps and not s.startswith("#") and _NON_REGISTRY_PY.search(s):
                if "homepage" in s.lower() or "repository" in s.lower():
                    continue
                issues.append(
                    SupplyChainIssue(
                        target=target_name,
                        category="non-registry-dep",
                        severity="medium",
                        location=f"{py_file.name}:{lineno}",
                        detail=s[:120],
                    )
                )
    return issues


def _check_build_rs(target_name: str, root: Path) -> list[SupplyChainIssue]:
    issues: list[SupplyChainIssue] = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [
            d for d in dirnames if d not in _SKIP_DIRS and d != "node_modules"
        ]
        if "build.rs" not in filenames:
            continue
        p = Path(dirpath) / "build.rs"
        rel = str(p.relative_to(root))
        try:
            lines = p.read_text(errors="ignore").splitlines()
        except Exception:
            continue
        for lineno, line in enumerate(lines, 1):
            if line.strip().startswith("//"):
                continue
            m = _BUILD_RS_RISKY.search(line)
            if m:
                issues.append(
                    SupplyChainIssue(
                        target=target_name,
                        category="build-script",
                        severity="medium",
                        location=f"{rel}:{lineno}",
                        detail=f"build.rs uses {m.group(1)}: {line.strip()[:100]}",
                    )
                )
    return issues


def scan_unpinned_runners(
    target_name: str, paths: list[Path], base: Path | None = None
) -> list[SupplyChainIssue]:
    """Scan config/script files for unpinned `npx -y`, `uvx`, or `curl | sh`."""
    issues: list[SupplyChainIssue] = []
    for p in paths:
        if not p.is_file():
            continue
        try:
            if p.stat().st_size > 512_000:
                continue
            lines = p.read_text(errors="ignore").splitlines()
        except Exception:
            continue
        loc_base = (
            str(p.relative_to(base)) if (base and p.is_relative_to(base)) else str(p)
        )
        for lineno, line in enumerate(lines, 1):
            stripped = line.strip()
            if stripped.startswith("#"):
                continue
            for m in _UNPINNED_RUNNER.finditer(line):
                full = m.group(0)
                pkg = m.group(2) or m.group(3) or ""
                if pkg and _PINNED_SPEC.search(pkg):
                    continue
                sev = "high" if "curl" in full else "medium"
                issues.append(
                    SupplyChainIssue(
                        target=target_name,
                        category="unpinned-runner",
                        severity=sev,
                        location=f"{loc_base}:{lineno}",
                        detail=full[:120],
                    )
                )
    return issues


def scan_target_supply_chain(
    target_name: str, root: Path, kind: str
) -> list[SupplyChainIssue]:
    """Run static supply-chain checks on a repository or installed package tree."""
    if not root.is_dir():
        return []
    issues: list[SupplyChainIssue] = []

    if kind == "repo":
        issues += _check_lockfiles(target_name, root)
        issues += _check_github_workflows(target_name, root)
        issues += _check_non_registry_deps(target_name, root)
        issues += _check_build_rs(target_name, root)
        # Top-level package.json + direct node_modules packages (avoid deep recursion explosion)
        top_pkg = root / "package.json"
        if top_pkg.is_file():
            issues += _check_package_json_hooks(target_name, top_pkg, root)
        nm = root / "node_modules"
        if nm.is_dir():
            issues += _scan_node_modules_hooks(target_name, nm, root)
    elif kind in ("npm", "pi", "plugin"):
        issues += _scan_node_modules_hooks(target_name, root, root)

    return issues


def _scan_node_modules_hooks(
    target_name: str, nm_dir: Path, base: Path
) -> list[SupplyChainIssue]:
    issues: list[SupplyChainIssue] = []
    try:
        entries = sorted(nm_dir.iterdir())
    except OSError:
        return issues
    for entry in entries:
        if not entry.is_dir() or entry.name.startswith("."):
            continue
        if entry.name.startswith("@"):
            try:
                subentries = sorted(entry.iterdir())
            except OSError:
                continue
            for sub in subentries:
                pkg = sub / "package.json"
                if pkg.is_file():
                    issues += _check_package_json_hooks(target_name, pkg, base)
        else:
            pkg = entry / "package.json"
            if pkg.is_file():
                issues += _check_package_json_hooks(target_name, pkg, base)
    return issues


def scan_agent_configs(home: Path) -> list[SupplyChainIssue]:
    """Scan local AI agent & MCP config files for unpinned npx/uvx/curl|sh commands."""
    candidates: list[Path] = [
        home / ".claude.json",
        home / ".claude" / "settings.json",
        home / ".cursor" / "mcp.json",
        home / ".gemini" / "settings.json",
        home / ".gemini" / "antigravity" / "mcp_config.json",
        home / ".pi" / "agent" / "settings.json",
        home
        / "Library"
        / "Application Support"
        / "Claude"
        / "claude_desktop_config.json",
    ]
    existing = [p for p in candidates if p.is_file()]
    return scan_unpinned_runners("agent-configs", existing, base=home)


# --- Hygiene checks (package-manager configs + sensitive file permissions) ---------------


def check_pkg_manager_hygiene(home: Path) -> list[PostureIssue]:
    """Check global package-manager configs for supply-chain guardrails."""
    issues: list[PostureIssue] = []

    npmrc = home / ".npmrc"
    npmrc_text = npmrc.read_text(errors="ignore") if npmrc.is_file() else ""
    if not re.search(r"^\s*ignore-scripts\s*=\s*true\b", npmrc_text, re.MULTILINE):
        issues.append(
            PostureIssue(
                category="pkg-config",
                severity="medium",
                subject="~/.npmrc",
                detail="ignore-scripts=true not set globally (npm packages can run arbitrary postinstall scripts)",
            )
        )
    if not re.search(r"^\s*min-release-age\s*=", npmrc_text, re.MULTILINE):
        issues.append(
            PostureIssue(
                category="pkg-config",
                severity="low",
                subject="~/.npmrc",
                detail="min-release-age not configured (no cooldown against newly published compromised npm packages)",
            )
        )

    uv_toml = home / ".config" / "uv" / "uv.toml"
    uv_text = uv_toml.read_text(errors="ignore") if uv_toml.is_file() else ""
    if "exclude-newer" not in uv_text:
        issues.append(
            PostureIssue(
                category="pkg-config",
                severity="low",
                subject="~/.config/uv/uv.toml",
                detail="exclude-newer not configured (optional cooldown against freshly compromised PyPI releases)",
            )
        )

    bun_present = (home / ".bun").is_dir() or (home / ".bunfig.toml").is_file()
    if bun_present:
        bunfig = home / ".bunfig.toml"
        bun_text = bunfig.read_text(errors="ignore") if bunfig.is_file() else ""
        if (
            "minimumReleaseAge" not in bun_text
            and "minimum-release-age" not in bun_text
        ):
            issues.append(
                PostureIssue(
                    category="pkg-config",
                    severity="low",
                    subject="~/.bunfig.toml",
                    detail="minimumReleaseAge not configured in bunfig.toml",
                )
            )

    return issues


def check_git_hooks(
    home: Path, repo_paths: list[Path] | None = None
) -> list[PostureIssue]:
    """Flag custom global core.hooksPath or non-sample executable repo git hooks."""
    issues: list[PostureIssue] = []
    gitconfig = home / ".gitconfig"
    if gitconfig.is_file():
        text = gitconfig.read_text(errors="ignore")
        m = re.search(r"^\s*hooksPath\s*=\s*(.+)$", text, re.MULTILINE)
        if m:
            issues.append(
                PostureIssue(
                    category="git-hooks",
                    severity="low",
                    subject="~/.gitconfig",
                    detail=f"global core.hooksPath configured: {m.group(1).strip()}",
                )
            )

    for repo in repo_paths or []:
        hooks_dir = repo / ".git" / "hooks"
        if not hooks_dir.is_dir():
            continue
        try:
            entries = sorted(hooks_dir.iterdir())
        except OSError:
            continue
        for hook in entries:
            if not hook.is_file() or hook.name.endswith(".sample"):
                continue
            try:
                mode = hook.stat().st_mode
            except OSError:
                continue
            if mode & 0o111:
                issues.append(
                    PostureIssue(
                        category="git-hooks",
                        severity="low",
                        subject=f"{repo.name}/.git/hooks/{hook.name}",
                        detail="executable local git hook present",
                    )
                )
    return issues


def parse_macos_posture_outputs(
    sip_out: str,
    filevault_out: str,
    fw_state_out: str,
    fw_stealth_out: str,
    gatekeeper_out: str,
    critical_updates_out: str,
) -> list[PostureIssue]:
    """Parse macOS system security command outputs into PostureIssue items."""
    issues: list[PostureIssue] = []
    if sip_out and "enabled" not in sip_out.lower():
        issues.append(
            PostureIssue(
                category="macos-posture",
                severity="high",
                subject="System Integrity Protection",
                detail=f"SIP is not enabled ({sip_out.strip()})",
            )
        )
    if filevault_out and "filevault is on" not in filevault_out.lower():
        issues.append(
            PostureIssue(
                category="macos-posture",
                severity="high",
                subject="FileVault",
                detail=f"disk encryption is not enabled ({filevault_out.strip()})",
            )
        )
    if (
        fw_state_out
        and "enabled" not in fw_state_out.lower()
        and "state = 1" not in fw_state_out.lower()
        and "state = 2" not in fw_state_out.lower()
    ):
        issues.append(
            PostureIssue(
                category="macos-posture",
                severity="medium",
                subject="Application Firewall",
                detail=f"macOS firewall is disabled ({fw_state_out.strip()})",
            )
        )
    elif (
        fw_stealth_out
        and "enabled" not in fw_stealth_out.lower()
        and "stealth mode is on" not in fw_stealth_out.lower()
    ):
        issues.append(
            PostureIssue(
                category="macos-posture",
                severity="low",
                subject="Application Firewall Stealth Mode",
                detail="firewall stealth mode is off (Mac responds to unsolicited probes)",
            )
        )
    if gatekeeper_out and "assessments enabled" not in gatekeeper_out.lower():
        issues.append(
            PostureIssue(
                category="macos-posture",
                severity="high",
                subject="Gatekeeper",
                detail=f"Gatekeeper assessments disabled ({gatekeeper_out.strip()})",
            )
        )
    if critical_updates_out.strip() == "0":
        issues.append(
            PostureIssue(
                category="macos-posture",
                severity="medium",
                subject="XProtect / Security Updates",
                detail="CriticalUpdateInstall is disabled in SoftwareUpdate preferences",
            )
        )
    return issues


def check_macos_posture() -> list[PostureIssue]:
    """Check core macOS security posture (SIP, FileVault, Firewall, Gatekeeper, XProtect)."""

    def read_cmd(cmd: list[str]) -> str:
        try:
            res = _run(cmd, timeout=10)
            return (res.stdout + "\n" + res.stderr).strip()
        except Exception:
            return ""

    return parse_macos_posture_outputs(
        sip_out=read_cmd(["csrutil", "status"]),
        filevault_out=read_cmd(["fdesetup", "status"]),
        fw_state_out=read_cmd([FIREWALL_CLI, "--getglobalstate"]),
        fw_stealth_out=read_cmd([FIREWALL_CLI, "--getstealthmode"]),
        gatekeeper_out=read_cmd(["spctl", "--status"]),
        critical_updates_out=read_cmd(
            [
                "defaults",
                "read",
                "/Library/Preferences/com.apple.SoftwareUpdate",
                "CriticalUpdateInstall",
            ]
        ),
    )


BTM_DIR = Path("/private/var/db/com.apple.backgroundtaskmanagement")
# Background Task Management record bits, as `sfltool dumpbtm` labels them.
BTM_ENABLED = 0x1
BTM_LEGACY = 0x10000
# app, login item, agent, daemon. Other types (Spotlight, QuickLook, background tasks, developer) only extend an app.
BTM_ITEM_TYPES = 0x2 | 0x4 | 0x8 | 0x10
BTM_SKIPPED_NOTE = (
    "Login Items were not read: the Background Task Management store was not readable."
)


def _unarchive(data: bytes) -> Any:
    """Decode an NSKeyedArchiver plist into plain dicts, lists and strings."""
    archive = plistlib.loads(data)
    objects = archive["$objects"]

    def resolve(value: Any, depth: int = 0) -> Any:
        if isinstance(value, plistlib.UID):
            value = objects[value.data]
        if depth > 8 or value == "$null":
            return None
        if isinstance(value, dict):
            if "NS.keys" in value:
                return {
                    resolve(k, depth + 1): resolve(v, depth + 1)
                    for k, v in zip(value["NS.keys"], value["NS.objects"])
                }
            if "NS.objects" in value:
                return [resolve(v, depth + 1) for v in value["NS.objects"]]
            if "NS.string" in value:
                return value["NS.string"]
            if (
                "NS.relative" in value
            ):  # NSURL; a bare "file:///" base adds nothing to a bundle-relative path
                base, rel = (
                    resolve(value.get("NS.base"), depth + 1),
                    resolve(value["NS.relative"], depth + 1),
                )
                return (
                    urllib.parse.urljoin(base, rel)
                    if base and base != "file:///"
                    else rel
                )
            return {k: resolve(v, depth + 1) for k, v in value.items() if k != "$class"}
        return value

    return {k: resolve(v) for k, v in archive["$top"].items()}


def parse_btm_store(data: bytes) -> list[PersistenceItem]:
    """List enabled non-Apple Login Items from a per-user Background Task Management store."""
    top = _unarchive(data)
    store = next(iter(top.values()), None) or {}
    records = store.get("records") or []
    if isinstance(records, dict):
        records = list(records.values())
    items: list[PersistenceItem] = []
    seen: set[str] = set()
    for r in records:
        if not isinstance(r, dict):
            continue
        rtype = int(r.get("type") or 0)
        if (
            not int(r.get("disposition") or 0) & BTM_ENABLED
            or rtype & BTM_LEGACY
            or not rtype & BTM_ITEM_TYPES
        ):
            # Legacy launchd plists are already inventoried with file SHA-256 by collect_persistence.
            continue
        name = str(r.get("name") or "")
        url = str(r.get("url") or "")
        path = (
            urllib.parse.unquote(url.removeprefix("file://")).rstrip("/")
            if url.startswith("file://")
            else url
        )
        dev = str(r.get("developerName") or "")
        bundle = str(r.get("bundleIdentifier") or "")
        if (
            dev.lower().startswith("apple")
            or bundle.startswith("com.apple.")
            or path.startswith("/System/")
        ):
            continue
        key = path or name
        if not name or key in seen:
            continue
        seen.add(key)
        digest = hashlib.sha256(f"{name}|{url}|{dev}|{rtype}".encode()).hexdigest()[:16]
        items.append(
            PersistenceItem(
                scope="btm-login-item",
                label=name[:120],
                path=path[:200] or f"btm://{name}",
                program=(dev or bundle)[:120],
                run_at_load=True,
                keep_alive=False,
                sha256=digest,
            )
        )
    return items


def _btm_user_store() -> Path | None:
    """Newest accessible store for the current user: BackgroundItems-v<N>-<user UUID>.btm."""
    res = _run(["dsmemberutil", "getuuid", "-u", str(os.getuid())], timeout=5)
    uuid = res.stdout.strip()
    if res.returncode != 0 or not uuid:
        return None
    stores = list(BTM_DIR.glob(f"BackgroundItems-v*-{uuid}.btm"))

    def version(p: Path) -> int:
        m = re.match(r"BackgroundItems-v(\d+)-", p.name)
        return int(m.group(1)) if m else -1

    return max(stores, key=version, default=None)


def collect_btm_persistence() -> list[PersistenceItem] | None:
    """Inventory Login Items registered with macOS Background Task Management.

    Reads the store file directly: `sfltool dumpbtm` shows an administrator dialog.
    The store format is undocumented. Returns None when it cannot be read, so callers
    can tell "skipped" from "no items".
    """
    try:
        store = _btm_user_store()
        return parse_btm_store(store.read_bytes()) if store else None
    except Exception:
        return None


def check_sensitive_file_perms(
    home: Path, repo_paths: list[Path] | None = None
) -> list[PostureIssue]:
    """Flag private keys, credential files, and .env files readable by group or others."""
    issues: list[PostureIssue] = []

    def check_file(p: Path, label: str) -> None:
        try:
            st = p.stat()
        except OSError:
            return
        if not stat.S_ISREG(st.st_mode):
            return
        mode = stat.S_IMODE(st.st_mode)
        if mode & 0o077:
            issues.append(
                PostureIssue(
                    category="file-perms",
                    severity="high" if (mode & 0o007) else "medium",
                    subject=label,
                    detail=f"mode {oct(mode)} (expected 0o600; readable by group/others)",
                )
            )

    # Fixed credential paths
    fixed = [
        home / ".netrc",
        home / ".aws" / "credentials",
        home / ".config" / "gh" / "hosts.yml",
        home / ".npmrc",
    ]
    for p in fixed:
        if p.exists():
            check_file(p, f"~/{p.relative_to(home)}")

    # ~/.ssh private keys (skip .pub, known_hosts, config, authorized_keys)
    ssh_dir = home / ".ssh"
    if ssh_dir.is_dir():
        skip_ssh = {"known_hosts", "known_hosts.old", "config", "authorized_keys"}
        for p in sorted(ssh_dir.iterdir()):
            if p.name in skip_ssh or p.suffix == ".pub" or not p.is_file():
                continue
            check_file(p, f"~/.ssh/{p.name}")

    # Top-level .env* files in repos (skip .env.example / .env.sample / .env.template)
    for repo in repo_paths or []:
        if not repo.is_dir():
            continue
        for p in sorted(repo.glob(".env*")):
            if not p.is_file():
                continue
            lower = p.name.lower()
            if any(tok in lower for tok in ("example", "sample", "template", "dist")):
                continue
            check_file(p, str(p))

    return issues


# --- macOS posture checks (LaunchAgents/Daemons + listening TCP sockets) -----------------


def plist_fingerprint(raw: bytes) -> str:
    """Fingerprint of a persistence plist; triage compares it against plists Sjel wrote."""
    return hashlib.sha256(raw).hexdigest()[:16]


def collect_persistence(
    home: Path, *, include_empty: bool = True
) -> list[PersistenceItem]:
    """Inventory LaunchAgents and LaunchDaemons with plist SHA-256 hashes for drift detection."""
    dirs = [
        ("user-agent", home / "Library" / "LaunchAgents"),
        ("system-agent", Path("/Library/LaunchAgents")),
        ("system-daemon", Path("/Library/LaunchDaemons")),
    ]
    items: list[PersistenceItem] = []
    for scope, d in dirs:
        if not d.is_dir():
            continue
        try:
            plists = sorted(d.glob("*.plist"))
        except OSError:
            continue
        for p in plists:
            try:
                raw = p.read_bytes()
            except OSError:
                continue
            digest = plist_fingerprint(raw)
            label = p.stem
            program = ""
            run_at_load = False
            keep_alive = False
            try:
                data = plistlib.loads(raw)
                # Empty dictionaries reserve filenames, but define no job.
                # The security scan still fingerprints them for drift detection.
                if not include_empty and data == {}:
                    continue
                if isinstance(data, dict):
                    label = str(data.get("Label") or label)
                    args = data.get("ProgramArguments")
                    if isinstance(args, list) and args:
                        program = " ".join(str(a) for a in args)[:160]
                    elif data.get("Program"):
                        program = str(data["Program"])[:160]
                    run_at_load = bool(data.get("RunAtLoad"))
                    keep_alive = bool(data.get("KeepAlive"))
            except Exception:
                pass
            items.append(
                PersistenceItem(
                    scope=scope,
                    label=label,
                    path=str(p),
                    program=program,
                    run_at_load=run_at_load,
                    keep_alive=keep_alive,
                    sha256=digest,
                )
            )
    return items


def process_path(pid: int) -> str:
    """Return the executable path from the kernel, or "" if the process is gone.

    `ps` and `lsof` names do not prove identity: a process can set its own argv[0].
    """
    try:
        libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
    except OSError:
        return ""
    buffer = ctypes.create_string_buffer(4096)  # PROC_PIDPATHINFO_MAXSIZE
    if libproc.proc_pidpath(pid, buffer, len(buffer)) <= 0:
        return ""
    return os.fsdecode(buffer.value)


def parse_lsof_listeners(
    stdout: str, path_of: Callable[[int], str] = process_path
) -> list[PostureIssue]:
    """Parse `lsof -nP -iTCP -sTCP:LISTEN` output and return exposed (non-loopback) listeners."""
    issues: list[PostureIssue] = []
    seen: set[tuple[str, str]] = set()
    for line in stdout.splitlines()[1:]:
        parts = line.split()
        if len(parts) < 9:
            continue
        proc = parts[0]
        pid = parts[1]
        user = parts[2]
        # Name field is usually second-to-last before "(LISTEN)"
        name = parts[-2] if parts[-1] == "(LISTEN)" else parts[-1]
        host, _, port = name.rpartition(":")
        if not port:
            continue
        host_clean = host.strip("[]")
        is_loopback = host_clean in ("127.0.0.1", "::1", "localhost")
        if is_loopback:
            continue
        key = (proc, f"{host}:{port}")
        if key in seen:
            continue
        seen.add(key)
        issues.append(
            PostureIssue(
                category="exposed-listener",
                severity="medium",
                subject=f"{proc} (pid {pid}, {user})",
                detail=f"listening on {host}:{port} (non-loopback)",
                path=path_of(int(pid)) if pid.isdigit() else "",
            )
        )
    return issues


FIREWALL_CLI = "/usr/libexec/ApplicationFirewall/socketfilterfw"


def parse_stale_firewall_rules(listapps_out: str, exists=os.path.exists) -> list[str]:
    """Return Application Firewall rule paths whose binary no longer exists.

    The firewall ties an approval to one exact path and signature, so every Homebrew upgrade
    or rebuild of a listening binary leaves the old rule behind and prompts again.
    Paths on an unmounted volume are skipped: the binary may come back with the volume.
    """
    stale: list[str] = []
    for line in listapps_out.splitlines():
        m = re.match(r"^\d+ : (.+?)\s*$", line)
        if not m:
            continue
        path = m.group(1)
        parts = Path(path).parts
        if (
            len(parts) > 2
            and parts[1] == "Volumes"
            and not exists(f"/Volumes/{parts[2]}")
        ):
            continue
        if not exists(path) and not exists(urllib.parse.unquote(path)):
            stale.append(path)
    return stale


def check_stale_firewall_rules() -> list[PostureIssue]:
    try:
        res = _run([FIREWALL_CLI, "--listapps"], timeout=15)
    except Exception:
        return []
    stale = parse_stale_firewall_rules(res.stdout or "")
    if not stale:
        return []
    names = ", ".join(Path(p).name for p in stale[:5]) + (
        f" and {len(stale) - 5} more" if len(stale) > 5 else ""
    )
    return [
        PostureIssue(
            category="macos-posture",
            severity="low",
            subject="Application Firewall stale rules",
            detail=(
                f"{len(stale)} rules point at binaries that no longer exist ({names}). "
                f"Remove each with `sudo {FIREWALL_CLI} --remove <path>`; list them with `--listapps`."
            ),
        )
    ]


def parse_untrusted_taps(tap_output: str, trust_json: str) -> list[str]:
    """Third-party taps (not `homebrew/…`) that `brew trust` does not list.

    A tap runs its formula code at install time with your user's rights, so a tap nobody
    trusted on purpose is a supply-chain risk. Unreadable trust data counts as no trust.
    """
    try:
        trusted = set(json.loads(trust_json).get("taps", []))
    except (ValueError, AttributeError):
        trusted = set()
    taps = [line.strip() for line in tap_output.splitlines() if line.strip()]
    return [t for t in taps if not t.startswith("homebrew/") and t not in trusted]


def check_homebrew_taps() -> list[PostureIssue]:
    try:
        taps = _run(["brew", "tap"], timeout=30)
        trust = _run(["brew", "trust", "--json", "v1"], timeout=30)
    except Exception:
        return []
    if taps.returncode != 0:
        return []
    return [
        PostureIssue(
            category="macos-posture",
            severity="medium",
            subject=f"Homebrew tap {tap}",
            detail=(
                "A third-party tap that `brew trust` does not list. Its formulae run code at install. "
                f"Remove it with `brew untap {tap}`, or trust it on purpose with `brew trust`."
            ),
        )
        for tap in parse_untrusted_taps(taps.stdout or "", trust.stdout or "")
    ]


def collect_exposed_listeners() -> list[PostureIssue]:
    try:
        res = _run(["lsof", "-nP", "-iTCP", "-sTCP:LISTEN"], timeout=15)
    except Exception:
        return []
    if res.returncode != 0 and not res.stdout:
        return []
    return parse_lsof_listeners(res.stdout)
