#!/usr/bin/env python3
"""Deterministic, allowlisted, preview-first remediation helper for Sjel Security.

Every mutating action defaults to preview (`--dry-run`). Applying (`--apply`) validates
strict path allowlists, creates reversible backups where applicable, and appends a
record to `~/.local/state/sjel/security/remediation-log.jsonl` for 1-click rollback.
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import difflib
import hashlib
import itertools
import json
import os
import plistlib
import re
import shlex
import shutil
import stat
import subprocess
import sys
import time
import tomllib
import uuid
from dataclasses import asdict
from pathlib import Path
from typing import Any

from checks import (
    check_pkg_manager_hygiene,
    check_sensitive_file_perms,
    inspect_app_signing,
    plist_fingerprint,
)
from projects_overview import (
    DEFAULT_PINS_PATH,
    LOCKFILE_MANAGERS,
    _iter_subproject_dirs,
    _parse_semver,
    build_projects_overview,
    detect_ecosystems,
    detect_smoke_test_command,
    load_update_pins,
    read_git_summary,
    scan_reclaimable_caches,
    uv_cooldown,
)
from report import counted, publish_decisions, publish_json, read_json, report_lock
from report_paths import DEFAULT_SECURITY_DIR, SECURITY_NOTES, notes_for
from triage import (
    MANAGED_PLISTS,
    confirm_answer,
    drop_confirmed_plists,
    record_managed_plist,
    DEFAULT_MEMORY_PATH,
    add_decision_rule,
    brew_outdated_formulae,
    build_digest,
    check_verdicts,
    identify_auto_harden_candidates,
    load_decision_memory,
    load_previous_snapshot,
    prune_decision_memory,
    render_digest_markdown,
)

DEFAULT_LOG_PATH = (
    Path.home() / ".local" / "state" / "sjel" / "security" / "remediation-log.jsonl"
)
DEFAULT_KEEP_PATH = (
    Path.home() / ".local" / "state" / "sjel" / "security" / "keep-items.json"
)
BACKUP_ROOT = Path.home() / ".local" / "state" / "sjel" / "security" / "backups"
DEFAULT_DURATIONS_PATH = (
    Path.home() / ".local" / "state" / "sjel" / "security" / "update-durations.json"
)
DEFAULT_RADAR_MD = SECURITY_NOTES / "Tooling-Radar.md"
VALID_VERDICTS = ("ok", "accept", "update", "replace", "audit")
VALID_RADAR_STATUSES = ("watching", "trying", "adopted", "passed")
DRIFT_AGENT_LABEL = "io.github.larsboes.sjel.security-drift"
# The daily run: full scan (posture included), then autopilot.py applies the update policies.
# launchd starts `autopilot.py run --scheduled` hourly; it runs once a day after 09:00, when on
# AC power or above 50 % battery. A run missed by sleep happens at the next chance.
AUTOPILOT_INTERVAL_SECONDS = 3600
AUTOPILOT_SCHEDULE_TEXT = "Daily after 09:00 (checked hourly; waits for power)"

_SENSITIVE_LINE_RE = re.compile(
    r"(?i)^([ +-]?[^\n]*?(?:_authToken|_auth|_password|password|token|secret|api[_-]?key)\s*[:=]).*$"
)


def _redact_diff(diff_text: str) -> str:
    """Never emit credential/token values inside unified diffs or remediation logs."""
    if not diff_text:
        return diff_text
    redacted: list[str] = []
    for line in diff_text.splitlines(keepends=True):
        if line.startswith(("---", "+++", "@@")):
            redacted.append(line)
            continue
        ending = "\n" if line.endswith("\n") else ""
        body = line[:-1] if ending else line
        m = _SENSITIVE_LINE_RE.match(body)
        if m:
            redacted.append(f"{m.group(1)}<REDACTED>{ending}")
        else:
            redacted.append(line)
    return "".join(redacted)


def _utc_now() -> str:
    return dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")


def _append_log(entry: dict[str, Any], log_path: Path = DEFAULT_LOG_PATH) -> None:
    log_path.parent.mkdir(parents=True, exist_ok=True)
    with log_path.open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(entry, sort_keys=True) + "\n")


def read_history(
    log_path: Path = DEFAULT_LOG_PATH, limit: int = 50
) -> list[dict[str, Any]]:
    if not log_path.is_file():
        return []
    entries: list[dict[str, Any]] = []
    for line in log_path.read_text(encoding="utf-8", errors="ignore").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            entries.append(json.loads(line))
        except json.JSONDecodeError:
            continue
    return list(reversed(entries[-limit:]))


def _expand_user_path(raw: str, home: Path) -> Path:
    if raw.startswith("~/"):
        return (home / raw[2:]).resolve()
    return Path(raw).expanduser().resolve()


def _is_allowlisted_perms_path(target: Path, home: Path) -> bool:
    fixed = {
        (home / ".netrc").resolve(),
        (home / ".aws" / "credentials").resolve(),
        (home / ".config" / "gh" / "hosts.yml").resolve(),
        (home / ".npmrc").resolve(),
    }
    if target in fixed:
        return True
    ssh_dir = (home / ".ssh").resolve()
    if (
        target.parent == ssh_dir
        and target.suffix != ".pub"
        and target.name
        not in {"known_hosts", "known_hosts.old", "config", "authorized_keys"}
    ):
        return True
    dev_dir = (home / "Developer").resolve()
    try:
        target.relative_to(dev_dir)
        if target.name.startswith(".env"):
            return True
    except ValueError:
        pass
    return False


def remediate_file_perms(
    raw_path: str,
    *,
    apply: bool = False,
    home: Path | None = None,
    log_path: Path = DEFAULT_LOG_PATH,
) -> dict[str, Any]:
    home = (home or Path.home()).resolve()
    target = _expand_user_path(raw_path, home)
    if not _is_allowlisted_perms_path(target, home):
        raise ValueError(f"Path is outside the file-perms allowlist: {raw_path}")
    if not target.is_file():
        raise FileNotFoundError(f"File not found: {target}")

    st = target.stat()
    before_mode = stat.S_IMODE(st.st_mode)
    after_mode = 0o600
    changed = before_mode != after_mode
    result: dict[str, Any] = {
        "id": uuid.uuid4().hex[:12],
        "action": "file-perms",
        "path": str(target),
        "before_mode": oct(before_mode),
        "after_mode": oct(after_mode),
        "applied": False,
        "changed": changed,
        "summary": f"chmod 0o600 {target} (was {oct(before_mode)})",
    }
    if apply and changed:
        os.chmod(target, after_mode)
        result["applied"] = True
        result["timestamp"] = _utc_now()
        result["reversible"] = True
        _append_log(result, log_path=log_path)
    return result


def _pkg_config_plan(kind: str, home: Path) -> tuple[Path, str, str]:
    if kind == "npmrc":
        path = home / ".npmrc"
        before = (
            path.read_text(encoding="utf-8", errors="ignore") if path.is_file() else ""
        )
        lines = before.splitlines()
        if not re.search(r"^\s*ignore-scripts\s*=\s*true\b", before, re.MULTILINE):
            lines.append("ignore-scripts=true")
        if not re.search(r"^\s*min-release-age\s*=", before, re.MULTILINE):
            lines.append("min-release-age=1")
        after = "\n".join(lines).rstrip("\n") + "\n"
        return path, before, after
    if kind == "uv":
        path = home / ".config" / "uv" / "uv.toml"
        before = (
            path.read_text(encoding="utf-8", errors="ignore") if path.is_file() else ""
        )
        if "exclude-newer" in before:
            return path, before, before
        sep = "" if (not before or before.endswith("\n")) else "\n"
        after = before + sep + 'exclude-newer = "1 day"\n'
        return path, before, after
    if kind == "bunfig":
        path = home / ".bunfig.toml"
        before = (
            path.read_text(encoding="utf-8", errors="ignore") if path.is_file() else ""
        )
        if "minimumReleaseAge" in before or "minimum-release-age" in before:
            return path, before, before
        sep = "" if (not before or before.endswith("\n")) else "\n"
        block = (
            "\n[install]\nminimumReleaseAge = 86400\n"
            if "[install]" not in before
            else "minimumReleaseAge = 86400\n"
        )
        after = before + sep + block.lstrip("\n" if not before else "")
        return path, before, after
    raise ValueError(f"Unsupported pkg-config target: {kind}")


def remediate_pkg_config(
    target_kind: str,
    *,
    apply: bool = False,
    home: Path | None = None,
    log_path: Path = DEFAULT_LOG_PATH,
) -> dict[str, Any]:
    home = (home or Path.home()).resolve()
    path, before, after = _pkg_config_plan(target_kind, home)
    existed = path.is_file()
    changed = before != after
    diff = _redact_diff(
        "".join(
            difflib.unified_diff(
                before.splitlines(keepends=True),
                after.splitlines(keepends=True),
                fromfile=f"{path} (before)",
                tofile=f"{path} (after)",
            )
        )
    )
    result: dict[str, Any] = {
        "id": uuid.uuid4().hex[:12],
        "action": "pkg-config",
        "target": target_kind,
        "path": str(path),
        "existed": existed,
        "changed": changed,
        "diff": diff,
        "applied": False,
        "summary": f"Apply {target_kind} supply-chain guardrails to {path}",
    }
    if apply and changed:
        path.parent.mkdir(parents=True, exist_ok=True)
        backup_path = ""
        if existed:
            stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
            backup = path.with_name(f"{path.name}.sjel-{stamp}.bak")
            shutil.copy2(path, backup)
            backup_path = str(backup)
        path.write_text(after, encoding="utf-8")
        result["applied"] = True
        result["backup_path"] = backup_path
        result["timestamp"] = _utc_now()
        result["reversible"] = True
        _append_log(result, log_path=log_path)
    return result


def remediate_launchagent_bootout(
    raw_path: str,
    *,
    apply: bool = False,
    home: Path | None = None,
    log_path: Path = DEFAULT_LOG_PATH,
) -> dict[str, Any]:
    home = (home or Path.home()).resolve()
    target = _expand_user_path(raw_path, home)
    allowed_dir = (home / "Library" / "LaunchAgents").resolve()
    if target.parent != allowed_dir or target.suffix != ".plist":
        raise ValueError(
            f"Only user ~/Library/LaunchAgents/*.plist items can be unloaded: {raw_path}"
        )
    if not target.is_file():
        raise FileNotFoundError(f"LaunchAgent plist not found: {target}")
    uid = os.getuid()
    cmd = ["launchctl", "bootout", f"gui/{uid}", str(target)]
    result: dict[str, Any] = {
        "id": uuid.uuid4().hex[:12],
        "action": "launchagent-bootout",
        "path": str(target),
        "command": " ".join(cmd),
        "applied": False,
        "changed": True,
        "summary": f"Unload user LaunchAgent {target.name}",
    }
    if apply:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
        result["exit_code"] = proc.returncode
        result["stderr"] = proc.stderr.strip()
        result["applied"] = proc.returncode == 0
        result["timestamp"] = _utc_now()
        result["reversible"] = False
        _append_log(result, log_path=log_path)
    return result


def confirm_launchagent(
    raw_path: str,
    *,
    apply: bool = False,
    home: Path | None = None,
    store: Path = MANAGED_PLISTS,
    log_path: Path = DEFAULT_LOG_PATH,
) -> dict[str, Any]:
    """Record that the owner installed this LaunchAgent. Only its present content is confirmed."""
    home = (home or Path.home()).resolve()
    target = _expand_user_path(raw_path, home)
    if (
        target.parent != (home / "Library" / "LaunchAgents").resolve()
        or target.suffix != ".plist"
    ):
        raise ValueError(
            f"Only user ~/Library/LaunchAgents/*.plist items can be confirmed: {raw_path}"
        )
    content = plistlib.loads(target.read_bytes())
    program = content.get("ProgramArguments") or [content.get("Program", "")]
    result: dict[str, Any] = {
        "id": uuid.uuid4().hex[:12],
        "action": "launchagent-confirm",
        "path": str(target),
        "command": shlex.join(map(str, program)),
        "applied": False,
        "changed": True,
        "reversible": False,
        "summary": f"Confirm LaunchAgent {target.name}",
    }
    if apply:
        record_managed_plist(target, store)
        result["applied"] = True
        result["timestamp"] = _utc_now()
        _append_log(result, log_path=log_path)
    return result


def renew_verdict(
    security_md: Path,
    target: str,
    version: str,
    *,
    today: dt.date | None = None,
    log_path: Path = DEFAULT_LOG_PATH,
) -> dict[str, Any]:
    """Pin the target's verdict to `version`. Its reason and its other conditions stay."""
    before = security_md.read_text(encoding="utf-8")
    lines = before.splitlines(keepends=True)
    for number, line in enumerate(lines):
        cells = line.rstrip("\n").split("|")
        # The table has four columns: target, verdict, reason and revisit.
        if len(cells) != 6 or cells[1].strip("` ") != target:
            continue
        revisit, count = re.subn(
            r"\bversion\s+`?[0-9][^\s`|,;)]*`?",
            lambda _: f"version {version}",
            cells[4],
            count=1,
            flags=re.IGNORECASE,
        )
        if not count:
            break
        why = re.sub(r" Renewed for \S+ on \d{4}-\d{2}-\d{2}\.", "", cells[3])
        day = (today or dt.date.today()).isoformat()
        cells[3] = f"{why.rstrip()} Renewed for {version} on {day}. "
        cells[4] = revisit
        lines[number] = "|".join(cells) + "\n"
        after = "".join(lines)
        security_md.write_text(after, encoding="utf-8")
        result = {
            "id": uuid.uuid4().hex[:12],
            "action": "verdict",
            "path": str(security_md),
            "applied": True,
            "changed": True,
            "reversible": False,
            "summary": f"Renewed the verdict for {target} {version}",
            "timestamp": _utc_now(),
        }
        _append_log(result, log_path=log_path)
        return result
    raise ValueError(f"No verdict with a version for {target}")


def _scanned_row(
    snapshot: dict[str, list[dict[str, str]]], item: dict[str, Any], answer: str
) -> dict[str, str] | None:
    """The one row that the answer is about. Items can share a label, so the evidence finds a background item."""
    if answer == "confirm":
        rows = [
            r
            for r in snapshot["persistence"]
            if confirm_answer(r).get("evidence") == item["evidence"]
        ]
    else:
        rows = [r for r in snapshot["targets"] if r["name"] == item["target"]]
    return rows[0] if len(rows) == 1 else None


def _live_problem(row: dict[str, str] | None, answer: str) -> str:
    """What is different on this Mac now than in the scan, or an empty text."""
    if row is None:
        return "The scan does not name exactly one such item."
    path = Path(row.get("path", ""))
    if answer == "confirm":
        if not path.is_file():
            return "The file is gone since the scan."
        if plist_fingerprint(path.read_bytes()) != row["sha256"]:
            return "The file changed since the scan."
    elif path.suffix == ".app":
        now = inspect_app_signing(path)
        if (now.version, now.team_id) != (row["version"], row.get("team_id", "")):
            return "The app changed since the scan."
    return ""


def answer_decision(
    security_dir: Path,
    item_id: str,
    evidence: str,
    answer: str,
    *,
    apply: bool = False,
    memory_path: Path = DEFAULT_MEMORY_PATH,
    store: Path = MANAGED_PLISTS,
    home: Path | None = None,
    log_path: Path = DEFAULT_LOG_PATH,
) -> dict[str, Any]:
    """Apply one answer that the published list offers, when its evidence is still the same.

    `outcome` is `applied`, `ready` (a preview), `gone` (the list has no such item, or with other evidence)
    or `refused`, with the reason in `problem`.
    """
    items = read_json(security_dir / "decisions.json").get("action_items", [])
    found = [i for i in items if i.get("id") == item_id]
    if len(found) != 1 or found[0].get("evidence") != evidence:
        return {"outcome": "gone", "applied": False}
    item = found[0]
    if answer not in {a["id"] for a in item.get("answers", [])}:
        return {
            "outcome": "refused",
            "applied": False,
            "problem": "The list does not offer this answer.",
        }
    row = _scanned_row(load_previous_snapshot(security_dir), item, answer)
    problem = _live_problem(row, answer)
    if problem or row is None:
        return {
            "outcome": "refused",
            "applied": False,
            "problem": f"{problem} Run a scan.",
        }
    if not apply:
        return {
            "outcome": "ready",
            "applied": False,
            "summary": f"{answer} {item['target']}",
        }
    if answer == "confirm":
        done = confirm_launchagent(
            row["path"], apply=True, home=home, store=store, log_path=log_path
        )
    elif answer == "renew":
        done = renew_verdict(
            notes_for(security_dir) / "Security.md",
            item["target"],
            row["version"],
            log_path=log_path,
        )
    else:
        raise ValueError(f"Unknown answer: {answer}")
    result = {"outcome": "applied", "applied": True, "summary": done["summary"]}
    try:
        build_security_digest(
            security_dir,
            memory_path=memory_path,
            write=True,
            renewed=item["target"] if answer == "renew" else "",
        )
    except ValueError as exc:
        result["problem"] = f"Saved. The list changes with the next scan. {exc}"
    return result


# Files that show a project uses a Homebrew formula. A formula not listed here reports
# installed dependents only.
FORMULA_USAGE_FILES = {
    "cocoapods": "Podfile",
    "go": "go.mod",
    "rust": "Cargo.toml",
    "uv": "pyproject.toml",
}
_SEVERITY_ORDER = ("critical", "high", "medium", "low", "unknown")
_FIX_VERSION_RE = re.compile(r"(\d[\w.+-]*)\s*$")


def _read_csv(path: Path) -> list[dict[str, str]]:
    if not path.is_file():
        return []
    with path.open(newline="", encoding="utf-8") as f:
        return list(csv.DictReader(f))


def _usage_evidence(kind: str, name: str, path: str, developer: Path) -> list[str]:
    """Facts about whether the target is used. An empty list means no evidence either way."""
    facts: list[str] = []
    if kind == "brew" and name.startswith("brew/"):
        formula = name[5:]
        uses = subprocess.run(
            ["brew", "uses", "--installed", formula],
            capture_output=True,
            text=True,
            timeout=60,
        )
        dependents = uses.stdout.split() if uses.returncode == 0 else []
        facts.append(
            f"Homebrew dependents: {', '.join(dependents[:5])}"
            if dependents
            else "No installed Homebrew formula depends on it"
        )
        marker = FORMULA_USAGE_FILES.get(formula)
        if marker and shutil.which("fd"):
            found = subprocess.run(
                [
                    "fd",
                    "-t",
                    "f",
                    "--glob",
                    marker,
                    "--max-depth",
                    "6",
                    "-E",
                    "node_modules",
                    "-E",
                    "_archive",
                    str(developer),
                ],
                capture_output=True,
                text=True,
                timeout=60,
            ).stdout.split("\n")
            projects = sorted(
                {str(Path(f).parent.relative_to(developer)) for f in found if f}
            )
            facts.append(
                f"{marker} in: {', '.join(projects[:5])}"
                if projects
                else f"No {marker} under ~/Developer"
            )
    elif kind == "app" and path:
        used = subprocess.run(
            ["mdls", "-raw", "-name", "kMDItemLastUsedDate", path],
            capture_output=True,
            text=True,
            timeout=15,
        ).stdout.strip()
        facts.append(
            f"Last opened {used[:10]}"
            if used and used != "(null)"
            else "No last-opened date"
        )
    return facts


def verdict_draft(
    security_dir: Path, target: str, developer: Path | None = None
) -> dict[str, Any]:
    """Facts for the Verdict sheet: version, findings, usage and draft notes. Writes nothing.

    Missing usage evidence does not show that a target is unused, so this suggests no verdict.
    """
    row = next(
        (t for t in _read_csv(security_dir / "targets.csv") if t.get("name") == target),
        {},
    )
    findings = [
        f for f in _read_csv(security_dir / "findings.csv") if f.get("target") == target
    ]
    findings.sort(
        key=lambda f: (
            _SEVERITY_ORDER.index(f["severity"])
            if f.get("severity") in _SEVERITY_ORDER
            else len(_SEVERITY_ORDER)
        )
    )
    counts = {
        sev: sum(1 for f in findings if f.get("severity") == sev)
        for sev in _SEVERITY_ORDER
    }
    packages: list[str] = []
    for f in findings:
        fix = _FIX_VERSION_RE.search(f.get("fixed_in", ""))
        label = f"{f.get('package')} {f.get('version')} ({f.get('severity')}" + (
            f", fixed in {fix.group(1)})" if fix else ")"
        )
        if not any(p.startswith(f"{f.get('package')} ") for p in packages):
            packages.append(label)
    kind, version = row.get("kind", ""), row.get("version", "")
    usage = _usage_evidence(
        kind, target, row.get("path", ""), developer or Path.home() / "Developer"
    )
    parts = (
        [
            f"{version or 'The installed version'} bundles {'; '.join(packages[:3])}"
            + (f" and {len(packages) - 3} more" if len(packages) > 3 else "")
        ]
        if packages
        else []
    )
    parts += usage
    return {
        "target": target,
        "kind": kind,
        "version": version,
        "counts": {k: v for k, v in counts.items() if v},
        "packages": packages,
        "usage": usage,
        "suggested_notes": ". ".join(parts) + ("." if parts else ""),
    }


def upsert_verdict(
    security_md: Path,
    *,
    target: str,
    verdict: str,
    notes: str,
    revisit: str = "",
    version: str = "",
    commits: list[str] | None = None,
    apply: bool = False,
    log_path: Path = DEFAULT_LOG_PATH,
) -> dict[str, Any]:
    """Add or replace the target's row. `version` pins the verdict: a scan of another version reopens it.

    `commits` pins a `<repo> secrets` verdict: it covers only secret matches in those commits.
    """
    clean_verdict = verdict.strip().lower()
    if clean_verdict not in VALID_VERDICTS:
        raise ValueError(
            f"Invalid verdict '{verdict}'; expected one of {', '.join(VALID_VERDICTS)}"
        )
    clean_target = target.strip().replace("|", "/")
    if not clean_target:
        raise ValueError("Target name cannot be empty")
    clean_notes = notes.strip().replace("|", "/").replace("\n", " ")
    clean_revisit = revisit.strip().replace("|", "/").replace("\n", " ")
    if clean_revisit and not re.fullmatch(r"\d{4}-\d{2}-\d{2}", clean_revisit):
        raise ValueError("Revisit date must be YYYY-MM-DD")
    clean_version = version.strip()
    if clean_version and not re.fullmatch(r"[0-9][^\s`|,;)]*", clean_version):
        raise ValueError("Version must start with a digit and contain no spaces")
    clean_commits = [c.strip().lower() for c in commits or [] if c.strip()]
    if any(not re.fullmatch(r"[0-9a-f]{7,40}", c) for c in clean_commits):
        raise ValueError("A commit must be 7 to 40 hexadecimal characters")

    before = security_md.read_text(encoding="utf-8") if security_md.is_file() else ""
    lines = before.splitlines()

    in_section = False
    section_start = -1
    table_header_idx = -1
    table_col_count = 3
    table_end_idx = -1
    existing_row_idx = -1

    for idx, line in enumerate(lines):
        stripped = line.strip()
        if stripped.startswith("## "):
            if in_section:
                break
            if stripped.lower() == "## verdicts":
                in_section = True
                section_start = idx
            continue
        if not in_section:
            continue
        if stripped.startswith("|"):
            cells = [c.strip() for c in stripped.strip("|").split("|")]
            if table_header_idx == -1:
                table_header_idx = idx
                table_col_count = len(cells)
            table_end_idx = idx
            if len(cells) >= 2 and cells[0] == clean_target:
                existing_row_idx = idx

    if table_col_count >= 4:
        conditions = (
            ([f"version {clean_version}"] if clean_version else [])
            + ([f"commits {' '.join(clean_commits)}"] if clean_commits else [])
            + ([f"revisit {clean_revisit}"] if clean_revisit else [])
        )
        revisit_cell = " or ".join(conditions) or "On next advisory"
        new_row = (
            f"| {clean_target} | {clean_verdict} | {clean_notes} | {revisit_cell} |"
        )
    else:
        combined_notes = clean_notes
        if clean_revisit:
            tag = f"revisit {clean_revisit}"
            if tag not in combined_notes:
                combined_notes = (
                    f"{combined_notes} ({tag})".strip() if combined_notes else tag
                )
        new_row = f"| {clean_target} | {clean_verdict} | {combined_notes} |"
        clean_notes = combined_notes

    updated_lines = list(lines)
    if existing_row_idx != -1:
        updated_lines[existing_row_idx] = new_row
    elif table_end_idx != -1:
        updated_lines.insert(table_end_idx + 1, new_row)
    elif section_start != -1:
        updated_lines[section_start + 1 : section_start + 1] = [
            "",
            "| Target | Verdict | Notes |",
            "|---|---|---|",
            new_row,
        ]
    else:
        if updated_lines and updated_lines[-1].strip():
            updated_lines.append("")
        updated_lines += [
            "## Verdicts",
            "",
            "| Target | Verdict | Notes |",
            "|---|---|---|",
            new_row,
        ]

    after = "\n".join(updated_lines).rstrip("\n") + "\n"
    changed = before != after
    diff = "".join(
        difflib.unified_diff(
            before.splitlines(keepends=True),
            after.splitlines(keepends=True),
            fromfile=f"{security_md.name} (before)",
            tofile=f"{security_md.name} (after)",
        )
    )
    result: dict[str, Any] = {
        "id": uuid.uuid4().hex[:12],
        "action": "verdict",
        "target": clean_target,
        "verdict": clean_verdict,
        "notes": clean_notes,
        "path": str(security_md),
        "changed": changed,
        "diff": diff,
        "applied": False,
        "summary": f"Set verdict for {clean_target} → {clean_verdict}",
    }
    if apply and changed:
        security_md.parent.mkdir(parents=True, exist_ok=True)
        security_md.write_text(after, encoding="utf-8")
        result["applied"] = True
        result["timestamp"] = _utc_now()
        result["reversible"] = False
        _append_log(result, log_path=log_path)
    return result


def rollback_entry(
    entry_id: str, *, log_path: Path = DEFAULT_LOG_PATH
) -> dict[str, Any]:
    entries = read_history(log_path=log_path, limit=500)
    match = next((e for e in entries if e.get("id") == entry_id), None)
    if not match:
        raise KeyError(f"No remediation log entry found for id '{entry_id}'")

    action = match.get("action")
    if action == "file-perms":
        path = Path(match["path"])
        prior_mode = int(match["before_mode"], 8)
        os.chmod(path, prior_mode)
        rec = {
            "id": uuid.uuid4().hex[:12],
            "action": "rollback",
            "reverted_id": entry_id,
            "path": str(path),
            "restored_mode": oct(prior_mode),
            "timestamp": _utc_now(),
            "summary": f"Restored {path} permissions to {oct(prior_mode)}",
        }
        _append_log(rec, log_path=log_path)
        return rec

    if action == "pkg-config":
        path = Path(match["path"])
        backup_path = match.get("backup_path") or ""
        if backup_path and Path(backup_path).is_file():
            shutil.copy2(backup_path, path)
            summary = f"Restored {path} from {backup_path}"
        elif not match.get("existed", True) and path.is_file():
            path.unlink()
            summary = f"Removed newly created {path}"
        else:
            raise FileNotFoundError(f"Backup file missing for rollback: {backup_path}")
        rec = {
            "id": uuid.uuid4().hex[:12],
            "action": "rollback",
            "reverted_id": entry_id,
            "path": str(path),
            "timestamp": _utc_now(),
            "summary": summary,
        }
        _append_log(rec, log_path=log_path)
        return rec

    if action == "project-update":
        backups = match.get("backups") or []
        if not backups:
            raise FileNotFoundError(
                "No lockfile backups recorded for this project-update entry"
            )
        restored = _restore_backups(backups)
        if not restored:
            raise FileNotFoundError(
                "All backup files are missing for project-update rollback"
            )
        _reinstall(Path(match.get("path", "")), str(match.get("ecosystem", "")))
        rec = {
            "id": uuid.uuid4().hex[:12],
            "action": "rollback",
            "reverted_id": entry_id,
            "path": str(match.get("path", "")),
            "restored_files": restored,
            "timestamp": _utc_now(),
            "summary": f"Restored {', '.join(restored)} in {Path(match.get('path', '')).name}",
        }
        _append_log(rec, log_path=log_path)
        return rec

    if action == "launchagent-trash":
        orig = Path(match["path"])
        trashed = Path(match.get("trash_path", ""))
        if not trashed.is_file():
            raise FileNotFoundError(f"Trashed plist missing: {trashed}")
        orig.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(trashed), str(orig))
        rec = {
            "id": uuid.uuid4().hex[:12],
            "action": "rollback",
            "reverted_id": entry_id,
            "path": str(orig),
            "timestamp": _utc_now(),
            "summary": f"Restored LaunchAgent plist {orig.name} from Trash",
        }
        _append_log(rec, log_path=log_path)
        return rec

    raise ValueError(f"Action '{action}' does not support automatic rollback")


def schedule_drift_scan(
    action: str,
    *,
    security_dir: Path | None = None,
    launch_agents_dir: Path | None = None,
    state_dir: Path | None = None,
    uv_path: str | None = None,
    apply: bool = False,
    log_path: Path = DEFAULT_LOG_PATH,
    run_launchctl: bool = True,
) -> dict[str, Any]:
    if action not in {"status", "enable", "disable"}:
        raise ValueError(f"Unsupported schedule action: {action}")
    sec_dir = (security_dir or Path(__file__).resolve().parent).resolve()
    agents_dir = (
        launch_agents_dir or (Path.home() / "Library" / "LaunchAgents")
    ).expanduser()
    st_dir = (
        state_dir or (Path.home() / ".local" / "state" / "sjel" / "security")
    ).expanduser()
    plist_path = agents_dir / f"{DRIFT_AGENT_LABEL}.plist"
    installed = plist_path.is_file()

    if action == "status":
        return {
            "action": "schedule",
            "installed": installed,
            "label": DRIFT_AGENT_LABEL,
            "path": str(plist_path),
            "schedule": AUTOPILOT_SCHEDULE_TEXT,
            "scope": "autopilot",
        }

    uid = os.getuid()
    resolved_uv = uv_path or shutil.which("uv") or "/opt/homebrew/bin/uv"
    log_file = st_dir / "autopilot.log"
    payload = {
        "Label": DRIFT_AGENT_LABEL,
        "ProgramArguments": [
            resolved_uv,
            "run",
            "--directory",
            str(sec_dir),
            "autopilot.py",
            "run",
            "--scheduled",
        ],
        "StartInterval": AUTOPILOT_INTERVAL_SECONDS,
        "Nice": 10,
        "LowPriorityIO": True,
        "ProcessType": "Background",
        "StandardOutPath": str(log_file),
        "StandardErrorPath": str(log_file),
        "EnvironmentVariables": {
            # The autopilot runs cargo (rustup puts it in ~/.cargo/bin) and uv tools. The scan calls
            # spctl and other tools in /usr/sbin and /sbin.
            "PATH": f"{Path.home()}/.cargo/bin:{Path.home()}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        },
    }
    plist_xml = plistlib.dumps(payload, fmt=plistlib.FMT_XML).decode("utf-8")

    if action == "enable":
        before = plist_path.read_text(encoding="utf-8") if installed else ""
        changed = before != plist_xml
        diff = "".join(
            difflib.unified_diff(
                before.splitlines(keepends=True),
                plist_xml.splitlines(keepends=True),
                fromfile=f"{plist_path.name} (before)" if installed else "/dev/null",
                tofile=f"{plist_path.name} (after)",
            )
        )
        result: dict[str, Any] = {
            "id": uuid.uuid4().hex[:12],
            "action": "schedule-enable",
            "label": DRIFT_AGENT_LABEL,
            "path": str(plist_path),
            "installed": installed,
            "changed": changed,
            "diff": diff,
            "applied": False,
            "reversible": False,
            "summary": f"Enable the daily autopilot ({AUTOPILOT_SCHEDULE_TEXT})",
        }
        if apply:
            agents_dir.mkdir(parents=True, exist_ok=True)
            st_dir.mkdir(parents=True, exist_ok=True)
            plist_path.write_text(plist_xml, encoding="utf-8")
            os.chmod(plist_path, 0o644)
            record_managed_plist(plist_path, st_dir / MANAGED_PLISTS.name)
            if run_launchctl:
                subprocess.run(
                    ["/bin/launchctl", "bootout", f"gui/{uid}", str(plist_path)],
                    capture_output=True,
                    text=True,
                    timeout=10,
                )
                proc = subprocess.run(
                    ["/bin/launchctl", "bootstrap", f"gui/{uid}", str(plist_path)],
                    capture_output=True,
                    text=True,
                    timeout=10,
                )
                result["returncode"] = proc.returncode
                result["stderr"] = (proc.stderr or "").strip()
            result["applied"] = True
            result["installed"] = True
            result["timestamp"] = _utc_now()
            _append_log(result, log_path=log_path)
        return result

    # disable
    result = {
        "id": uuid.uuid4().hex[:12],
        "action": "schedule-disable",
        "label": DRIFT_AGENT_LABEL,
        "path": str(plist_path),
        "installed": installed,
        "changed": installed,
        "command": f"/bin/launchctl bootout gui/{uid} {plist_path} && rm {plist_path}",
        "applied": False,
        "reversible": False,
        "summary": f"Disable the daily autopilot ({DRIFT_AGENT_LABEL})",
    }
    if apply and installed:
        if run_launchctl:
            proc = subprocess.run(
                ["/bin/launchctl", "bootout", f"gui/{uid}", str(plist_path)],
                capture_output=True,
                text=True,
                timeout=10,
            )
            result["returncode"] = proc.returncode
            result["stderr"] = (proc.stderr or "").strip()
        plist_path.unlink(missing_ok=True)
        result["applied"] = True
        result["installed"] = False
        result["timestamp"] = _utc_now()
        _append_log(result, log_path=log_path)
    return result


def _read_posture_csv(path: Path) -> list[dict[str, str]]:
    if not path.is_file():
        return []
    try:
        with path.open(newline="", encoding="utf-8") as fh:
            return list(csv.DictReader(fh))
    except Exception:
        return []


def remediate_auto(
    *,
    posture_csv: Path | None = None,
    apply: bool = False,
    home: Path | None = None,
    log_path: Path = DEFAULT_LOG_PATH,
    live_check: bool = True,
) -> dict[str, Any]:
    """Preview or apply all strictly allowlisted, reversible Tier-1 posture fixes."""
    resolved_home = (home or Path.home()).resolve()
    rows: list[dict[str, Any]] = []
    if posture_csv is not None and posture_csv.is_file():
        rows.extend(_read_posture_csv(posture_csv))
    elif posture_csv is None and (DEFAULT_SECURITY_DIR / "posture.csv").is_file():
        rows.extend(_read_posture_csv(DEFAULT_SECURITY_DIR / "posture.csv"))

    if live_check:
        live_issues = check_pkg_manager_hygiene(
            resolved_home
        ) + check_sensitive_file_perms(resolved_home, [])
        rows.extend(asdict(issue) for issue in live_issues)

    candidates = identify_auto_harden_candidates(rows)
    actions: list[dict[str, Any]] = []
    already_ok: list[dict[str, Any]] = []
    skipped: list[dict[str, Any]] = []
    diff_parts: list[str] = []

    for c in candidates:
        try:
            if c["kind"] == "file-perms":
                res = remediate_file_perms(
                    c["path"], apply=apply, home=resolved_home, log_path=log_path
                )
            elif c["kind"] == "pkg-config":
                res = remediate_pkg_config(
                    c["target"], apply=apply, home=resolved_home, log_path=log_path
                )
            else:
                skipped.append({"item": c, "reason": "Not a Tier-1 auto-harden action"})
                continue
        except (ValueError, FileNotFoundError) as exc:
            skipped.append({"item": c, "reason": str(exc)})
            continue

        if not res.get("changed", False):
            already_ok.append(
                {
                    "path": res.get("path", c.get("path", "")),
                    "action": res.get("action", c["kind"]),
                }
            )
            continue

        actions.append(res)
        if res.get("diff"):
            diff_parts.append(str(res["diff"]))
        elif res.get("action") == "file-perms":
            diff_parts.append(f"# {res['summary']}\n")

    # Record non-Tier-1 posture rows explicitly so users know what stays manual
    for row in rows:
        cat = str(row.get("category", ""))
        if cat and cat not in ("file-perms", "pkg-config"):
            entry = {
                "category": cat,
                "subject": str(row.get("subject", "")),
                "reason": "Manual review required (not Tier-1)",
            }
            if entry not in skipped:
                skipped.append(entry)

    applied_count = sum(1 for a in actions if a.get("applied"))
    changed = bool(actions)
    if not actions:
        summary = "All safe Tier-1 posture settings are already hardened."
    elif apply:
        summary = f"Applied {counted(applied_count, 'safe Tier-1 posture fix', 'safe Tier-1 posture fixes')} (all reversible via rollback)."
    else:
        summary = f"Ready to apply {counted(len(actions), 'safe Tier-1 posture fix', 'safe Tier-1 posture fixes')} (reversible via rollback)."

    return {
        "action": "auto",
        "applied": bool(apply and applied_count > 0),
        "changed": changed,
        "pending_count": len(actions),
        "applied_count": applied_count,
        "actions": actions,
        "already_ok": already_ok,
        "skipped_count": len(skipped),
        "skipped": skipped[:25],
        "diff": "\n".join(diff_parts).strip(),
        "summary": summary,
    }


_LOCKFILE_NAMES = (
    "package.json",
    "bun.lock",
    "bun.lockb",
    "pnpm-lock.yaml",
    "yarn.lock",
    "package-lock.json",
    "pyproject.toml",
    "uv.lock",
    "Cargo.toml",
    "Cargo.lock",
    "Package.swift",
    "Package.resolved",
    "go.mod",
    "go.sum",
)
_MANIFEST_NAMES = ("package.json", "pyproject.toml", "Cargo.toml", "Package.swift")
_SAFE_PKG_NAME_RE = re.compile(r"^[A-Za-z0-9@._/+:\-]+$")


def _is_allowlisted_project_dir(target: Path, dev_root: Path) -> bool:
    try:
        target.relative_to(dev_root)
    except ValueError:
        return False
    return target.is_dir()


def _has_direct_manifest(directory: Path) -> bool:
    return any(
        (directory / name).is_file()
        for name in (
            "bun.lock",
            "bun.lockb",
            "package.json",
            "pyproject.toml",
            "Cargo.toml",
            "Package.swift",
            "go.mod",
        )
    )


def _find_manifest_dir_for_packages(
    project_dir: Path, packages: list[str]
) -> Path | None:
    """Return `project_dir` if it has a direct manifest, otherwise search monorepo subprojects (depth 1-2)."""
    if _has_direct_manifest(project_dir):
        return project_dir

    candidates = [
        d for d in _iter_subproject_dirs(project_dir) if _has_direct_manifest(d)
    ]
    if not candidates:
        return None
    if not packages:
        return candidates[0] if len(candidates) == 1 else None

    # Match the first subproject whose manifest/lockfile mentions one of the requested packages
    lowered = [p.lower() for p in packages if p and p.lower() != "stdlib"]
    for sub in candidates:
        for mf_name in (
            "package.json",
            "pyproject.toml",
            "Cargo.toml",
            "go.mod",
            "bun.lock",
            "uv.lock",
        ):
            mf = sub / mf_name
            if not mf.is_file():
                continue
            try:
                text = mf.read_text(encoding="utf-8", errors="ignore").lower()
            except OSError:
                continue
            if any(pkg in text for pkg in lowered):
                return sub
    return None


# Manifest of each package manager whose updates can be planned in a directory that holds
# several, such as a Bun workspace with a Cargo workspace.
MANAGER_MANIFESTS = {
    "uv": "pyproject.toml",
    "cargo": "Cargo.toml",
    "go": "go.mod",
}


def update_manager(owner: Path, update: dict[str, Any]) -> str:
    """The manager that applies `update` in `owner`, or "" for the directory's default."""
    manager = str(update.get("ecosystem", ""))
    if manager not in MANAGER_MANIFESTS:
        manager = LOCKFILE_MANAGERS.get(Path(str(update.get("location", ""))).name, "")
    if not manager:
        return ""
    try:
        default = _plan_project_update_command(owner, detect_ecosystems(owner), [])[1]
    except ValueError:
        default = ""
    return "" if manager == default else manager


def _uv_in_line(package: str, target: str) -> str:
    """uv requirement that keeps `package` on the release line of `target`."""
    line = _release_line(target)
    if line is None:
        return package
    return f"{package}<{'.'.join(map(str, (*line[:-1], line[-1] + 1)))}"


def _plan_project_update_command(
    project_dir: Path,
    ecosystems: list[str],
    packages: list[str],
    manager: str = "",
    versions: dict[str, list[str]] | None = None,
    targets: dict[str, str] | None = None,
) -> tuple[list[str], str]:
    """The update command and its manager. `manager` picks one of several in `project_dir`.

    uv and Go take the newest release, whatever its release line. `targets` ({package:
    version}) keeps uv on the line of the target and gives Go the exact version.
    `versions` holds the locked versions of each package. Cargo needs `name@version` when
    Cargo.lock holds a crate twice.
    """
    clean_pkgs = [p.strip() for p in packages if p.strip()]
    for pkg in clean_pkgs:
        if pkg.startswith("-") or not _SAFE_PKG_NAME_RE.match(pkg):
            raise ValueError(f"Invalid package name: {pkg}")

    manifest = MANAGER_MANIFESTS.get(manager, "")
    prefer = manager if manifest and (project_dir / manifest).is_file() else ""

    def wants(label: str) -> bool:
        return prefer in ("", label)

    if not prefer and (
        (project_dir / "bun.lock").is_file() or (project_dir / "bun.lockb").is_file()
    ):
        bun = shutil.which("bun") or "/opt/homebrew/bin/bun"
        return ([bun, "update"] + clean_pkgs, "bun")
    if not prefer and (project_dir / "pnpm-lock.yaml").is_file():
        pnpm = shutil.which("pnpm") or "/opt/homebrew/bin/pnpm"
        return ([pnpm, "update"] + clean_pkgs, "pnpm")
    if not prefer and (project_dir / "yarn.lock").is_file():
        yarn = shutil.which("yarn") or "/opt/homebrew/bin/yarn"
        return ([yarn, "upgrade"] + clean_pkgs, "yarn")
    if not prefer and (project_dir / "package.json").is_file():
        if "Bun" in ecosystems:
            bun = shutil.which("bun") or "/opt/homebrew/bin/bun"
            return ([bun, "update"] + clean_pkgs, "bun")
        npm = shutil.which("npm") or "/opt/homebrew/bin/npm"
        return ([npm, "update"] + clean_pkgs, "npm")
    if wants("uv") and (project_dir / "pyproject.toml").is_file():
        uv = shutil.which("uv") or "/opt/homebrew/bin/uv"
        if clean_pkgs:
            args = [uv, "lock", *uv_cooldown(project_dir)]
            for pkg in clean_pkgs:
                target = (targets or {}).get(pkg, "")
                args += ["--upgrade-package", _uv_in_line(pkg, target)]
            return (args, "uv")
        return ([uv, "lock", "--upgrade", *uv_cooldown(project_dir)], "uv")
    if wants("cargo") and (project_dir / "Cargo.toml").is_file():
        cargo = shutil.which("cargo") or "cargo"
        if clean_pkgs:
            args = [cargo, "update"]
            for pkg in clean_pkgs:
                for locked in (versions or {}).get(pkg) or [""]:
                    args += ["-p", f"{pkg}@{locked}" if locked else pkg]
            return (args, "cargo")
        return ([cargo, "update"], "cargo")
    if not prefer and (project_dir / "Package.swift").is_file():
        swift = shutil.which("swift") or "/usr/bin/swift"
        return ([swift, "package", "update"], "swift")
    if wants("go") and (project_dir / "go.mod").is_file():
        go = shutil.which("go") or "/opt/homebrew/bin/go"
        mod_pkgs = [p for p in clean_pkgs if p.lower() != "stdlib"]
        if mod_pkgs:
            wanted = {
                p: f"v{t}" for p, t in (targets or {}).items() if _parse_semver(t)
            }
            return (
                [go, "get"] + [f"{p}@{wanted.get(p, 'latest')}" for p in mod_pkgs],
                "go",
            )
        return ([go, "get", "-u", "./..."], "go")
    raise ValueError(f"No supported package manager detected in {project_dir}")


def remediate_project_update(
    raw_path: str,
    *,
    packages: list[str] | None = None,
    targets: dict[str, str] | None = None,
    run_tests: bool = False,
    apply: bool = False,
    auto_rollback: bool = True,
    on_step: Any = None,
    dev_root: Path | None = None,
    log_path: Path = DEFAULT_LOG_PATH,
    ecosystem: str = "",
    versions: dict[str, list[str]] | None = None,
) -> dict[str, Any]:
    """Preview or apply a dependency update inside a ~/Developer project.

    `ecosystem` picks the package manager where the directory has several (`update_manager`).

    Backs up the manifest and lockfiles first. A failed update command restores them. With
    `run_tests`, a smoke test that passed before the update but fails after it restores them
    too, unless `auto_rollback` is off. `targets` ({package: version}) first raises direct
    npm/Bun specs that would hold a package below its target (exact pins, 0.x ranges).
    """
    allowed_root = (dev_root or (Path.home() / "Developer")).expanduser().resolve()
    project_dir = Path(raw_path).expanduser().resolve()
    if not _is_allowlisted_project_dir(project_dir, allowed_root):
        raise ValueError(f"Project path must be inside {allowed_root}: {raw_path}")

    pkg_list = list(packages or [])
    for pkg in pkg_list:
        if pkg.startswith("-") or not _SAFE_PKG_NAME_RE.match(pkg):
            raise ValueError(f"Invalid package name: {pkg}")

    target_dir = _find_manifest_dir_for_packages(project_dir, pkg_list)
    if target_dir is None:
        has_stdlib = any(p.lower() == "stdlib" for p in pkg_list)
        pkg_desc = ", ".join(pkg_list) if pkg_list else "selected packages"
        explanation = [
            f"Project: {project_dir}",
            f"Requested: {pkg_desc}",
            "",
            "Cannot auto-update from the monorepo root because no manifest (package.json, pyproject.toml, Cargo.toml, go.mod, Package.swift) in this repo declares these packages.",
        ]
        if has_stdlib:
            explanation.append(
                "• `stdlib` is the Go standard library inside a compiled Go binary — upgrade Go (`brew upgrade go`) and rebuild, or verify if it comes from a vendored/cached binary."
            )
        explanation.append(
            "• Tip: Click 'Audit with' an agent on this project to see which exact binary or subproject produced these findings, or record an 'accept' verdict if it's a bundled/unused binary."
        )
        return {
            "id": uuid.uuid4().hex[:12],
            "action": "project-update",
            "path": str(project_dir),
            "ecosystem": "monorepo",
            "packages": pkg_list,
            "command": "",
            "smoke_test_command": "",
            "dirty_count": read_git_summary(project_dir)["dirty_count"],
            "warnings": [
                "Manual review needed — finding comes from a monorepo subproject or compiled binary."
            ],
            "diff": "\n".join(explanation),
            "changed": False,
            "applied": False,
            "reversible": False,
            "summary": f"Manual review required for {project_dir.name} ({pkg_desc})",
        }

    ecosystems = detect_ecosystems(target_dir)
    cmd, eco_label = _plan_project_update_command(
        target_dir, ecosystems, pkg_list, ecosystem, versions, targets
    )
    git_info = read_git_summary(project_dir)
    smoke_cmd = detect_smoke_test_command(target_dir, ecosystems)
    present_lockfiles = [
        target_dir / name for name in _LOCKFILE_NAMES if (target_dir / name).is_file()
    ]

    cmd_display = " ".join(cmd)
    pkg_desc = ", ".join(pkg_list) if pkg_list else "all eligible packages"
    warnings: list[str] = []
    if git_info["dirty_count"] > 0:
        warnings.append(
            f"Repo has {counted(git_info['dirty_count'], 'uncommitted change')} — lockfile backups will still be created."
        )
    if any(p.lower() == "stdlib" for p in pkg_list):
        warnings.append(
            "`stdlib` requires upgrading your Go toolchain (`brew upgrade go`) and rebuilding."
        )

    detail_lines = [
        f"Project: {target_dir}",
        f"Ecosystem: {eco_label}",
        f"Command: {cmd_display}",
        f"Packages: {pkg_desc}",
        f"Backed-up files: {', '.join(p.name for p in present_lockfiles) or 'none'}",
    ]
    if smoke_cmd:
        detail_lines.append(
            f"Smoke test: {' '.join(smoke_cmd)}{' (will run after update)' if run_tests else ' (optional)'}"
        )
    for w in warnings:
        detail_lines.append(f"Warning: {w}")

    result: dict[str, Any] = {
        "id": uuid.uuid4().hex[:12],
        "action": "project-update",
        "path": str(target_dir),
        "ecosystem": eco_label,
        "packages": pkg_list,
        "command": cmd_display,
        "smoke_test_command": " ".join(smoke_cmd),
        "dirty_count": git_info["dirty_count"],
        "warnings": warnings,
        "diff": "\n".join(detail_lines),
        "changed": True,
        "applied": False,
        "reversible": bool(present_lockfiles),
        "summary": f"Update {target_dir.name} ({pkg_desc}) via {eco_label}",
    }

    if not apply:
        return result

    def run_update() -> str:
        if eco_label in ("bun", "npm", "pnpm", "yarn") and targets:
            _raise_npm_specs(target_dir / "package.json", targets)
        proc = subprocess.run(
            cmd, cwd=str(target_dir), capture_output=True, text=True, timeout=300
        )
        tail = _tail(proc.stdout + "\n" + proc.stderr, 30)
        if proc.returncode != 0:
            raise RuntimeError(
                tail or f"{eco_label} update exited with {proc.returncode}"
            )
        return tail

    g = _guarded_change(
        target_dir,
        eco_label,
        run_update,
        smoke_cmd,
        run_tests=run_tests,
        auto_rollback=auto_rollback,
        on_step=on_step,
    )
    changed, rolled_back, test_passed = g["changed"], g["rolled_back"], g["test_passed"]
    baseline_failed, backups, output_tail, test_output = (
        g["baseline_failed"],
        g["backups"],
        g["output"],
        g["test_output"],
    )

    result["applied"] = not rolled_back
    result["changed"] = changed and not rolled_back
    result["backups"] = backups
    result["output"] = output_tail
    result["test_passed"] = test_passed
    result["checked_files"] = g["checked_files"]
    result["test_output"] = test_output
    result["baseline_failed"] = baseline_failed
    result["rolled_back"] = rolled_back
    result["known_failures"], result["new_failures"] = (
        g["known_failures"],
        g["new_failures"],
    )
    result["timestamp"] = _utc_now()
    if not changed:
        result["status"] = "unchanged"
        result["summary"] = (
            f"{target_dir.name}: no newer version inside the declared ranges ({pkg_desc})"
        )
    elif rolled_back:
        result["status"] = "rolled_back"
        new = f": {', '.join(g['new_failures'][:3])}" if g["new_failures"] else ""
        result["summary"] = (
            f"{target_dir.name}: the update broke the smoke test{new}, so Sjel restored the lockfiles ({pkg_desc})"
        )
    elif test_passed is False:
        result["status"] = "test_failed"
        note = " (it also failed before the update)" if baseline_failed else ""
        result["summary"] = (
            f"Updated {target_dir.name} ({pkg_desc}) · smoke test FAILED{note} · rollback in History"
        )
    elif test_passed is True:
        result["status"] = "updated"
        known = (
            f"no new failures ({g['known_failures']} failed before too)"
            if baseline_failed
            else "passed"
        )
        result["summary"] = (
            f"Updated {target_dir.name} ({pkg_desc}) · smoke test {known}"
        )
    else:
        result["status"] = "updated"
        result["summary"] = f"Updated {target_dir.name} ({pkg_desc})"
    if changed:
        _append_log(result, log_path=log_path)
    return result


def _raise_npm_specs(pkg_json: Path, targets: dict[str, str]) -> list[str]:
    """Raise plain specs of direct dependencies to their target, keeping the style (`^`, `~`, exact).

    Never lowers a spec and leaves ranges such as `>=1 <2`, tags and `workspace:` alone.
    The caller chose the targets by risk tier, so a change of release line is intended.
    """
    original = pkg_json.read_text(encoding="utf-8")
    data = json.loads(original)
    edited, raised = original, []
    for pkg, target in targets.items():
        for section in _DEP_SECTIONS:
            spec = (data.get(section) or {}).get(pkg)
            m = _PLAIN_SPEC_RE.match(str(spec)) if spec is not None else None
            if not m or (_parse_semver(m.group(2)) or (0, 0, 0)) >= (
                _parse_semver(target) or (0, 0, 0)
            ):
                continue
            pattern = re.compile(
                r'("' + re.escape(pkg) + r'"\s*:\s*")' + re.escape(str(spec)) + '"'
            )
            edited, n = pattern.subn(
                lambda mm, m=m, target=target: mm.group(1) + m.group(1) + target + '"',
                edited,
                count=1,
            )
            if n:
                raised.append(f"{pkg} {spec} → {m.group(1)}{target}")
    if raised:
        pkg_json.write_text(edited, encoding="utf-8")
    return raised


def dependency_hashes(backups: list[dict[str, str]]) -> dict[str, str]:
    """Bind the check result to the exact dependency files, without logging their contents."""
    return {
        b["original"]: hashlib.sha256(Path(b["original"]).read_bytes()).hexdigest()
        for b in backups
    }


def locked_versions(lockfile: Path) -> dict[str, set[str]] | None:
    """Versions of each package in a lockfile, or None if Sjel cannot read this format."""
    found: dict[str, set[str]] = {}

    def add(name: Any, version: Any) -> None:
        if name and version:
            found.setdefault(str(name), set()).add(str(version))

    try:
        text = lockfile.read_text(encoding="utf-8")
        if lockfile.name in ("uv.lock", "Cargo.lock", "poetry.lock"):
            for p in tomllib.loads(text).get("package", []):
                add(p.get("name"), p.get("version"))
        elif lockfile.name == "package-lock.json":
            for path, p in json.loads(text).get("packages", {}).items():
                add(path.rpartition("node_modules/")[2], p.get("version"))
        elif lockfile.name == "bun.lock":
            for name, version in re.findall(
                r'^\s+"[^"]+": \["(@?[^@"]+)@([^"]+)"', text, re.MULTILINE
            ):
                add(name, version)
        elif lockfile.name in ("go.mod", "go.sum"):
            for name, version in re.findall(
                r"^\s*(?:require )?(\S+) (v[^\s/]+)", text, re.MULTILINE
            ):
                add(name, version)
        else:
            return None
    except (OSError, ValueError, AttributeError):
        return None
    return found


def changed_packages(backups: list[dict[str, str]]) -> set[str] | None:
    """Packages whose locked version differs from the backup, or None if that is unknown."""
    names: set[str] = set()
    known = False
    for b in backups:
        new, old = Path(b["original"]), Path(b["backup"])
        if new.name in _MANIFEST_NAMES or new.read_bytes() == old.read_bytes():
            continue
        after, before = locked_versions(new), locked_versions(old)
        if not after or not before:
            return None
        known = True
        names |= {n for n in after | before if after.get(n) != before.get(n)}
    return names if known else None


def _guarded_change(
    target_dir: Path,
    eco_label: str,
    mutate: Any,
    smoke_cmd: list[str],
    *,
    run_tests: bool,
    auto_rollback: bool = True,
    on_step: Any = None,
) -> dict[str, Any]:
    """Back up manifest and lockfiles, run `mutate()`, and keep the change only if it is safe.

    The smoke test always runs after the change. Only when it fails does it also run without
    the change, to compare: a pass needs no comparison, and project tests can take minutes.
    If `mutate` raises, or the test shows a failure that is new, the files are restored and
    packages reinstalled. A test that also fails without the change is compared by failing
    test names: no new name means the change is applied again and passes
    (`known_failures` counts the old ones). If the names cannot be read, the test cannot judge
    the change, so the change stays with `test_passed` False and `baseline_failed` set.
    `on_step(name)` reports progress: "updating", "testing", "baseline test", "restoring".
    """
    step = on_step or (lambda _name: None)
    baseline_failed = False
    known: set[str] = set()
    stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    backup_dir = BACKUP_ROOT / f"{target_dir.name}-{stamp}-{uuid.uuid4().hex[:4]}"
    backups: list[dict[str, str]] = []
    for lf in (target_dir / name for name in _LOCKFILE_NAMES):
        if lf.is_file():
            backup_dir.mkdir(parents=True, exist_ok=True)
            shutil.copy2(lf, backup_dir / lf.name)
            backups.append({"original": str(lf), "backup": str(backup_dir / lf.name)})

    step("updating")
    try:
        output = mutate() or ""
    except Exception as exc:
        step("restoring")
        _restore_backups(backups)
        _reinstall(target_dir, eco_label)
        raise RuntimeError(
            f"{exc}\nThe change failed. Sjel restored the manifest and lockfiles."
        ) from exc

    changed = any(
        Path(b["original"]).read_bytes() != Path(b["backup"]).read_bytes()
        for b in backups
    )
    if not changed and backup_dir.exists():
        shutil.rmtree(backup_dir, ignore_errors=True)
        backups = []
    test_passed: bool | None = None
    test_output = ""
    rolled_back = False
    new_failures: list[str] = []
    if run_tests and smoke_cmd and changed:
        step("testing")
        _install_test_browser(target_dir)
        candidate = dependency_hashes(backups)
        test_passed, test_output, after = _run_smoke_test(smoke_cmd, target_dir)
        if dependency_hashes(backups) != candidate:
            raise RuntimeError(
                f"Dependency files changed during the project check. Review the checkout. Backups: {backup_dir}"
            )
        if not test_passed:
            applied = {b["original"]: Path(b["original"]).read_bytes() for b in backups}
            step("restoring")
            _restore_backups(backups)
            restored = _reinstall(target_dir, eco_label)
            # Without the old packages the comparison would fail for its own reasons and
            # excuse a broken change. Then the new failure counts.
            if restored:
                _install_test_browser(target_dir)
                step("baseline test")
                baseline_ok, _, known = _run_smoke_test(smoke_cmd, target_dir)
                baseline_failed = not baseline_ok
            if baseline_failed and known:
                new_failures = sorted(after - known)
                test_passed = bool(after) and not new_failures
            comparable = not baseline_failed or bool(known)
            rolled_back = not test_passed and auto_rollback and comparable
            if not rolled_back:
                step("updating")
                for original, content in applied.items():
                    Path(original).write_bytes(content)
                _reinstall(target_dir, eco_label)
                _install_test_browser(target_dir)
    return {
        "checked_files": candidate if test_passed else {},
        "known_failures": len(known),
        "new_failures": new_failures,
        "backups": backups,
        "changed": changed,
        "output": output,
        "test_passed": test_passed,
        "test_output": test_output,
        "baseline_failed": baseline_failed,
        "rolled_back": rolled_back,
    }


def _release_line(version: str) -> tuple[int, ...] | None:
    """Major for >= 1.0, major and minor for 0.x: versions on one line are compatible."""
    v = _parse_semver(version)
    if v is None:
        return None
    return (v[0], v[1]) if v[0] == 0 else (v[0],)


_PLAIN_SPEC_RE = re.compile(r"^([~^]?)(\d+\.\d+\.\d+\S*)$")
_DEP_SECTIONS = ("dependencies", "devDependencies", "optionalDependencies")


def _installed_npm_versions(project_dir: Path, package: str) -> list[str]:
    nm = project_dir / "node_modules"
    manifests = [nm / package / "package.json"] + list(
        nm.glob(f"**/node_modules/{package}/package.json")
    )
    versions = []
    for m in manifests:
        try:
            versions.append(
                str(json.loads(m.read_text(encoding="utf-8")).get("version", ""))
            )
        except (OSError, ValueError):
            continue
    return sorted({v for v in versions if v})


def plan_security_pin(project_dir: Path, package: str, fix: str) -> dict[str, Any]:
    """Choose how to force a security fix that the declared ranges do not allow.

    - direct npm/Bun dependency: raise its spec to the fix, keeping the pin style (exact, ^, ~)
    - transitive npm/Bun dependency: add an `overrides` entry for the package
    - Cargo: `cargo update -p <pkg> --precise <fix>`; Cargo refuses an incompatible version
    The fix must be on the release line of every installed copy. Raises ValueError otherwise.
    """
    fix_line = _release_line(fix)
    if fix_line is None:
        raise ValueError(f"fix version '{fix}' is not a plain version")
    pkg_json = project_dir / "package.json"
    if pkg_json.is_file():
        data = json.loads(pkg_json.read_text(encoding="utf-8"))
        eco = (
            "bun"
            if any((project_dir / n).is_file() for n in ("bun.lock", "bun.lockb"))
            else "npm"
        )
        for section in _DEP_SECTIONS:
            spec = (data.get(section) or {}).get(package)
            if spec is None:
                continue
            m = _PLAIN_SPEC_RE.match(str(spec))
            if not m:
                raise ValueError(
                    f"{package} is declared as '{spec}', not a plain version"
                )
            if (_parse_semver(m.group(2)) or (0, 0, 0)) >= (
                _parse_semver(fix) or (0, 0, 0)
            ):
                return {"strategy": "satisfied", "eco": eco, "from": spec, "to": spec}
            if _release_line(m.group(2)) != fix_line:
                raise ValueError(
                    f"{package} {m.group(2)} → {fix} changes the release line (breaking)"
                )
            return {
                "strategy": "direct",
                "eco": eco,
                "section": section,
                "from": spec,
                "to": m.group(1) + fix,
            }
        installed = _installed_npm_versions(project_dir, package)
        if not installed:
            raise ValueError(f"{package} is not installed in node_modules")
        if all(
            (_parse_semver(v) or (0, 0, 0)) >= (_parse_semver(fix) or (0, 0, 0))
            for v in installed
        ):
            return {
                "strategy": "satisfied",
                "eco": eco,
                "from": ", ".join(installed),
                "to": fix,
            }
        if any(_release_line(v) != fix_line for v in installed):
            raise ValueError(
                f"installed {package} versions {', '.join(installed)} span release lines; an override would break one"
            )
        return {
            "strategy": "override",
            "eco": eco,
            "from": ", ".join(installed),
            "to": fix,
        }
    if (project_dir / "Cargo.lock").is_file():
        lock = (project_dir / "Cargo.lock").read_text(encoding="utf-8", errors="ignore")
        locked = re.findall(
            r'name = "' + re.escape(package) + r'"\nversion = "([^"]+)"', lock
        )
        if not locked:
            raise ValueError(f"{package} is not in Cargo.lock")
        if all(
            (_parse_semver(v) or (0, 0, 0)) >= (_parse_semver(fix) or (0, 0, 0))
            for v in locked
        ):
            return {
                "strategy": "satisfied",
                "eco": "cargo",
                "from": ", ".join(locked),
                "to": fix,
            }
        old = [v for v in locked if _release_line(v) == fix_line]
        if not old:
            raise ValueError(
                f"locked {package} {', '.join(locked)} is on another release line than {fix}"
            )
        return {"strategy": "cargo-precise", "eco": "cargo", "from": old[0], "to": fix}
    raise ValueError("no automatic strategy for this ecosystem")


def _write_json_like(path: Path, data: dict[str, Any], original: str) -> None:
    """Write JSON with the file's own indentation (tab or N spaces) and final newline."""
    m = re.search(r"\n([ \t]+)\S", original)
    indent: Any = m.group(1) if m else 2
    path.write_text(
        json.dumps(data, indent=indent, ensure_ascii=False)
        + ("\n" if original.endswith("\n") else ""),
        encoding="utf-8",
    )


def _apply_security_pin(project_dir: Path, package: str, plan: dict[str, Any]) -> str:
    tool = shutil.which(plan["eco"]) or plan["eco"]
    if plan["strategy"] in ("direct", "override"):
        pkg_json = project_dir / "package.json"
        original = pkg_json.read_text(encoding="utf-8")
        if plan["strategy"] == "direct":
            pattern = re.compile(
                r'("'
                + re.escape(package)
                + r'"\s*:\s*")'
                + re.escape(plan["from"])
                + '"'
            )
            edited, n = pattern.subn(
                lambda m: m.group(1) + plan["to"] + '"', original, count=1
            )
            if n != 1:
                raise RuntimeError(
                    f'could not find "{package}": "{plan["from"]}" in package.json'
                )
            pkg_json.write_text(edited, encoding="utf-8")
        else:
            data = json.loads(original)
            data.setdefault("overrides", {})[package] = plan["to"]
            _write_json_like(pkg_json, data, original)
        cmd = [tool, "install"]
    else:
        cmd = [
            tool,
            "update",
            "-p",
            f"{package}@{plan['from']}",
            "--precise",
            plan["to"],
        ]
    proc = subprocess.run(
        cmd, cwd=str(project_dir), capture_output=True, text=True, timeout=300
    )
    if proc.returncode != 0:
        raise RuntimeError(
            _tail(proc.stdout + "\n" + proc.stderr, 15) or f"{' '.join(cmd)} failed"
        )
    return _tail(proc.stdout + "\n" + proc.stderr, 15)


def remediate_security_pin(
    raw_path: str, *, package: str, fix: str, **options: Any
) -> dict[str, Any]:
    """Preview or apply one security fix beyond the declared range (see `plan_security_pin`)."""
    return remediate_security_pins(raw_path, fixes=[(package, fix)], **options)


def remediate_security_pins(
    raw_path: str,
    *,
    fixes: list[tuple[str, str]],
    run_tests: bool = True,
    apply: bool = False,
    dev_root: Path | None = None,
    log_path: Path = DEFAULT_LOG_PATH,
) -> dict[str, Any]:
    """Preview or apply several security fixes of one folder as one change with one check.

    All of them stay, or none. `fixes` holds (package, fixed version) pairs.
    """
    allowed_root = (dev_root or (Path.home() / "Developer")).expanduser().resolve()
    project_dir = Path(raw_path).expanduser().resolve()
    if not _is_allowlisted_project_dir(project_dir, allowed_root):
        raise ValueError(f"Project path must be inside {allowed_root}: {raw_path}")
    plans: list[tuple[str, str, dict[str, Any]]] = []
    satisfied: list[tuple[str, str, dict[str, Any]]] = []
    for package, fix in fixes:
        if package.startswith("-") or not _SAFE_PKG_NAME_RE.match(package):
            raise ValueError(f"Invalid package name: {package}")
        plan = plan_security_pin(project_dir, package, fix)
        (satisfied if plan["strategy"] == "satisfied" else plans).append(
            (package, fix, plan)
        )
    if not plans:
        return {
            "action": "security-pin",
            "path": str(project_dir),
            "strategy": "satisfied",
            "status": "satisfied",
            "changed": False,
            "applied": False,
            "diff": "\n".join(
                f"{package} is already at {plan['from']}"
                for package, _, plan in satisfied
            ),
            "summary": f"{project_dir.name}: "
            + ", ".join(f"{package} already ≥ {fix}" for package, fix, _ in satisfied),
        }

    def how(package: str, fix: str, plan: dict[str, Any]) -> str:
        return {
            "direct": f'package.json {plan.get("section")}: "{package}": "{plan["from"]}" → "{plan["to"]}", then {plan["eco"]} install',
            "override": f'package.json overrides: "{package}": "{plan["to"]}" (installed: {plan["from"]}), then {plan["eco"]} install',
            "cargo-precise": f"cargo update -p {package}@{plan['from']} --precise {fix}",
        }[plan["strategy"]]

    def apply_all() -> str:
        output = []
        for package, fix, _ in plans:
            # An earlier fix of the group can move this package, so plan again.
            plan = plan_security_pin(project_dir, package, fix)
            if plan["strategy"] != "satisfied":
                output.append(_apply_security_pin(project_dir, package, plan))
        return "\n".join(output)

    eco = plans[0][2]["eco"]
    if any(plan["eco"] != eco for _, _, plan in plans):
        raise ValueError("The fixes need different package managers.")
    names = ", ".join(f"{package} {fix}" for package, fix, _ in plans)
    strategy = ", ".join(dict.fromkeys(plan["strategy"] for _, _, plan in plans))
    result: dict[str, Any] = {
        "id": uuid.uuid4().hex[:12],
        "action": "security-pin",
        "path": str(project_dir),
        "ecosystem": eco,
        "packages": [package for package, _, _ in plans],
        "strategy": strategy,
        "diff": "\n".join(how(*entry) for entry in plans),
        "changed": True,
        "applied": False,
        "summary": f"Force {names} in {project_dir.name} ({strategy})",
    }
    if not apply:
        return result
    smoke_cmd = detect_smoke_test_command(project_dir, detect_ecosystems(project_dir))
    g = _guarded_change(project_dir, eco, apply_all, smoke_cmd, run_tests=run_tests)
    result.update(g)
    result["smoke_test_command"] = " ".join(smoke_cmd)
    result["applied"] = g["changed"] and not g["rolled_back"]
    result["timestamp"] = _utc_now()
    if not g["changed"]:
        status, text = "unchanged", f"{names} changed nothing"
    elif g["rolled_back"]:
        status, text = "rolled_back", f"forcing {names} broke the smoke test, restored"
    elif g["test_passed"] is False:
        status, text = (
            "test_failed",
            f"forced {names}, smoke test FAILED (failed before too)",
        )
    else:
        status, text = "updated", f"forced {names} ({strategy})"
    result["status"], result["summary"] = status, f"{project_dir.name}: {text}"
    if g["changed"]:
        _append_log(
            {**result, "action": "project-update"}, log_path=log_path
        )  # same rollback path
    return result


RISK_TIERS = ("safe", "review", "breaking")


def plan_update_all(
    overview: dict[str, Any], *, max_risk: str = "review", respect_policy: bool = True
) -> dict[str, Any]:
    """Group every pending project update by the directory whose manifest owns it.

    With `respect_policy`, only projects with the `auto` policy are planned. Client and fork
    projects are updated only when one project is named explicitly.

    A finding inside a compiled binary (Go `stdlib` in esbuild) maps to the package that ships
    the binary. Several findings with one owner become one update job.

    `targets` holds the version each package should reach: the update's `latest`, or for a
    binary owner the newer release the overview found (`owner_target`). The apply step raises
    direct npm/Bun specs to them, so exact pins and 0.x ranges do not block a planned update.
    """
    limit = RISK_TIERS.index(max_risk)
    jobs: dict[str, dict[str, Any]] = {}
    skipped: list[dict[str, str]] = []
    snoozed = 0
    for project in overview.get("projects", []):
        policy = project.get("policy", "auto")
        if (
            respect_policy
            and policy != "auto"
            and any(not u.get("snoozed") for u in project.get("updates", []))
        ):
            skipped.append(
                {
                    "update": project["name"],
                    "reason": f"policy '{policy}': update it from its own row",
                }
            )
            continue
        for u in project.get("updates", []):
            label = f"{project['name']}: {u['package']} {u.get('current', '')} → {u.get('latest', '')}"
            if u.get("snoozed"):
                snoozed += 1
                continue
            if not u.get("auto_updatable", True):
                skipped.append(
                    {
                        "update": label,
                        "reason": u.get("blocked_reason")
                        or "needs a manual fix (no manifest owns it, or the advisory says remove)",
                    }
                )
                continue
            risk = str(u.get("risk", "review"))
            if risk not in RISK_TIERS or RISK_TIERS.index(risk) > limit:
                skipped.append(
                    {
                        "update": label,
                        "reason": f"risk '{risk}' is above --max-risk {max_risk}",
                    }
                )
                continue
            owner = str(u.get("owner_path") or project["path"])
            pkg = str(u.get("owner_package") or u["package"])
            manager = update_manager(Path(owner), u)
            job = jobs.setdefault(
                f"{owner}\0{manager}",
                {
                    "path": owner,
                    "ecosystem": manager,
                    "name": Path(owner).name,
                    "packages": [],
                    "updates": [],
                    "owners": [],  # the package that each line of `updates` raises
                    "fixes": [],
                    "kinds": set(),
                    "targets": {},
                    "versions": {},
                },
            )
            if pkg not in job["packages"]:
                job["packages"].append(pkg)
            locked = str(u.get("current", ""))
            if pkg == u["package"] and locked:
                seen = job["versions"].setdefault(pkg, [])
                if locked not in seen:
                    seen.append(locked)
            target = str(
                u.get("owner_target")
                or (u.get("latest", "") if pkg == u["package"] else "")
            )
            if (
                target
                and _parse_semver(target)
                and _parse_semver(target)
                > (_parse_semver(job["targets"].get(pkg, "")) or (0, 0, 0))
            ):
                job["targets"][pkg] = target
            job["owners"].append(pkg)
            job["updates"].append(
                f"{label} ({risk}{', ' + u['vuln'] if u.get('vuln') else ''})"
            )
            if u.get("kind") == "security":
                job["fixes"].append(
                    {
                        "project": project["name"],
                        "package": u["package"],
                        "owner_package": pkg,
                        "current": str(u.get("current", "")),
                        "fix": str(u.get("latest", "")),
                        "vuln": str(u.get("vuln", "")),
                        "aliases": u.get("aliases", ""),
                        "kev": u.get("kev", False),
                        "severity": str(u.get("severity", "")),
                    }
                )
            job["kinds"].add(str(u.get("kind", "routine")))
    ordered = sorted(
        jobs.values(), key=lambda j: ("security" not in j["kinds"], j["name"].lower())
    )
    for job in ordered:
        job["kinds"] = sorted(job["kinds"])
    return {
        "max_risk": max_risk,
        "jobs": ordered,
        "skipped": skipped,
        "snoozed": snoozed,
    }


def remediate_update_all(
    *,
    max_risk: str = "review",
    security_only: bool = False,
    group: str = "",
    project: str = "",
    run_tests: bool = True,
    apply: bool = False,
    log_path: Path = DEFAULT_LOG_PATH,
    overview: dict[str, Any] | None = None,
    progress_path: Path | None = None,
    durations_path: Path = DEFAULT_DURATIONS_PATH,
) -> dict[str, Any]:
    """Preview or apply every pending project update up to `max_risk`, one owner at a time.

    With `progress_path`, the apply step rewrites a JSON snapshot there at every step, so a UI
    can show which project runs, its step, and an estimate from the project's last duration.
    """
    if overview is None:
        overview = build_projects_overview(
            check_updates=not security_only, group_filter=group, project_filter=project
        )
    plan = plan_update_all(overview, max_risk=max_risk, respect_policy=not project)
    jobs = plan["jobs"]
    lines = [
        f"{counted(len(jobs), 'project')} to update · max risk: {max_risk}"
        + (
            " · security fixes only"
            if security_only
            else " · security fixes and routine updates"
        ),
        "",
    ]
    for job in jobs:
        what = ", ".join(
            f"{p} → {job['targets'][p]}" if p in job["targets"] else p
            for p in job["packages"]
        )
        lines.append(
            f"• {job['path'].replace(str(Path.home()), '~')}  →  update {what}"
        )
        lines += [f"    {u}" for u in job["updates"]]
    if plan["skipped"]:
        lines += ["", f"Skipped ({len(plan['skipped'])}):"]
        lines += [f"  – {s['update']}: {s['reason']}" for s in plan["skipped"]]
    if plan["snoozed"]:
        lines += ["", f"{counted(plan['snoozed'], 'snoozed update')} not included."]
    if run_tests:
        lines += [
            "",
            "Each project runs its smoke test before and after the update. A new failure restores the lockfiles.",
        ]

    result: dict[str, Any] = {
        "id": uuid.uuid4().hex[:12],
        "action": "update-all",
        "plan": plan,
        "changed": bool(jobs),
        "applied": False,
        "diff": "\n".join(lines),
        "summary": f"Update {counted(len(jobs), 'project')} up to '{max_risk}' risk"
        if jobs
        else "No updates to apply.",
        "warnings": [],
    }
    if not apply or not jobs:
        return result

    durations = _load_durations(durations_path)
    progress = {
        "started": time.time(),
        "jobs": [
            {
                "name": j["name"],
                "path": j["path"],
                "status": "pending",
                "step": "",
                "eta_seconds": durations.get(j["path"]),
                "seconds": None,
                "summary": "",
            }
            for j in jobs
        ],
    }
    outcomes: list[dict[str, Any]] = []
    for index, job in enumerate(jobs):
        entry = progress["jobs"][index]
        job_started = time.time()

        def on_step(name: str, entry: dict[str, Any] = entry) -> None:
            entry.update(status="running", step=name, step_started=time.time())
            if "job_started" not in entry:
                entry["job_started"] = entry["step_started"]
            _write_progress(progress_path, progress)

        on_step("planning")
        try:
            r = remediate_project_update(
                job["path"],
                packages=job["packages"],
                targets=job["targets"],
                run_tests=run_tests,
                apply=True,
                log_path=log_path,
                on_step=on_step,
                ecosystem=job.get("ecosystem", ""),
                versions=job.get("versions"),
            )
            outcomes.append(
                {
                    "path": job["path"],
                    "status": r.get("status", "updated"),
                    "summary": r["summary"],
                }
            )
        except Exception as exc:  # one failing project must not stop the others
            outcomes.append(
                {
                    "path": job["path"],
                    "status": "failed",
                    "summary": f"{job['name']}: {exc}",
                }
            )
        seconds = round(time.time() - job_started, 1)
        durations[job["path"]] = seconds
        entry.update(
            status=outcomes[-1]["status"],
            step="",
            seconds=seconds,
            summary=outcomes[-1]["summary"],
        )
        _write_progress(progress_path, progress)
    _save_durations(durations_path, durations)
    progress["finished"] = time.time()
    _write_progress(progress_path, progress)

    counts: dict[str, int] = {}
    for o in outcomes:
        counts[o["status"]] = counts.get(o["status"], 0) + 1
    result["applied"] = True
    result["outcomes"] = outcomes
    result["changed_paths"] = [
        o["path"] for o in outcomes if o["status"] in ("updated", "test_failed")
    ]
    result["summary"] = " · ".join(
        f"{n} {status.replace('_', ' ')}" for status, n in sorted(counts.items())
    )
    result["warnings"] = [
        o["summary"]
        for o in outcomes
        if o["status"] in ("failed", "rolled_back", "test_failed", "unchanged")
    ]
    return result


def _write_progress(path: Path | None, progress: dict[str, Any]) -> None:
    if path is None:
        return
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(progress), encoding="utf-8")
    tmp.replace(path)  # readers never see a half-written file


def _load_durations(path: Path) -> dict[str, float]:
    try:
        return {
            str(k): float(v)
            for k, v in json.loads(path.read_text(encoding="utf-8")).items()
        }
    except (OSError, ValueError, AttributeError):
        return {}


def _save_durations(path: Path, durations: dict[str, float]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(durations, indent=1, sort_keys=True), encoding="utf-8")


def render_update_all_text(result: dict[str, Any]) -> str:
    if not result.get("applied"):
        return result["diff"] + "\n\nPreview only. Add --apply to update."
    lines = [result["summary"], ""]
    icons = {
        "updated": "✓",
        "unchanged": "=",
        "rolled_back": "↺",
        "test_failed": "!",
        "failed": "✗",
    }
    lines += [
        f"{icons.get(o['status'], '?')} {o['summary']}" for o in result["outcomes"]
    ]
    return "\n".join(lines)


def _tail(text: str, lines: int) -> str:
    return "\n".join(text.strip().splitlines()[-lines:])


_FAILURE_PATTERNS = (
    re.compile(r"^(?:FAILED|ERROR) (\S+)"),  # pytest summary
    re.compile(r"^(?:FAIL|ERROR): (\S+ \([^)]*\))"),  # unittest
    re.compile(r"^test (\S+) \.\.\. FAILED"),  # cargo test
    re.compile(r"^\(fail\) (.+?)(?: \[[\d.]+m?s\])?$"),  # bun test
    re.compile(r"^\s*(?:FAIL|×)\s+(.+?)(?: \d+m?s)?$"),  # vitest
    re.compile(r"^(\S+\(\d+,\d+\): error TS\d+: .*)$"),  # tsc
    re.compile(r"^(\S+\.go:\d+:\d+: .*)$"),  # go build
)


def _failing_tests(output: str) -> set[str]:
    """Names of failing tests or compiler errors in test output. Empty if none can be read."""
    found = set()
    for line in output.splitlines():
        for pattern in _FAILURE_PATTERNS:
            m = pattern.match(line.rstrip())
            if m:
                found.add(m.group(1).strip())
                break
    return found


# The line that Bun and Vitest print below a test that passed its time limit.
_TIMED_OUT = re.compile(
    r"\s*(?:\^ this test timed out after|(?:TestTimeout)?Error: Test timed out in) \d"
)
# Their count of errors outside a test.
_OTHER_ERRORS = re.compile(r"^\s*(?:Errors\s+)?[1-9]\d* errors?$", re.MULTILINE)


def _only_timeouts(output: str) -> bool:
    """Every failure in the test output is a test that passed its time limit."""
    timed_out: set[str] = set()
    for line, below in itertools.pairwise(output.splitlines()):
        if _TIMED_OUT.match(below):
            timed_out |= _failing_tests(line)
    # Vitest prints each failure twice: `name`, then `file > name`.
    names = _failing_tests(output)
    return (
        bool(names)
        and not _OTHER_ERRORS.search(output)
        and all(
            any(t == name or t.endswith(f" > {name}") for t in timed_out)
            for name in names
        )
    )


def _run_smoke_test(cmd: list[str], cwd: Path) -> tuple[bool, str, set[str]]:
    """Run the smoke test. Returns (passed, output tail, names of failing tests).

    A busy Mac can push a good test over its time limit. So a run that fails only on time limits
    runs once more, and the second result counts.
    """
    passed, output, failing = _run_smoke_test_once(cmd, cwd)
    if passed or not _only_timeouts(output):
        return passed, _tail(output, 20), failing
    passed, output, failing = _run_smoke_test_once(cmd, cwd)
    note = "Second run. In the first one, tests failed only on their time limit.\n"
    return passed, note + _tail(output, 20), failing


def _run_smoke_test_once(cmd: list[str], cwd: Path) -> tuple[bool, str, set[str]]:
    """One run. Returns (passed, output, names of failing tests)."""
    # Project tests can use every core. At this priority they yield to the apps in use.
    taskpolicy = shutil.which("taskpolicy")
    clamp = [taskpolicy, "-c", "utility"] if taskpolicy else []
    try:
        proc = subprocess.run(
            [*clamp, *cmd], cwd=str(cwd), capture_output=True, text=True, timeout=600
        )
    except subprocess.TimeoutExpired:
        return False, f"{' '.join(cmd)} timed out after 600 s", set()
    output = proc.stdout + "\n" + proc.stderr
    return (
        proc.returncode == 0,
        output,
        set() if proc.returncode == 0 else _failing_tests(output),
    )


def _restore_backups(backups: list[dict[str, str]]) -> list[str]:
    restored = []
    for item in backups:
        bak = Path(item["backup"])
        if bak.is_file():
            shutil.copy2(bak, item["original"])
            restored.append(Path(item["original"]).name)
    return restored


# Commands that make installed packages match a restored lockfile again. Cargo, Swift and Go
# resolve from the lockfile on the next build, so they need no step.
_REINSTALL = {
    "bun": ["install"],
    "npm": ["install"],
    "pnpm": ["install"],
    "yarn": ["install"],
    # Without `--frozen`, uv resolves again when a setting such as `exclude-newer` changed, and
    # rewrites the lockfile that was just restored.
    "uv": ["sync", "--frozen"],
}


def _install_test_browser(project_dir: Path) -> None:
    """Fetch the Chromium build of the installed Playwright, which fixes one build per version.

    Without it, each Playwright update fails its check. A failed download shows in the check.
    """
    cli = project_dir / "node_modules/playwright-core/cli.js"
    node = shutil.which("node")
    if not node or not cli.is_file():
        return
    try:
        subprocess.run(
            [node, str(cli), "install", "chromium"],
            cwd=str(project_dir),
            capture_output=True,
            text=True,
            timeout=600,
        )
    except (OSError, subprocess.TimeoutExpired):
        pass


def _reinstall(project_dir: Path, eco_label: str) -> bool:
    """Match the installed packages to the lockfile. False if the package manager failed."""
    sub = _REINSTALL.get(eco_label)
    tool = shutil.which(eco_label) if sub else None
    if not tool:
        return True
    if eco_label == "uv" and not (project_dir / ".venv").is_dir():
        return True
    if (
        eco_label in ("bun", "npm", "pnpm", "yarn")
        and not (project_dir / "node_modules").is_dir()
    ):
        return True
    try:
        proc = subprocess.run(
            [tool, *sub],
            cwd=str(project_dir),
            capture_output=True,
            text=True,
            timeout=300,
        )
    except (OSError, subprocess.TimeoutExpired):
        return False
    return proc.returncode == 0


_INSTALL_LOCKED = {
    "bun.lock": ["bun", "install", "--frozen-lockfile"],
    "bun.lockb": ["bun", "install", "--frozen-lockfile"],
    "package-lock.json": ["npm", "ci"],
    "pnpm-lock.yaml": ["pnpm", "install", "--frozen-lockfile"],
    "yarn.lock": ["yarn", "install", "--frozen-lockfile"],
}


def install_locked(project_dir: Path) -> str:
    """Install the npm packages that the lockfile names. Returns "" or the reason it failed.

    A new worktree has no node_modules. Without them the check fails before the update, and a
    failure that the update causes looks like an old one. Other managers install on first use.
    """
    for lockfile, cmd in _INSTALL_LOCKED.items():
        if not (project_dir / lockfile).is_file():
            continue
        tool = shutil.which(cmd[0])
        if not tool:
            return f"{cmd[0]} is not installed"
        try:
            proc = subprocess.run(
                [tool, *cmd[1:]],
                cwd=str(project_dir),
                capture_output=True,
                text=True,
                timeout=600,
            )
        except subprocess.TimeoutExpired:
            return f"{' '.join(cmd)} timed out"
        if proc.returncode != 0:
            return _tail(proc.stdout + "\n" + proc.stderr, 10) or "install failed"
        return ""
    return ""


def manage_update_pin(
    action: str,
    *,
    scope: str = "",
    package: str = "",
    version: str = "",
    target: str = "",
    reason: str = "",
    pin_id: str = "",
    pins_path: Path = DEFAULT_PINS_PATH,
    apply: bool = False,
) -> dict[str, Any]:
    """List, add, or remove snoozed/pinned package versions."""
    pins = load_update_pins(pins_path)
    if action == "list":
        return {"path": str(pins_path), "pins": pins}

    if action == "add":
        if scope not in ("project", "brew"):
            raise ValueError("scope must be 'project' or 'brew'")
        if not package.strip():
            raise ValueError("package is required")
        new_pin = {
            "id": uuid.uuid4().hex[:10],
            "scope": scope,
            "target": target.strip(),
            "package": package.strip(),
            "version": version.strip() or "*",
            "reason": reason.strip() or "Snoozed from Sjel Updates",
            "created": _utc_now(),
        }
        # Deduplicate existing pin for same (scope, target, package, version)
        updated = [
            p
            for p in pins
            if not (
                p.get("scope") == new_pin["scope"]
                and p.get("target", "") == new_pin["target"]
                and p.get("package") == new_pin["package"]
                and p.get("version") == new_pin["version"]
            )
        ]
        updated.append(new_pin)
        if apply:
            pins_path.parent.mkdir(parents=True, exist_ok=True)
            pins_path.write_text(json.dumps(updated, indent=2) + "\n", encoding="utf-8")
        return {
            "action": "update-pin-add",
            "pin": new_pin,
            "applied": apply,
            "changed": True,
            "summary": f"Snoozed {new_pin['package']} {new_pin['version']}",
        }

    if action == "remove":
        remaining = [p for p in pins if p.get("id") != pin_id]
        changed = len(remaining) != len(pins)
        if apply and changed:
            pins_path.parent.mkdir(parents=True, exist_ok=True)
            pins_path.write_text(
                json.dumps(remaining, indent=2) + "\n", encoding="utf-8"
            )
        return {
            "action": "update-pin-remove",
            "id": pin_id,
            "applied": apply and changed,
            "changed": changed,
            "summary": f"Unsnoozed update pin {pin_id}"
            if changed
            else f"Pin {pin_id} not found",
        }

    raise ValueError(f"Unsupported update-pin action: {action}")


def remediate_launchagent_trash(
    raw_path: str,
    *,
    apply: bool = False,
    home: Path | None = None,
    log_path: Path = DEFAULT_LOG_PATH,
    run_launchctl: bool = True,
) -> dict[str, Any]:
    """Unload a user LaunchAgent and move its plist to ~/.Trash (reversible)."""
    home = (home or Path.home()).resolve()
    target = _expand_user_path(raw_path, home)
    allowed_dir = (home / "Library" / "LaunchAgents").resolve()
    if target.parent != allowed_dir or target.suffix != ".plist":
        raise ValueError(
            f"Only user ~/Library/LaunchAgents/*.plist items can be trashed: {raw_path}"
        )
    if not target.is_file():
        raise FileNotFoundError(f"LaunchAgent plist not found: {target}")
    uid = os.getuid()
    trash_dir = home / ".Trash"
    stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    dest = trash_dir / target.name
    if dest.exists():
        dest = trash_dir / f"{target.stem}-{stamp}{target.suffix}"

    result: dict[str, Any] = {
        "id": uuid.uuid4().hex[:12],
        "action": "launchagent-trash",
        "path": str(target),
        "trash_path": str(dest),
        "command": f"launchctl bootout gui/{uid} {target} && mv {target} {dest}",
        "applied": False,
        "changed": True,
        "reversible": True,
        "summary": f"Unload and move LaunchAgent {target.name} to Trash",
    }
    if apply:
        if run_launchctl:
            subprocess.run(
                ["launchctl", "bootout", f"gui/{uid}", str(target)],
                capture_output=True,
                text=True,
                timeout=15,
            )
        trash_dir.mkdir(parents=True, exist_ok=True)
        shutil.move(str(target), str(dest))
        result["applied"] = True
        result["timestamp"] = _utc_now()
        _append_log(result, log_path=log_path)
    return result


def remediate_clean_caches(
    raw_path: str,
    *,
    apply: bool = False,
    dev_root: Path | None = None,
    log_path: Path = DEFAULT_LOG_PATH,
) -> dict[str, Any]:
    """Preview or delete regeneratable build/dependency caches (node_modules, .venv, .build, target) inside ~/Developer."""
    allowed_root = (dev_root or (Path.home() / "Developer")).expanduser().resolve()
    project_dir = Path(raw_path).expanduser().resolve()
    if not _is_allowlisted_project_dir(project_dir, allowed_root):
        raise ValueError(f"Project path must be inside {allowed_root}: {raw_path}")

    dirs, total_bytes = scan_reclaimable_caches(project_dir)
    mb = total_bytes / (1024 * 1024)
    size_label = f"{mb / 1024:.2f} GB" if mb >= 1024 else f"{mb:.1f} MB"
    detail_lines = [
        f"Project: {project_dir}",
        f"Directories to remove ({size_label}):",
    ] + [f"  - {project_dir / d}" for d in dirs]
    if not dirs:
        detail_lines.append("  (none)")

    result: dict[str, Any] = {
        "id": uuid.uuid4().hex[:12],
        "action": "clean-caches",
        "path": str(project_dir),
        "dirs": dirs,
        "bytes": total_bytes,
        "diff": "\n".join(detail_lines),
        "changed": bool(dirs),
        "applied": False,
        "reversible": False,
        "summary": f"Reclaim {size_label} of build caches in {project_dir.name} ({', '.join(dirs)})"
        if dirs
        else f"No reclaimable caches in {project_dir.name}",
    }
    if apply and dirs:
        for d in dirs:
            target = project_dir / d
            if target.is_dir() and not target.is_symlink():
                shutil.rmtree(target)
        result["applied"] = True
        result["timestamp"] = _utc_now()
        _append_log(result, log_path=log_path)
    return result


def manage_keep_item(
    action: str,
    *,
    scope: str = "",
    name: str = "",
    keep_path: Path = DEFAULT_KEEP_PATH,
    apply: bool = False,
) -> dict[str, Any]:
    """List, add, or remove items explicitly marked 'Keep' (excluded from Unused/Cleanup)."""
    items: list[dict[str, Any]] = []
    if keep_path.is_file():
        try:
            raw = json.loads(keep_path.read_text(encoding="utf-8"))
            if isinstance(raw, list):
                items = [r for r in raw if isinstance(r, dict)]
        except Exception:
            items = []

    if action == "list":
        return {"path": str(keep_path), "items": items}

    clean_name = name.strip()
    if scope not in ("app", "brew", "agent"):
        raise ValueError("scope must be 'app', 'brew', or 'agent'")
    if not clean_name:
        raise ValueError("name is required")

    if action == "add":
        entry = {"scope": scope, "name": clean_name, "created": _utc_now()}
        updated = [
            i
            for i in items
            if not (i.get("scope") == scope and i.get("name") == clean_name)
        ]
        updated.append(entry)
        if apply:
            keep_path.parent.mkdir(parents=True, exist_ok=True)
            keep_path.write_text(json.dumps(updated, indent=2) + "\n", encoding="utf-8")
        return {
            "action": "keep-add",
            "item": entry,
            "applied": apply,
            "changed": True,
            "summary": f"Marked {clean_name} as Keep",
        }

    if action == "remove":
        remaining = [
            i
            for i in items
            if not (i.get("scope") == scope and i.get("name") == clean_name)
        ]
        changed = len(remaining) != len(items)
        if apply and changed:
            keep_path.parent.mkdir(parents=True, exist_ok=True)
            keep_path.write_text(
                json.dumps(remaining, indent=2) + "\n", encoding="utf-8"
            )
        return {
            "action": "keep-remove",
            "applied": apply and changed,
            "changed": changed,
            "summary": f"Removed Keep mark for {clean_name}",
        }

    raise ValueError(f"Unsupported keep-item action: {action}")


def upsert_radar_item(
    radar_md: Path,
    *,
    tool: str,
    category: str = "CLI",
    status: str = "watching",
    replaces: str = "",
    brew: str = "",
    url: str = "",
    notes: str = "",
    apply: bool = False,
    log_path: Path = DEFAULT_LOG_PATH,
) -> dict[str, Any]:
    """Insert or update a row in the Obsidian-owned Tooling-Radar.md table."""
    clean_tool = tool.strip().replace("|", "/")
    if not clean_tool:
        raise ValueError("Tool name cannot be empty")
    clean_status = status.strip().lower()
    if clean_status not in VALID_RADAR_STATUSES:
        raise ValueError(
            f"Invalid status '{status}'; expected one of {', '.join(VALID_RADAR_STATUSES)}"
        )
    clean_cat = (category.strip() or "CLI").replace("|", "/")
    clean_replaces = replaces.strip().replace("|", "/")
    clean_brew = brew.strip().replace("|", "/")
    clean_url = url.strip().replace("|", "/")
    clean_notes = notes.strip().replace("|", "/").replace("\n", " ")

    header = "| Tool | Category | Status | Replaces | Brew | URL | Notes |"
    sep = "|---|---|---|---|---|---|---|"
    new_row = f"| {clean_tool} | {clean_cat} | {clean_status} | {clean_replaces} | {clean_brew} | {clean_url} | {clean_notes} |"

    before = radar_md.read_text(encoding="utf-8") if radar_md.is_file() else ""
    lines = before.splitlines()
    existing_idx = -1
    table_end_idx = -1
    in_table = False

    for idx, line in enumerate(lines):
        stripped = line.strip()
        if stripped.startswith("|") and stripped.endswith("|"):
            cells = [c.strip() for c in stripped.strip("|").split("|")]
            if not in_table:
                if cells and cells[0].lower() == "tool":
                    in_table = True
                    table_end_idx = idx
                continue
            table_end_idx = idx
            if cells and cells[0].lower() == clean_tool.lower():
                existing_idx = idx
        elif in_table:
            break

    updated = list(lines)
    if existing_idx != -1:
        updated[existing_idx] = new_row
    elif table_end_idx != -1:
        updated.insert(table_end_idx + 1, new_row)
    else:
        if not updated:
            updated = [
                "# Tooling Radar",
                "",
                "Tools, apps, and libraries worth watching, auditing, or trying.",
                "",
            ]
        elif updated[-1].strip():
            updated.append("")
        updated += [header, sep, new_row]

    after = "\n".join(updated).rstrip("\n") + "\n"
    changed = before != after
    result: dict[str, Any] = {
        "id": uuid.uuid4().hex[:12],
        "action": "radar-upsert",
        "tool": clean_tool,
        "status": clean_status,
        "path": str(radar_md),
        "changed": changed,
        "applied": False,
        "summary": f"Saved {clean_tool} ({clean_status}) to {radar_md.name}",
    }
    if apply and changed:
        radar_md.parent.mkdir(parents=True, exist_ok=True)
        radar_md.write_text(after, encoding="utf-8")
        result["applied"] = True
        result["timestamp"] = _utc_now()
        _append_log(result, log_path=log_path)
    return result


def build_security_digest(
    security_dir: Path = DEFAULT_SECURITY_DIR,
    *,
    memory_path: Path = DEFAULT_MEMORY_PATH,
    write: bool = False,
    renewed: str = "",
) -> dict[str, Any]:
    """Compute a calm plain-English digest from existing scan outputs without re-scanning.

    `write` replaces the published digest. It refuses when the outputs are not one complete scan.
    `renewed` names a target whose verdict was just saved: changes the scan saw before that no longer reopen it.
    """
    if write:
        with report_lock(security_dir):
            return _rewrite_digest(security_dir, memory_path, renewed)
    snapshot = load_previous_snapshot(security_dir)
    delta_path = security_dir / "delta.json"
    delta: dict[str, Any] = {}
    if delta_path.is_file():
        try:
            delta = json.loads(delta_path.read_text(encoding="utf-8"))
        except Exception:
            delta = {}
    return build_digest(
        snapshot,
        delta,
        security_md_path=notes_for(security_dir) / "Security.md",
        memory_rules=load_decision_memory(memory_path),
        outdated_brew=brew_outdated_formulae(),
    )


# Each scan output and the entry in `scan.json` that holds its number of rows.
_SNAPSHOT_COUNTS = {
    "targets": "targets",
    "findings": "findings",
    "secrets": "secrets",
    "supply_chain": "supply_chain_issues",
    "posture": "posture_issues",
    "persistence": "persistence_items",
}


def _rewrite_digest(
    security_dir: Path, memory_path: Path, renewed: str
) -> dict[str, Any]:
    """Publish a new digest for the current scan. The caller holds `report_lock`."""
    scan = read_json(security_dir / "scan.json")
    delta = read_json(security_dir / "delta.json")
    snapshot = load_previous_snapshot(security_dir)
    # An unreadable file loads as no rows. A digest from it would look clean.
    broken = [
        f"{name}.csv"
        for name, count in _SNAPSHOT_COUNTS.items()
        if len(snapshot[name]) != scan.get(count)
        or not (security_dir / f"{name}.csv").is_file()
    ]
    findings = security_dir / "findings.csv"
    if not broken and hashlib.sha256(findings.read_bytes()).hexdigest() != scan.get(
        "findings_sha256"
    ):
        broken.append(findings.name)
    if not delta:
        broken.append("delta.json")
    if broken:
        raise ValueError(
            f"The digest was not changed. These files do not match scan.json: {', '.join(broken)}. Run a scan."
        )

    # The scan used the verdicts of its time. Use the verdicts of now.
    # A change that a renewed verdict settled is no longer in `delta.json`, so it does not come back.
    known = {(a.get("target"), a.get("kind")) for a in delta.get("verdict_alerts", [])}
    versions = {t["name"]: t.get("version", "") for t in snapshot["targets"]}
    delta["verdict_alerts"] = [
        a
        for a in check_verdicts(
            notes_for(security_dir) / "Security.md",
            delta,
            present_targets=set(versions),
            versions={name: v for name, v in versions.items() if v},
        )
        if a["kind"] in ("verdict-expired", "version-pin")
        or (a["target"] != renewed and (a["target"], a["kind"]) in known)
    ]
    scan["verdict_alerts"] = len(delta["verdict_alerts"])
    drop_confirmed_plists(delta, snapshot["persistence"])
    for key in ("new_persistence_items", "modified_persistence_items"):
        scan.setdefault("delta", {})[key] = len(delta[key])
    digest = build_digest(
        snapshot,
        delta,
        security_md_path=notes_for(security_dir) / "Security.md",
        memory_rules=load_decision_memory(memory_path),
        outdated_brew=brew_outdated_formulae(),
    )
    publish_json(security_dir / "delta.json", delta)
    publish_json(security_dir / "scan.json", scan)
    publish_decisions(security_dir, scan, digest=digest)
    (notes_for(security_dir) / "digest.md").write_text(
        render_digest_markdown(digest), encoding="utf-8"
    )
    return digest


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--log", type=Path, default=DEFAULT_LOG_PATH)
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_perms = sub.add_parser("file-perms")
    p_perms.add_argument("--path", required=True)
    p_perms.add_argument("--apply", action="store_true")

    p_pkg = sub.add_parser("pkg-config")
    p_pkg.add_argument("--target", choices=["npmrc", "uv", "bunfig"], required=True)
    p_pkg.add_argument("--apply", action="store_true")

    p_auto = sub.add_parser(
        "auto", help="Preview or apply all safe Tier-1 posture fixes"
    )
    p_auto.add_argument("--posture-csv", type=Path, default=None)
    p_auto.add_argument("--no-live-check", action="store_true")
    p_auto.add_argument("--apply", action="store_true")

    p_digest = sub.add_parser(
        "digest", help="Print a calm plain-English security summary"
    )
    p_digest.add_argument("--security-dir", type=Path, default=DEFAULT_SECURITY_DIR)
    p_digest.add_argument("--memory", type=Path, default=DEFAULT_MEMORY_PATH)
    p_digest.add_argument("--format", choices=["json", "text"], default="json")
    p_digest.add_argument(
        "--write",
        action="store_true",
        help="Write decisions.json to the reports and digest.md beside the verdicts",
    )
    p_digest.add_argument(
        "--renewed",
        default="",
        metavar="TARGET",
        help="With --write: the target whose verdict was just saved",
    )

    p_sup = sub.add_parser(
        "suppress", help="Manage local false-positive / accepted-noise decision memory"
    )
    p_sup.add_argument("--memory", type=Path, default=DEFAULT_MEMORY_PATH)
    p_sup.add_argument("--list", action="store_true", dest="list_rules")
    p_sup.add_argument("--prune", action="store_true")
    p_sup.add_argument("--target", default="")
    p_sup.add_argument("--reason", default="")
    p_sup.add_argument("--package", default="")
    p_sup.add_argument("--vuln", default="")
    p_sup.add_argument("--version", default="")
    p_sup.add_argument("--days", type=int, default=90)
    p_sup.add_argument("--apply", action="store_true")

    p_la = sub.add_parser("launchagent-bootout")
    p_la.add_argument("--path", required=True)
    p_la.add_argument("--apply", action="store_true")

    p_ans = sub.add_parser("answer")
    p_ans.add_argument("--security-dir", type=Path, default=DEFAULT_SECURITY_DIR)
    p_ans.add_argument("--id", required=True)
    p_ans.add_argument("--evidence", required=True)
    p_ans.add_argument("--answer", required=True)
    p_ans.add_argument("--apply", action="store_true")

    p_lc = sub.add_parser("launchagent-confirm")
    p_lc.add_argument("--path", required=True)
    p_lc.add_argument("--apply", action="store_true")

    p_v = sub.add_parser("verdict")
    p_v.add_argument("--security-md", type=Path, required=True)
    p_v.add_argument("--target", required=True)
    p_v.add_argument("--verdict", choices=list(VALID_VERDICTS), required=True)
    p_v.add_argument("--notes", default="")
    p_v.add_argument("--revisit", default="")
    p_v.add_argument(
        "--version", default="", help="Pin the verdict to this target version"
    )
    p_v.add_argument(
        "--commits",
        nargs="+",
        default=[],
        help="Pin a '<repo> secrets' verdict to these commits",
    )
    p_v.add_argument("--apply", action="store_true")

    p_vd = sub.add_parser(
        "verdict-draft", help="Print facts and draft notes for a verdict as JSON"
    )
    p_vd.add_argument("--security-dir", type=Path, required=True)
    p_vd.add_argument("--target", required=True)

    p_hist = sub.add_parser("history")
    p_hist.add_argument("--limit", type=int, default=30)

    p_rb = sub.add_parser("rollback")
    p_rb.add_argument("--id", required=True)

    p_sched = sub.add_parser("schedule")
    p_sched.add_argument(
        "--action", choices=["status", "enable", "disable"], default="status"
    )
    p_sched.add_argument("--apply", action="store_true")
    p_sched.add_argument("--security-dir", type=Path, default=None)
    p_sched.add_argument("--launch-agents-dir", type=Path, default=None)
    p_sched.add_argument("--state-dir", type=Path, default=None)

    p_proj = sub.add_parser(
        "project-update",
        help="Preview or apply a dependency update inside a ~/Developer project",
    )
    p_proj.add_argument("--path", required=True)
    p_proj.add_argument(
        "--packages",
        default="",
        help="Comma-separated list of packages to update (empty = all)",
    )
    p_proj.add_argument("--run-tests", action="store_true")
    p_proj.add_argument("--apply", action="store_true")

    p_all = sub.add_parser(
        "update-all",
        help="Preview or apply every pending project update up to a risk tier",
    )
    p_all.add_argument("--max-risk", choices=list(RISK_TIERS), default="review")
    p_all.add_argument(
        "--security-only",
        action="store_true",
        help="Skip the live bun/npm/uv/cargo/go outdated check",
    )
    p_all.add_argument("--group", default="", help="Only projects in this group")
    p_all.add_argument(
        "--project",
        default="",
        help="Only this project, by its name in the overview (e.g. sjel)",
    )
    p_all.add_argument(
        "--no-tests",
        action="store_true",
        help="Do not run smoke tests or roll back on test failure",
    )
    p_all.add_argument(
        "--rescan",
        action="store_true",
        help="After --apply, rescan the changed repositories",
    )
    p_all.add_argument("--format", choices=["json", "text"], default="json")
    p_all.add_argument("--apply", action="store_true")
    p_all.add_argument(
        "--progress-file",
        type=Path,
        default=None,
        help="Rewrite a JSON progress snapshot here at every step",
    )

    p_sp = sub.add_parser(
        "security-pin", help="Force a security fix beyond the declared version range"
    )
    p_sp.add_argument("--path", required=True)
    p_sp.add_argument("--package", required=True)
    p_sp.add_argument("--fix", required=True, help="Fixed version, e.g. 8.23.0")
    p_sp.add_argument("--no-tests", action="store_true")
    p_sp.add_argument("--apply", action="store_true")

    p_pin = sub.add_parser("update-pin", help="Snooze/pin noisy package updates")
    p_pin.add_argument("--action", choices=["list", "add", "remove"], default="list")
    p_pin.add_argument("--scope", default="project")
    p_pin.add_argument("--target", default="")
    p_pin.add_argument("--package", default="")
    p_pin.add_argument("--version", default="")
    p_pin.add_argument("--reason", default="")
    p_pin.add_argument("--id", default="", dest="pin_id")
    p_pin.add_argument("--pins-path", type=Path, default=DEFAULT_PINS_PATH)
    p_pin.add_argument("--apply", action="store_true")

    p_lat = sub.add_parser(
        "launchagent-trash",
        help="Unload a user LaunchAgent and move its plist to Trash",
    )
    p_lat.add_argument("--path", required=True)
    p_lat.add_argument("--apply", action="store_true")

    p_cc = sub.add_parser(
        "clean-caches",
        help="Reclaim regeneratable build caches in a ~/Developer project",
    )
    p_cc.add_argument("--path", required=True)
    p_cc.add_argument("--apply", action="store_true")

    p_keep = sub.add_parser(
        "keep-item",
        help="Mark an app/brew/agent as Keep so it is excluded from Cleanup",
    )
    p_keep.add_argument("--action", choices=["list", "add", "remove"], default="list")
    p_keep.add_argument("--scope", default="app")
    p_keep.add_argument("--name", default="")
    p_keep.add_argument("--keep-path", type=Path, default=DEFAULT_KEEP_PATH)
    p_keep.add_argument("--apply", action="store_true")

    p_rad = sub.add_parser("radar", help="Add or update a tool in Tooling-Radar.md")
    p_rad.add_argument("--radar-md", type=Path, default=DEFAULT_RADAR_MD)
    p_rad.add_argument("--tool", required=True)
    p_rad.add_argument("--category", default="CLI")
    p_rad.add_argument(
        "--status", choices=list(VALID_RADAR_STATUSES), default="watching"
    )
    p_rad.add_argument("--replaces", default="")
    p_rad.add_argument("--brew", default="")
    p_rad.add_argument("--url", default="")
    p_rad.add_argument("--notes", default="")
    p_rad.add_argument("--apply", action="store_true")

    args = parser.parse_args()
    try:
        if args.cmd == "file-perms":
            out: Any = remediate_file_perms(
                args.path, apply=args.apply, log_path=args.log
            )
        elif args.cmd == "pkg-config":
            out = remediate_pkg_config(args.target, apply=args.apply, log_path=args.log)
        elif args.cmd == "auto":
            out = remediate_auto(
                posture_csv=args.posture_csv,
                apply=args.apply,
                log_path=args.log,
                live_check=not args.no_live_check,
            )
        elif args.cmd == "digest":
            digest = build_security_digest(
                args.security_dir,
                memory_path=args.memory,
                write=args.write,
                renewed=args.renewed,
            )
            if args.format == "text":
                print(render_digest_markdown(digest))
                return
            out = digest
        elif args.cmd == "suppress":
            if args.list_rules:
                out = {
                    "path": str(args.memory),
                    "rules": load_decision_memory(args.memory),
                }
            elif args.prune:
                out = prune_decision_memory(args.memory, apply=args.apply)
            else:
                out = add_decision_rule(
                    args.target,
                    args.reason,
                    package=args.package,
                    vuln=args.vuln,
                    target_version=args.version,
                    days=args.days,
                    memory_path=args.memory,
                    apply=args.apply,
                )
        elif args.cmd == "launchagent-bootout":
            out = remediate_launchagent_bootout(
                args.path, apply=args.apply, log_path=args.log
            )
        elif args.cmd == "answer":
            out = answer_decision(
                args.security_dir,
                args.id,
                args.evidence,
                args.answer,
                apply=args.apply,
                log_path=args.log,
            )
        elif args.cmd == "launchagent-confirm":
            out = confirm_launchagent(args.path, apply=args.apply, log_path=args.log)
        elif args.cmd == "verdict-draft":
            out = verdict_draft(args.security_dir, args.target)
        elif args.cmd == "verdict":
            out = upsert_verdict(
                args.security_md,
                target=args.target,
                verdict=args.verdict,
                notes=args.notes,
                revisit=args.revisit,
                version=args.version,
                commits=args.commits,
                apply=args.apply,
                log_path=args.log,
            )
        elif args.cmd == "history":
            out = read_history(log_path=args.log, limit=args.limit)
        elif args.cmd == "rollback":
            out = rollback_entry(args.id, log_path=args.log)
        elif args.cmd == "schedule":
            out = schedule_drift_scan(
                args.action,
                security_dir=args.security_dir,
                launch_agents_dir=args.launch_agents_dir,
                state_dir=args.state_dir,
                apply=args.apply,
                log_path=args.log,
            )
        elif args.cmd == "project-update":
            pkgs = [p.strip() for p in args.packages.split(",") if p.strip()]
            out = remediate_project_update(
                args.path,
                packages=pkgs,
                run_tests=args.run_tests,
                apply=args.apply,
                log_path=args.log,
            )
        elif args.cmd == "update-all":
            out = remediate_update_all(
                max_risk=args.max_risk,
                security_only=args.security_only,
                group=args.group,
                project=args.project,
                run_tests=not args.no_tests,
                apply=args.apply,
                log_path=args.log,
                progress_path=args.progress_file,
            )
            if args.rescan and out.get("changed_paths"):
                targets = [a for p in out["changed_paths"] for a in ("--target", p)]
                scan = subprocess.run(
                    [
                        sys.executable,
                        str(Path(__file__).with_name("scan.py")),
                        "--only",
                        "repos",
                        *targets,
                    ],
                    capture_output=True,
                    text=True,
                )
                out["rescan"] = "ok" if scan.returncode == 0 else _tail(scan.stderr, 5)
            if args.format == "text":
                print(render_update_all_text(out))
                return
        elif args.cmd == "security-pin":
            out = remediate_security_pin(
                args.path,
                package=args.package,
                fix=args.fix,
                run_tests=not args.no_tests,
                apply=args.apply,
                log_path=args.log,
            )
        elif args.cmd == "update-pin":
            out = manage_update_pin(
                args.action,
                scope=args.scope,
                target=args.target,
                package=args.package,
                version=args.version,
                reason=args.reason,
                pin_id=args.pin_id,
                pins_path=args.pins_path,
                apply=args.apply,
            )
        elif args.cmd == "launchagent-trash":
            out = remediate_launchagent_trash(
                args.path, apply=args.apply, log_path=args.log
            )
        elif args.cmd == "clean-caches":
            out = remediate_clean_caches(args.path, apply=args.apply, log_path=args.log)
        elif args.cmd == "keep-item":
            out = manage_keep_item(
                args.action,
                scope=args.scope,
                name=args.name,
                keep_path=args.keep_path,
                apply=args.apply,
            )
        elif args.cmd == "radar":
            out = upsert_radar_item(
                args.radar_md,
                tool=args.tool,
                category=args.category,
                status=args.status,
                replaces=args.replaces,
                brew=args.brew,
                url=args.url,
                notes=args.notes,
                apply=args.apply,
                log_path=args.log,
            )
        else:
            raise ValueError(f"Unknown command: {args.cmd}")
        print(json.dumps(out, indent=2))
    except Exception as exc:
        print(json.dumps({"error": str(exc)}), file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
