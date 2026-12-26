"""Triage intelligence: CISA KEV enrichment, OSV parsing, scan diffing, and verdict expiry."""

from __future__ import annotations

import csv
import datetime as dt
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import time
import urllib.request
import uuid
from collections.abc import Iterable
from pathlib import Path

from typing import Any

from checks import plist_fingerprint
from report import counted, publish_json
from report_paths import DASHBOARD_LINK

KEV_URL = "https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json"
KEV_CACHE = Path.home() / ".cache" / "sjel-security" / "kev.json"
KEV_TTL_SECONDS = 24 * 3600
DEFAULT_MEMORY_PATH = (
    Path.home() / ".local" / "state" / "sjel" / "security" / "decision-memory.json"
)

_REVISIT_RE = re.compile(r"\brevisit\s+(\d{4}-\d{2}-\d{2})\b", re.IGNORECASE)
# "version 1.17.0_1" in a verdict row: the verdict holds only while the target has that version.
_VERSION_PIN_RE = re.compile(r"\bversion\s+`?([0-9][^\s`|,;)]*)`?", re.IGNORECASE)
# "commits a1b2c3d4e5 f6a7b8c9d0" in a `<repo> secrets` row: the verdict covers only secret
# matches in those commits, so a match in a new commit reopens the repo.
_COMMITS_PIN_RE = re.compile(
    r"\bcommits?\s+([0-9a-f]{7,40}(?:[\s,]+[0-9a-f]{7,40})*)", re.IGNORECASE
)
SECRETS_VERDICT_SUFFIX = " secrets"
# Apple programs that listen on the network in normal use. System Integrity Protection guards
# each path. Do not trust whole system folders: they also hold interpreters and remote access.
_APPLE_LISTENER_PATHS = frozenset(
    {
        "/System/Library/CoreServices/AirPlay Receiver.app/Contents/MacOS/AirPlay Receiver",
        "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter",
        "/System/Library/PrivateFrameworks/AMPDevices.framework/Versions/A/Support/AMPDevicesAgent",
        "/usr/libexec/AirPlayXPCHelper",
        "/usr/libexec/rapportd",
        "/usr/libexec/sharingd",
    }
)


# --- CISA KEV ----------------------------------------------------------------------------


def load_kev(
    cache_path: Path = KEV_CACHE, ttl: int = KEV_TTL_SECONDS, fetch: bool = True
) -> set[str]:
    """Return a set of CVE IDs in CISA's Known Exploited Vulnerabilities catalog.

    Uses a local cache with a 24h TTL and degrades cleanly to the cached copy or an empty set
    when offline.
    """
    cached: set[str] = set()
    fresh = False
    if cache_path.is_file():
        try:
            age = time.time() - cache_path.stat().st_mtime
            data = json.loads(cache_path.read_text())
            cached = {
                v.get("cveID", "")
                for v in data.get("vulnerabilities", [])
                if v.get("cveID")
            }
            fresh = age < ttl
        except Exception:
            cached = set()

    if fresh or not fetch:
        return cached

    try:
        req = urllib.request.Request(
            KEV_URL, headers={"User-Agent": "sjel-security-scan/1.0"}
        )
        with urllib.request.urlopen(req, timeout=15) as resp:
            raw = resp.read().decode("utf-8", errors="ignore")
        data = json.loads(raw)
        cves = {
            v.get("cveID", "")
            for v in data.get("vulnerabilities", [])
            if v.get("cveID")
        }
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        cache_path.write_text(raw)
        return cves
    except Exception:
        return cached


def compute_priority(
    severity: str, fixed_in: str, epss: str, kev: bool, malicious: bool
) -> str:
    """Rank a finding as urgent, review, or low."""
    if malicious or kev:
        return "urgent"
    try:
        epss_val = float(epss) if epss else 0.0
    except ValueError:
        epss_val = 0.0
    if epss_val >= 0.1 and fixed_in:
        return "urgent"
    if severity in ("critical", "high") and fixed_in:
        return "urgent"
    if severity in ("critical", "high") or epss_val >= 0.1:
        return "review"
    return "low"


# --- OSV-scanner JSON parsing ------------------------------------------------------------


def _osv_severity(vuln: dict[str, Any]) -> str:
    db_sev = (vuln.get("database_specific") or {}).get("severity", "")
    if isinstance(db_sev, str) and db_sev.lower() in (
        "critical",
        "high",
        "medium",
        "low",
    ):
        return db_sev.lower()
    if str(vuln.get("id", "")).startswith("MAL-"):
        return "critical"
    return "unknown"


def _osv_fixed_versions(vuln: dict[str, Any], pkg_name: str) -> str:
    fixed: list[str] = []
    for aff in vuln.get("affected", []):
        if pkg_name and aff.get("package", {}).get("name") not in (None, "", pkg_name):
            continue
        for rng in aff.get("ranges", []):
            for ev in rng.get("events", []):
                if "fixed" in ev and ev["fixed"] not in fixed:
                    fixed.append(str(ev["fixed"]))
    return ";".join(fixed)


def advisory_ids(vid: str, aliases: list[str]) -> tuple[str, str]:
    """Prefer a CVE for KEV lookup. Keep malicious package IDs separate."""
    ids = [vid, *aliases]
    mal = next((a for a in ids if a.startswith("MAL-")), "")
    if mal:
        return mal, ""
    canonical = next((a for a in ids if a.startswith("CVE-")), vid)
    names = {a for a in ids if a.startswith(("GHSA-", "CVE-"))}
    return canonical, " ".join(sorted(names - {canonical}))


def parse_osv_json(
    target_name: str, raw_json: str, root: Path | None = None
) -> list[dict[str, Any]]:
    """Parse `osv-scanner scan source --format json` output into normalized finding dicts."""
    if not raw_json.strip():
        return []
    try:
        data = json.loads(raw_json)
    except json.JSONDecodeError:
        return []

    findings: list[dict[str, Any]] = []
    for res in data.get("results", []):
        path = Path(res.get("source", {}).get("path") or "")
        if root and path.is_absolute() and path.is_relative_to(root):
            path = path.relative_to(root)
        location = (
            path.as_posix()
            if path.parts and not path.is_absolute() and ".." not in path.parts
            else ""
        )
        for pkg_entry in res.get("packages", []):
            pkg = pkg_entry.get("package", {})
            pkg_name = str(pkg.get("name", ""))
            pkg_ver = str(pkg.get("version", ""))
            for vuln in pkg_entry.get("vulnerabilities", []):
                vid = str(vuln.get("id", ""))
                aliases = [str(a) for a in vuln.get("aliases", [])]
                canonical_id, other_ids = advisory_ids(vid, aliases)
                url = next(
                    (
                        r.get("url", "")
                        for r in vuln.get("references", [])
                        if r.get("url")
                    ),
                    f"https://osv.dev/vulnerability/{vid}" if vid else "",
                )
                findings.append(
                    {
                        "target": target_name,
                        "package": pkg_name,
                        "version": pkg_ver,
                        "vuln": canonical_id,
                        "severity": _osv_severity(vuln),
                        "fixed_in": _osv_fixed_versions(vuln, pkg_name),
                        "epss": "",
                        "url": url,
                        "source": "osv",
                        "location": location,
                        "malicious": canonical_id.startswith("MAL-"),
                        "aliases": other_ids,
                    }
                )
    return findings


# --- Scan-to-scan diffing ----------------------------------------------------------------


def _read_csv_rows(path: Path) -> list[dict[str, str]]:
    if not path.is_file():
        return []
    try:
        with path.open(newline="") as fh:
            return list(csv.DictReader(fh))
    except Exception:
        return []


MANAGED_PLISTS = Path.home() / ".local/state/sjel/security/managed-plists.json"


def load_managed_plists(path: Path = MANAGED_PLISTS) -> dict[str, str]:
    """Plists that Sjel wrote itself: path → fingerprint of the exact content it wrote."""
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return {}


def record_managed_plist(plist: Path, path: Path = MANAGED_PLISTS) -> None:
    managed = load_managed_plists(path)
    managed[str(plist)] = plist_fingerprint(plist.read_bytes())
    path.parent.mkdir(parents=True, exist_ok=True)
    publish_json(path, managed)


def drop_confirmed_plists(
    delta: dict[str, Any],
    persistence: list[dict[str, str]],
    managed: dict[str, str] | None = None,
) -> None:
    """Remove the background items whose scanned content is confirmed. Other content still alerts."""
    managed = load_managed_plists() if managed is None else managed
    confirmed = {
        r.get("path")
        for r in persistence
        if r.get("sha256") and managed.get(r.get("path", "")) == r["sha256"]
    }
    for key in ("new_persistence_items", "modified_persistence_items"):
        delta[key] = [i for i in delta.get(key, []) if i.get("path") not in confirmed]


def load_previous_snapshot(out_dir: Path) -> dict[str, list[dict[str, str]]]:
    """Load CSV files from the previous scan before they are overwritten."""
    return {
        "targets": _read_csv_rows(out_dir / "targets.csv"),
        "findings": _read_csv_rows(out_dir / "findings.csv"),
        "secrets": _read_csv_rows(out_dir / "secrets.csv"),
        "supply_chain": _read_csv_rows(out_dir / "supply_chain.csv"),
        "posture": _read_csv_rows(out_dir / "posture.csv"),
        "persistence": _read_csv_rows(out_dir / "persistence.csv"),
    }


def compute_delta(
    prev: dict[str, list[dict[str, str]]],
    curr: dict[str, list[dict[str, Any]]],
) -> dict[str, Any]:
    """Compare the current scan against the previous snapshot."""
    prev_targets = {r["name"]: r for r in prev.get("targets", []) if r.get("name")}
    curr_targets = {str(r["name"]): r for r in curr.get("targets", []) if r.get("name")}

    new_targets = sorted(set(curr_targets) - set(prev_targets))
    removed_targets = sorted(set(prev_targets) - set(curr_targets))

    version_changes: list[dict[str, str]] = []
    team_id_changes: list[dict[str, str]] = []
    gatekeeper_regressions: list[dict[str, str]] = []

    for name in sorted(set(curr_targets) & set(prev_targets)):
        p, c = prev_targets[name], curr_targets[name]
        pv, cv = p.get("version", ""), str(c.get("version", ""))
        if pv and cv and pv != cv:
            version_changes.append({"target": name, "from": pv, "to": cv})
        pt, ct = p.get("team_id", ""), str(c.get("team_id", ""))
        if pt and ct and pt != ct:
            team_id_changes.append({"target": name, "from": pt, "to": ct})
        pg, cg = p.get("gatekeeper", ""), str(c.get("gatekeeper", ""))
        if pg and cg and pg != cg and cg == "rejected":
            gatekeeper_regressions.append({"target": name, "from": pg, "to": cg})

    def finding_key(r: dict[str, Any]) -> tuple[str, str, str, str]:
        return (
            str(r.get("target", "")),
            str(r.get("package", "")),
            str(r.get("version", "")),
            str(r.get("vuln", "")),
        )

    prev_f_keys = {finding_key(r) for r in prev.get("findings", [])}
    curr_f_map = {finding_key(r): r for r in curr.get("findings", [])}
    new_f_keys = set(curr_f_map) - prev_f_keys
    resolved_f_count = len(prev_f_keys - set(curr_f_map))

    new_urgent_findings = [
        {
            "target": curr_f_map[k]["target"],
            "package": curr_f_map[k]["package"],
            "version": curr_f_map[k]["version"],
            "vuln": curr_f_map[k]["vuln"],
            "severity": curr_f_map[k]["severity"],
            "priority": curr_f_map[k].get("priority", ""),
        }
        for k in sorted(new_f_keys)
        if curr_f_map[k].get("priority") == "urgent"
        or curr_f_map[k].get("severity") in ("critical", "high")
    ]

    def secret_key(r: dict[str, Any]) -> tuple[str, str, str, str]:
        return (
            str(r.get("repo", "")),
            str(r.get("rule", "")),
            str(r.get("file", "")),
            str(r.get("commit", "")),
        )

    prev_s_keys = {secret_key(r) for r in prev.get("secrets", [])}
    new_secrets = [
        {
            "repo": r["repo"],
            "visibility": r["visibility"],
            "rule": r["rule"],
            "file": r["file"],
            "commit": r["commit"],
        }
        for r in curr.get("secrets", [])
        if secret_key(r) not in prev_s_keys
    ]

    def sc_key(r: dict[str, Any]) -> tuple[str, str, str]:
        return (
            str(r.get("target", "")),
            str(r.get("category", "")),
            str(r.get("location", "")),
        )

    prev_sc_keys = {sc_key(r) for r in prev.get("supply_chain", [])}
    new_supply_chain = [
        {
            "target": r["target"],
            "category": r["category"],
            "severity": r["severity"],
            "location": r["location"],
            "detail": r["detail"],
        }
        for r in curr.get("supply_chain", [])
        if sc_key(r) not in prev_sc_keys
    ]

    prev_pers = {
        r.get("path", ""): r.get("sha256", "")
        for r in prev.get("persistence", [])
        if r.get("path")
    }
    managed = load_managed_plists()
    new_persistence: list[dict[str, str]] = []
    modified_persistence: list[dict[str, str]] = []
    for r in curr.get("persistence", []):
        path = str(r.get("path", ""))
        sha = str(r.get("sha256", ""))
        if sha and managed.get(path) == sha:
            continue  # Sjel wrote exactly this file; any other change still alerts
        if path not in prev_pers:
            new_persistence.append(
                {
                    "scope": str(r.get("scope", "")),
                    "label": str(r.get("label", "")),
                    "path": path,
                }
            )
        elif prev_pers[path] and sha and prev_pers[path] != sha:
            modified_persistence.append(
                {
                    "scope": str(r.get("scope", "")),
                    "label": str(r.get("label", "")),
                    "path": path,
                }
            )

    def listener_key(r: dict[str, Any]) -> tuple[str, str]:
        # Strip ephemeral PID so restarting a daemon does not trigger false-positive drift.
        subject = re.sub(r"\(pid\s+\d+,\s*", "(", str(r.get("subject", "")))
        return (subject, str(r.get("detail", "")))

    prev_listeners = {
        listener_key(r)
        for r in prev.get("posture", [])
        if r.get("category") == "exposed-listener"
    }
    new_exposed_listeners = [
        {
            "subject": str(r.get("subject", "")),
            "detail": str(r.get("detail", "")),
            "path": str(r.get("path") or ""),
        }
        for r in curr.get("posture", [])
        if r.get("category") == "exposed-listener"
        and listener_key(r) not in prev_listeners
        and r.get("path") not in _APPLE_LISTENER_PATHS
    ]

    return {
        "has_previous": bool(prev_targets),
        "new_targets": new_targets,
        "removed_targets": removed_targets,
        "version_changes": version_changes,
        "team_id_changes": team_id_changes,
        "gatekeeper_regressions": gatekeeper_regressions,
        "new_findings_count": len(new_f_keys),
        "resolved_findings_count": resolved_f_count,
        "new_urgent_findings": new_urgent_findings,
        "new_secrets": new_secrets,
        "new_supply_chain_issues": new_supply_chain,
        "new_persistence_items": new_persistence,
        "modified_persistence_items": modified_persistence,
        "new_exposed_listeners": new_exposed_listeners,
    }


# --- Verdict expiry & drift detection ----------------------------------------------------


def parse_verdicts_table(markdown: str) -> list[dict[str, str]]:
    """Parse the `## Verdicts` markdown table in Security.md."""
    lines = markdown.splitlines()
    in_section = False
    headers: list[str] = []
    rows: list[dict[str, str]] = []

    for line in lines:
        stripped = line.strip()
        if stripped.startswith("## "):
            if in_section:
                break
            in_section = stripped.lower() == "## verdicts"
            continue
        if not in_section or not stripped.startswith("|"):
            continue
        cells = [c.strip() for c in stripped.strip("|").split("|")]
        if not headers:
            headers = [h.lower() for h in cells]
            continue
        if all(set(c) <= {"-", ":", " "} for c in cells):
            continue
        if len(cells) >= 2:
            row = {
                headers[i]: cells[i] if i < len(cells) else ""
                for i in range(len(headers))
            }
            rows.append(row)
    return rows


def check_verdicts(
    security_md_path: Path,
    delta: dict[str, Any],
    today: dt.date | None = None,
    present_targets: set[str] | None = None,
    versions: dict[str, str] | None = None,
) -> list[dict[str, str]]:
    """Return alerts for expired `revisit YYYY-MM-DD` verdicts and drifted targets.

    `versions` maps a target to its scanned version. A verdict pinned to another version
    alerts on every scan until the verdict is renewed.
    """
    if not security_md_path.is_file():
        return []
    today = today or dt.date.today()
    rows = parse_verdicts_table(security_md_path.read_text(errors="ignore"))
    alerts: list[dict[str, str]] = []

    version_changed = {c["target"]: c for c in delta.get("version_changes", [])}
    team_changed = {c["target"]: c for c in delta.get("team_id_changes", [])}
    urgent_targets = {f["target"] for f in delta.get("new_urgent_findings", [])}

    for row in rows:
        target = row.get("target", "").strip("` ")
        verdict = row.get("verdict", "").strip("` ").lower()
        rest = " ".join(v for k, v in row.items() if k != "target")
        if not target:
            continue
        if present_targets is not None and target not in present_targets:
            continue

        # 1. Expired revisit date
        m = _REVISIT_RE.search(rest)
        if m:
            try:
                revisit_date = dt.date.fromisoformat(m.group(1))
                if revisit_date <= today:
                    alerts.append(
                        {
                            "target": target,
                            "kind": "verdict-expired",
                            "detail": f"revisit date {m.group(1)} reached (verdict: {verdict})",
                        }
                    )
            except ValueError:
                pass

        # 1b. The verdict was pinned to a version the target no longer has
        pin = _VERSION_PIN_RE.search(row.get("revisit", ""))
        current = (versions or {}).get(target, "")
        if pin and current and pin.group(1) != current:
            alerts.append(
                {
                    "target": target,
                    "kind": "version-pin",
                    "detail": f"verdict '{verdict}' was for version {pin.group(1)}; now {current}",
                }
            )

        # 2. Team ID drift on an already-reviewed target
        if target in team_changed:
            ch = team_changed[target]
            alerts.append(
                {
                    "target": target,
                    "kind": "signing-drift",
                    "detail": f"Team ID changed {ch['from']} → {ch['to']} (verdict: {verdict})",
                }
            )

        # 3. Version change or new urgent finding on an ok/accept target
        if verdict in ("ok", "accept"):
            if target in version_changed:
                ch = version_changed[target]
                alerts.append(
                    {
                        "target": target,
                        "kind": "version-drift",
                        "detail": f"version changed {ch['from']} → {ch['to']} since verdict '{verdict}'",
                    }
                )
            if target in urgent_targets:
                alerts.append(
                    {
                        "target": target,
                        "kind": "new-urgent-finding",
                        "detail": f"new urgent finding on target previously marked '{verdict}'",
                    }
                )

    return alerts


# --- Decision memory & calm digest engine ------------------------------------------------


def _as_bool(val: Any) -> bool:
    if isinstance(val, bool):
        return val
    return str(val).strip().lower() in ("true", "1", "yes")


def _as_float(val: Any) -> float:
    try:
        return float(val) if val not in (None, "") else 0.0
    except (TypeError, ValueError):
        return 0.0


def _is_archived_target(name: str, path: str = "") -> bool:
    return (
        name.startswith("_archive/")
        or name.endswith("-archive")
        or "/_archive/" in path
        or name.split(" ")[0].endswith("-archive")
    )


def parse_verdicts_map(
    security_md_path: Path,
    *,
    today: dt.date | None = None,
) -> dict[str, dict[str, Any]]:
    """Parse `## Verdicts` into a keyed dictionary with normalized fields and expiry."""
    if not security_md_path.is_file():
        return {}
    today = today or dt.date.today()
    rows = parse_verdicts_table(
        security_md_path.read_text(encoding="utf-8", errors="ignore")
    )
    out: dict[str, dict[str, Any]] = {}
    for row in rows:
        target = row.get("target", "").strip("` ")
        verdict = row.get("verdict", "").strip("` ").lower()
        if not target:
            continue
        why = row.get("why") or row.get("notes") or row.get("reason") or ""
        revisit = row.get("revisit") or ""
        combined = f"{why} {revisit}".strip()
        revisit_date: dt.date | None = None
        m = _REVISIT_RE.search(combined)
        if m:
            try:
                revisit_date = dt.date.fromisoformat(m.group(1))
            except ValueError:
                revisit_date = None
        expired = bool(revisit_date is not None and revisit_date <= today)
        out[target] = {
            "target": target,
            "verdict": verdict,
            "why": why.strip(),
            "revisit": revisit.strip(),
            "revisit_date": revisit_date.isoformat() if revisit_date else "",
            "expired": expired,
            "commits": _pinned_commits(revisit),
        }
    return out


def _pinned_commits(cell: str) -> list[str]:
    m = _COMMITS_PIN_RE.search(cell)
    return [c.lower() for c in re.split(r"[\s,]+", m.group(1)) if c] if m else []


def load_decision_memory(
    memory_path: Path = DEFAULT_MEMORY_PATH,
) -> list[dict[str, Any]]:
    """Load local false-positive / accepted-noise decision rules."""
    if not memory_path.is_file():
        return []
    try:
        data = json.loads(memory_path.read_text(encoding="utf-8"))
        if isinstance(data, dict) and isinstance(data.get("rules"), list):
            return [r for r in data["rules"] if isinstance(r, dict)]
        if isinstance(data, list):
            return [r for r in data if isinstance(r, dict)]
    except Exception:
        return []
    return []


def save_decision_memory(
    rules: list[dict[str, Any]], memory_path: Path = DEFAULT_MEMORY_PATH
) -> None:
    memory_path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "schema": 1,
        "updated": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "rules": rules,
    }
    memory_path.write_text(
        json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )


def add_decision_rule(
    target: str,
    reason: str,
    *,
    package: str = "",
    vuln: str = "",
    target_version: str = "",
    days: int = 90,
    memory_path: Path = DEFAULT_MEMORY_PATH,
    today: dt.date | None = None,
    apply: bool = False,
) -> dict[str, Any]:
    """Preview or record a time-bounded false-positive / accepted-noise rule."""
    clean_target = target.strip()
    clean_reason = reason.strip()
    if not clean_target:
        raise ValueError("Target name cannot be empty")
    if not clean_reason:
        raise ValueError("Reason cannot be empty")
    if days < 1 or days > 365:
        raise ValueError("Expiry days must be between 1 and 365")
    today = today or dt.date.today()
    rule = {
        "id": uuid.uuid4().hex[:12],
        "target": clean_target,
        "package": package.strip(),
        "vuln": vuln.strip(),
        "target_version": target_version.strip(),
        "reason": clean_reason,
        "recorded_at": today.isoformat(),
        "expires_at": (today + dt.timedelta(days=days)).isoformat(),
    }
    result: dict[str, Any] = {
        "action": "suppress",
        "rule": rule,
        "path": str(memory_path),
        "applied": False,
        "summary": f"Suppress repeat noise for {clean_target}"
        + (f" ({package.strip()})" if package.strip() else "")
        + (f" [{vuln.strip()}]" if vuln.strip() else "")
        + f" until {rule['expires_at']}",
    }
    if apply:
        existing = load_decision_memory(memory_path)
        deduped = [
            r
            for r in existing
            if not (
                r.get("target") == rule["target"]
                and r.get("package", "") == rule["package"]
                and r.get("vuln", "") == rule["vuln"]
            )
        ]
        deduped.append(rule)
        save_decision_memory(deduped, memory_path)
        result["applied"] = True
        result["total_rules"] = len(deduped)
    return result


def prune_decision_memory(
    memory_path: Path = DEFAULT_MEMORY_PATH,
    *,
    today: dt.date | None = None,
    apply: bool = False,
) -> dict[str, Any]:
    """Remove expired decision-memory rules."""
    today = today or dt.date.today()
    existing = load_decision_memory(memory_path)
    kept: list[dict[str, Any]] = []
    removed: list[dict[str, Any]] = []
    for rule in existing:
        exp = str(rule.get("expires_at", "")).strip()
        try:
            if exp and dt.date.fromisoformat(exp) <= today:
                removed.append(rule)
                continue
        except ValueError:
            pass
        kept.append(rule)
    if apply and removed:
        save_decision_memory(kept, memory_path)
    return {
        "action": "suppress-prune",
        "path": str(memory_path),
        "removed_count": len(removed),
        "remaining_count": len(kept),
        "applied": bool(apply and removed),
    }


def match_decision_rule(
    finding: dict[str, Any],
    rules: list[dict[str, Any]],
    *,
    current_version: str = "",
    today: dt.date | None = None,
) -> dict[str, Any] | None:
    """Return an active decision-memory rule matching `finding`, or None.

    Never suppresses MAL-* malicious advisories, CISA KEV items, expired rules,
    or rules pinned to a different target version.
    """
    if _as_bool(finding.get("malicious")) or _as_bool(finding.get("kev")):
        return None
    today = today or dt.date.today()
    f_target = str(finding.get("target", ""))
    f_pkg = str(finding.get("package", ""))
    f_vuln = str(finding.get("vuln", ""))
    for rule in rules:
        if str(rule.get("target", "")) != f_target:
            continue
        exp = str(rule.get("expires_at", "")).strip()
        if exp:
            try:
                if dt.date.fromisoformat(exp) <= today:
                    continue
            except ValueError:
                continue
        pinned_ver = str(rule.get("target_version", "")).strip()
        if pinned_ver and current_version and pinned_ver != current_version:
            continue
        r_pkg = str(rule.get("package", "")).strip()
        if r_pkg and r_pkg != f_pkg:
            continue
        r_vuln = str(rule.get("vuln", "")).strip()
        if r_vuln and r_vuln != f_vuln:
            continue
        return rule
    return None


def identify_auto_harden_candidates(
    posture_rows: list[dict[str, Any]],
) -> list[dict[str, Any]]:
    """Map posture findings to strictly allowlisted, reversible Tier-1 fixes.

    Single source of truth shared by `build_digest` and `remediate.py auto`.
    """
    candidates: list[dict[str, Any]] = []
    seen_keys: set[tuple[str, str]] = set()
    pkg_map = {
        "~/.npmrc": ("npmrc", "~/.npmrc"),
        "~/.config/uv/uv.toml": ("uv", "~/.config/uv/uv.toml"),
        "~/.bunfig.toml": ("bunfig", "~/.bunfig.toml"),
    }

    for row in posture_rows:
        cat = str(row.get("category", "")).strip()
        sev = str(row.get("severity", "medium")).strip().lower()
        subject = str(row.get("subject", "")).strip()
        detail = str(row.get("detail", "")).strip()
        if not subject:
            continue

        if cat == "file-perms":
            key = ("file-perms", subject)
            if key in seen_keys:
                continue
            seen_keys.add(key)
            candidates.append(
                {
                    "kind": "file-perms",
                    "path": subject,
                    "severity": sev,
                    "detail": detail,
                    "command": f"uv run security/remediate.py file-perms --path {subject} --apply",
                }
            )
        elif cat == "pkg-config":
            mapped = pkg_map.get(subject)
            if not mapped:
                continue
            target_kind, label = mapped
            key = ("pkg-config", target_kind)
            if key in seen_keys:
                # Merge detail into existing candidate so ~/.npmrc appears once
                for existing in candidates:
                    if (
                        existing["kind"] == "pkg-config"
                        and existing["target"] == target_kind
                    ):
                        if detail and detail not in existing["detail"]:
                            existing["detail"] = f"{existing['detail']}; {detail}"
                        if sev == "high" or (
                            sev == "medium" and existing["severity"] == "low"
                        ):
                            existing["severity"] = sev
                        break
                continue
            seen_keys.add(key)
            candidates.append(
                {
                    "kind": "pkg-config",
                    "target": target_kind,
                    "path": label,
                    "severity": sev,
                    "detail": detail,
                    "command": f"uv run security/remediate.py pkg-config --target {target_kind} --apply",
                }
            )

    sev_rank = {"high": 0, "medium": 1, "low": 2}
    candidates.sort(
        key=lambda c: (sev_rank.get(c["severity"], 3), c["kind"], c.get("path", ""))
    )
    return candidates


def brew_outdated_formulae() -> set[str] | None:
    """Formulae that `brew outdated` lists, or None when brew is missing or fails."""
    brew = shutil.which("brew")
    if not brew:
        return None
    env = {**os.environ, "HOMEBREW_NO_AUTO_UPDATE": "1"}
    try:
        res = subprocess.run(
            [brew, "outdated", "--formula", "--quiet"],
            capture_output=True,
            text=True,
            timeout=60,
            env=env,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if res.returncode not in (0, 1):
        return None
    return {line.rsplit("/", 1)[-1] for line in res.stdout.split()}


def _action_command(target: str, outdated_brew: set[str] | None) -> str:
    """`brew upgrade` only when it changes something. Otherwise an audit, then a verdict."""
    if target.startswith("brew/"):
        formula = target[5:]
        if outdated_brew is None or formula in outdated_brew:
            return f"brew upgrade {formula}"
    return f"security/review audit {target}"


# gitleaks rules that match any high-entropy string. In a private repo they are noise until a
# provider-specific rule also matches. Public repos still gate on every rule.
GENERIC_SECRET_RULES = frozenset({"generic-api-key"})
# What `visibility` in scan.py returns for a repository that others cannot read. "unknown" is not one.
NOT_PUBLIC = frozenset({"private", "internal", "local"})
# A vulnerability group below this score is left out of the actions.
ACTION_SCORE = 50
TRIAGED_SECRETS_REASON = "A verdict covers its secret matches."


def _names(values: Iterable[str], limit: int = 2) -> str:
    """'a, b and 3 more', each name once."""
    unique = sorted({v for v in values if v})
    more = len(unique) - limit
    return ", ".join(unique[:limit]) + (f" and {more} more" if more > 0 else "")


def _public_secret_reason(
    repo: str, rows: list[dict[str, Any]], verdicts: dict[str, dict[str, Any]]
) -> str:
    """Where the matches are, and an earlier verdict on files of the same name. It never clears a match."""
    files = {str(r.get("file", "")) for r in rows} - {""}
    text = f"{_names(str(r.get('rule', '')) for r in rows)} in {_names(files)}. "
    earlier = [
        name
        for name, v in verdicts.items()
        if name.endswith(SECRETS_VERDICT_SUFFIX)
        and v["verdict"] == "ok"
        and files
        and all(Path(f).name in v["why"] for f in files)
    ]
    if earlier:
        return (
            text
            + f"The verdict '{earlier[0]}' cleared files of the same name. If these are the same, record it for '{repo}{SECRETS_VERDICT_SUFFIX}'."
        )
    return text + "Rotate it if it is real, else record a verdict."


def _merged_alerts(alerts: list[dict[str, str]]) -> list[dict[str, str]]:
    """One alert per target. A new version raises two: the pinned verdict and the change since the last scan.

    The pin stays, because it lasts until the verdict is renewed. A signing change is never merged.
    """
    pinned = {a.get("target") for a in alerts if a.get("kind") == "version-pin"}
    return [
        a
        for a in alerts
        if not (a.get("kind") == "version-drift" and a.get("target") in pinned)
    ]


# Titles for the alert kinds of `check_verdicts`.
_ALERT_TITLES = {
    "verdict-expired": "Review {} again: its date is reached",
    "version-pin": "Review the new version of {}",
    "version-drift": "Review the new version of {}",
    "signing-drift": "Check who signed {}",
    "new-urgent-finding": "New urgent finding in {}",
}


def _serious(rows: list[dict[str, Any]]) -> set[str]:
    """The critical and high advisories of these findings."""
    return {
        str(r.get("vuln", ""))
        for r in rows
        if str(r.get("severity", "")).lower() in ("critical", "high")
    } - {""}


def _unnamed(vulns: set[str], verdict: dict[str, Any]) -> set[str]:
    """The advisories that the reason of the verdict does not name."""
    # A verdict shortens a list: "GO-2026-7037, 7038". The last part of the ID identifies it there.
    named = set(re.findall(r"[\w-]+", verdict["why"]))
    return {
        v
        for v in vulns
        if v not in named
        and not ((number := v.rsplit("-", 1)[-1]).isdigit() and number in named)
    }


def _alert_reason(
    alert: dict[str, str],
    findings: list[dict[str, Any]],
    verdict: dict[str, Any] | None,
) -> str:
    """The change, and whether the verdict already names each critical or high advisory."""
    detail = str(alert.get("detail", ""))
    detail = detail[:1].upper() + detail[1:]
    if alert.get("kind") not in ("version-pin", "version-drift") or not verdict:
        return detail
    serious = _serious(
        [f for f in findings if str(f.get("target", "")) == alert.get("target")]
    )
    if not serious:
        return f"{detail}. The new version has no critical or high match."
    new = _unnamed(serious, verdict)
    if new:
        return f"{detail}. Not in the verdict: {_names(new, 3)}."
    return f"{detail}. The verdict already names all {len(serious)} critical or high advisories."


def _evidence(*facts: Any) -> str:
    """Names what an answer was given for. Other evidence makes the answer void."""
    return hashlib.sha256(json.dumps(facts, sort_keys=True).encode()).hexdigest()[:24]


def confirm_answer(row: dict[str, Any]) -> dict[str, Any]:
    """Offers to confirm one user LaunchAgent, for its scanned content only."""
    if row.get("scope") != "user-agent" or not row.get("sha256"):
        return {}
    return {
        "answers": [
            {
                "id": "confirm",
                "label": "Confirm",
                "effect": "Records that you installed it.",
            }
        ],
        "evidence": _evidence("confirm", row.get("path"), row["sha256"]),
    }


def _renew_answer(
    alert: dict[str, str],
    alerts: list[dict[str, str]],
    verdict: dict[str, Any] | None,
    target: dict[str, Any],
    findings: list[dict[str, Any]],
) -> dict[str, Any]:
    """Offers to renew a verdict for a new version, when nothing else about the app needs a look.

    A known exploited or malicious match, an unnamed advisory, another signer, a refusal by Gatekeeper
    and a reached revisit date each need a person at the Mac.
    """
    name = alert.get("target")
    others = {a.get("kind") for a in alerts if a.get("target") == name} - {
        "version-pin",
        "version-drift",
    }
    rows = [f for f in findings if str(f.get("target", "")) == name]
    if (
        alert.get("kind") != "version-pin"
        or not verdict
        or verdict["verdict"] not in ("ok", "accept")
        or verdict["expired"]
        or others
        or not target.get("version")
        or target.get("gatekeeper") == "rejected"
        or any(_as_bool(r.get("kev")) or _as_bool(r.get("malicious")) for r in rows)
        or _unnamed(_serious(rows), verdict)
    ):
        return {}
    version = str(target["version"])
    return {
        "answers": [
            {
                "id": "renew",
                "label": f"Renew for {version}",
                "effect": f"Keeps the verdict '{verdict['verdict']}' for version {version}.",
            }
        ],
        "evidence": _evidence(
            "renew",
            name,
            verdict["verdict"],
            verdict["why"],
            verdict["revisit"],
            version,
            str(target.get("team_id", "")),
            sorted(_serious(rows)),
        ),
    }


def _vulnerability_reason(rows: list[dict[str, Any]]) -> str:
    """Each package with its version, the worst severity, and the file that brings it in."""
    worst = (
        "critical"
        if any(str(r.get("severity", "")).lower() == "critical" for r in rows)
        else "high"
    )
    packages = _names(
        (f"{r.get('package', '')} {r.get('version', '')}".strip() for r in rows), 3
    )
    where = _names(str(r.get("location", "")) for r in rows)
    return f"{packages}, up to {worst}{f', from {where}' if where else ''}"


# Why the digest leaves a target out, the most relevant first. One target can have rows of several
# kinds: Sjel then shows the first of these.
LEFT_OUT_ORDER = (
    "waits-for-release",
    "audit-verdict",
    "memory-rule",
    "no-fix",
    "low",
    "archived",
    "triaged-secrets",
    "generic-secrets",
    "supply-chain",
    "verdict",
)


def build_digest(
    snapshot: dict[str, list[dict[str, Any]]],
    delta: dict[str, Any],
    *,
    security_md_path: Path | None = None,
    memory_rules: list[dict[str, Any]] | None = None,
    today: dt.date | None = None,
    outdated_brew: set[str] | None = None,
) -> dict[str, Any]:
    """Distill a raw security scan into a calm, ranked, plain-English action digest.

    Separates hard gates (never suppressed), actionable items, 1-click safe hardening,
    and filtered noise (active verdicts, decision-memory suppressions, and offline archives).
    `left_out` gives one reason for each target with evidence and without an action item.

    `outdated_brew` names the formulae that Homebrew can upgrade. None means unknown: every
    brew target then gets `brew upgrade`.
    """
    today = today or dt.date.today()
    verdicts = (
        parse_verdicts_map(security_md_path, today=today) if security_md_path else {}
    )
    rules = memory_rules if memory_rules is not None else []

    targets_by_name = {
        str(t.get("name", "")): t
        for t in snapshot.get("targets", [])
        if str(t.get("name", "")) and str(t.get("name", "")) != "homebrew (all)"
    }
    verdict_alert_targets = {
        a.get("target", "") for a in delta.get("verdict_alerts", [])
    }

    def is_verdict_active_ok(name: str) -> bool:
        v = verdicts.get(name)
        if not v:
            return False
        return (
            v["verdict"] in ("ok", "accept")
            and not v["expired"]
            and name not in verdict_alert_targets
        )

    def waits_for_release(name: str) -> bool:
        """True when the owner cannot act: only the publisher can ship the fixed library.

        That is a formula without an upgrade, or an app with a recorded verdict. An app without one still needs a look.
        """
        if name.startswith("brew/"):
            return outdated_brew is not None and name[5:] not in outdated_brew
        return name in verdicts and targets_by_name.get(name, {}).get("kind") == "app"

    def is_secret_triaged(row: dict[str, Any]) -> bool:
        """A repo verdict covers all its secret rows; a `<repo> secrets` verdict covers only them."""
        repo = str(row.get("repo", ""))
        if is_verdict_active_ok(repo):
            return True
        scoped = repo + SECRETS_VERDICT_SUFFIX
        if not is_verdict_active_ok(scoped):
            return False
        pinned = verdicts[scoped]["commits"]
        commit = str(row.get("commit", "")).lower()
        return not pinned or any(
            commit and (p.startswith(commit) or commit.startswith(p)) for p in pinned
        )

    left_out: dict[str, dict[str, str]] = {}

    def leave_out(name: str, kind: str, reason: str) -> None:
        if name:
            left_out.setdefault(name, {}).setdefault(kind, reason)

    def verdict_reason(name: str) -> str:
        v = verdicts[name]
        until = f" until {v['revisit_date']}" if v["revisit_date"] else ""
        return f"The verdict '{v['verdict']}' covers it{until}."

    action_items: list[dict[str, Any]] = []
    suppressed = {
        "verdicted_findings": 0,
        "memory_suppressed_findings": 0,
        "archived_findings": 0,
        "low_or_unfixable_findings": 0,
        "waiting_for_release_findings": 0,
        "triaged_public_secrets": 0,
        "generic_private_secrets": 0,
        "triaged_private_secrets": 0,
    }

    # 1. Hard Gate: Untriaged public repo secrets
    public_secrets_by_repo: dict[str, list[dict[str, Any]]] = {}
    for s in snapshot.get("secrets", []):
        if str(s.get("visibility", "")).lower() != "public":
            continue
        repo = str(s.get("repo", ""))
        if is_secret_triaged(s):
            suppressed["triaged_public_secrets"] += 1
            leave_out(repo, "triaged-secrets", TRIAGED_SECRETS_REASON)
            continue
        public_secrets_by_repo.setdefault(repo, []).append(s)

    for repo, rows in sorted(public_secrets_by_repo.items()):
        action_items.append(
            {
                "score": 100,
                "bucket": "hard_gate",
                "hard_gate": True,
                "target": repo,
                "kind": "public-secret",
                "title": f"Possible secret in public {repo} ({counted(len(rows), 'match', 'matches')})",
                "why": _public_secret_reason(repo, rows, verdicts),
                "action_command": f"security/review audit {repo}",
                "auto_fixable": False,
            }
        )

    # 1b. Private repos: a provider-specific credential rule (an AWS or GitHub token, a private
    # key) needs a look; a generic high-entropy match in a private repo is filtered as noise.
    private_specific: dict[str, list[dict[str, Any]]] = {}
    for s in snapshot.get("secrets", []):
        if str(s.get("visibility", "")).lower() == "public":
            continue
        repo = str(s.get("repo", ""))
        if str(s.get("rule", "")) in GENERIC_SECRET_RULES:
            suppressed["generic_private_secrets"] += 1
            known = str(s.get("visibility", "")).lower() in NOT_PUBLIC
            leave_out(
                repo,
                "generic-secrets",
                "Its generic secret matches are in a repository or file that is not public."
                if known
                else "It has only generic secret matches, but its visibility is unknown. It could be public.",
            )
        elif is_secret_triaged(s):
            suppressed["triaged_private_secrets"] += 1
            leave_out(repo, "triaged-secrets", TRIAGED_SECRETS_REASON)
        else:
            private_specific.setdefault(repo, []).append(s)
    for repo, rows in sorted(private_specific.items()):
        rules_seen = sorted({str(r.get("rule", "")) for r in rows})
        files = sorted({str(r.get("file", "")) for r in rows})
        audited = (verdicts.get(repo) or {}).get("verdict") == "audit"
        action_items.append(
            {
                "score": 58 if audited else 70,
                "bucket": "action",
                "hard_gate": False,
                "target": repo,
                "kind": "secret",
                "title": f"Possible {', '.join(rules_seen[:2])} in {repo} ({counted(len(rows), 'row')})",
                "why": f"Provider-specific credential pattern in {', '.join(files[:2])}. Rotate it if it is real, else record a verdict.",
                "action_command": f"security/review audit {repo}",
                "auto_fixable": False,
            }
        )

    # 2. Hard Gate: MAL-* malicious packages (never suppressed)
    mal_by_target: dict[str, list[dict[str, Any]]] = {}
    for f in snapshot.get("findings", []):
        if _as_bool(f.get("malicious")):
            mal_by_target.setdefault(str(f.get("target", "")), []).append(f)
    for target, rows in sorted(mal_by_target.items()):
        pkgs = sorted({str(r.get("package", "")) for r in rows if r.get("package")})
        action_items.append(
            {
                "score": 100,
                "bucket": "hard_gate",
                "hard_gate": True,
                "target": target,
                "kind": "malicious",
                "title": f"Malicious package advisory in {target}: {', '.join(pkgs[:3])}",
                "why": "OpenSSF MAL-* advisory indicates a confirmed malicious package. Remove or replace immediately.",
                "action_command": f"security/review audit {target}",
                "auto_fixable": False,
            }
        )

    # 3. Hard Gate: Signing / Gatekeeper / Persistence / Unexpected Listener drift
    for ch in delta.get("team_id_changes", []):
        action_items.append(
            {
                "score": 94,
                "bucket": "hard_gate",
                "hard_gate": True,
                "target": ch["target"],
                "kind": "signing",
                "title": f"App signing Team ID changed for {ch['target']}",
                "why": f"Team ID shifted {ch['from']} → {ch['to']}. Verify this came from a legitimate vendor update.",
                "action_command": f"security/review audit {ch['target']}",
                "auto_fixable": False,
            }
        )
    for reg in delta.get("gatekeeper_regressions", []):
        action_items.append(
            {
                "score": 93,
                "bucket": "hard_gate",
                "hard_gate": True,
                "target": reg["target"],
                "kind": "gatekeeper",
                "title": f"Gatekeeper rejected {reg['target']}",
                "why": f"Gatekeeper regressed {reg['from']} → {reg['to']}. Do not bypass; reinstall from official source.",
                "action_command": f"security/review audit {reg['target']}",
                "auto_fixable": False,
            }
        )
    background = {str(p.get("path", "")): p for p in snapshot.get("persistence", [])}
    for item in delta.get("new_persistence_items", []) + delta.get(
        "modified_persistence_items", []
    ):
        is_new = item in delta.get("new_persistence_items", [])
        verb = "New" if is_new else "Modified"
        scope = str(item.get("scope", "system"))
        path = str(item.get("path", ""))
        label = str(item.get("label", path))
        # QuickLook / Spotlight extensions in BTM are passive app plugins, not background daemons.
        if scope == "btm-login-item" and (
            path.endswith((".appex", ".mdimporter"))
            or label.endswith((".appex", ".mdimporter"))
        ):
            continue
        program = str(background.get(path, {}).get("program", ""))
        why = f"It runs: {program}. " if program else f"{path}. "
        if scope == "user-agent" and path.endswith(".plist"):
            cmd = f"uv run security/remediate.py launchagent-confirm --path {shlex.quote(path)} --apply"
            why += "If you installed it, confirm it. If not, unload it with launchagent-bootout."
        elif path.endswith(".plist") and path.startswith("/"):
            cmd = f"plutil -p {shlex.quote(path)}"
            why += "Check that you installed it."
        else:
            cmd = (
                "open x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
            )
            why += "Check that you installed it."
        action_items.append(
            {
                "score": 88,
                "bucket": "hard_gate",
                "hard_gate": True,
                "target": label,
                "kind": "persistence",
                "title": f"{verb} background item: {label}",
                "why": why,
                "action_command": cmd,
                "auto_fixable": False,
                **confirm_answer(background.get(path, {})),
            }
        )

    new_listeners = delta.get("new_exposed_listeners", [])
    for l in new_listeners:
        action_items.append(
            {
                "score": 85,
                "bucket": "hard_gate",
                "hard_gate": True,
                "target": str(l.get("subject", "listener")),
                "kind": "listener",
                "title": f"New non-loopback network listener: {l.get('subject', '')}",
                "why": f"{l.get('detail', 'Listening beyond 127.0.0.1')}. "
                f"Program: {l.get('path') or 'unknown'}",
                "action_command": "lsof -nP -iTCP -sTCP:LISTEN",
                "auto_fixable": False,
            }
        )

    # 4. Expired or drifted verdicts
    has_visible_verdict_alert = False
    for alert in _merged_alerts(delta.get("verdict_alerts", [])):
        if alert.get("kind") == "verdict-expired" and waits_for_release(
            str(alert.get("target", ""))
        ):
            continue
        has_visible_verdict_alert = True
        action_items.append(
            {
                "score": 76,
                "bucket": "action",
                "hard_gate": False,
                "target": str(alert.get("target", "")),
                "kind": str(alert.get("kind", "verdict")),
                "title": _ALERT_TITLES.get(
                    str(alert.get("kind", "")), "Review {} again"
                ).format(alert.get("target", "")),
                "why": _alert_reason(
                    alert,
                    snapshot.get("findings", []),
                    verdicts.get(str(alert.get("target", ""))),
                ),
                "action_command": f"security/review audit {alert.get('target', '')}",
                "auto_fixable": False,
                **_renew_answer(
                    alert,
                    delta["verdict_alerts"],
                    verdicts.get(str(alert.get("target", ""))),
                    targets_by_name.get(str(alert.get("target", "")), {}),
                    snapshot.get("findings", []),
                ),
            }
        )

    # 5. Group vulnerability findings with verdict memory + decision-memory suppression + EPSS scoring
    active_findings_by_target: dict[str, list[dict[str, Any]]] = {}
    for f in snapshot.get("findings", []):
        if _as_bool(f.get("malicious")):
            continue  # already handled in hard gates
        target = str(f.get("target", ""))
        t_row = targets_by_name.get(target, {})
        t_path = str(t_row.get("path", ""))
        t_ver = str(t_row.get("version", ""))
        archived = _is_archived_target(target, t_path)

        if is_verdict_active_ok(target):
            suppressed["verdicted_findings"] += 1
            leave_out(target, "verdict", verdict_reason(target))
            continue
        rule = match_decision_rule(f, rules, current_version=t_ver, today=today)
        if rule is not None:
            suppressed["memory_suppressed_findings"] += 1
            until = f" until {rule['expires_at']}" if rule.get("expires_at") else ""
            why = str(rule.get("reason", "")).strip()
            leave_out(
                target,
                "memory-rule",
                f"A suppression rule hides it{until}{f': {why}' if why else '.'}",
            )
            continue
        if archived:
            suppressed["archived_findings"] += 1
            leave_out(target, "archived", "The repository is archived.")
            continue

        is_kev = _as_bool(f.get("kev"))
        has_fix = bool(str(f.get("fixed_in", "")).strip())
        sev = str(f.get("severity", "")).lower()
        epss = _as_float(f.get("epss"))
        if not (is_kev or (has_fix and (sev in ("critical", "high") or epss >= 0.1))):
            suppressed["low_or_unfixable_findings"] += 1
            if sev in ("critical", "high"):
                leave_out(
                    target, "no-fix", "Its critical or high matches have no fix yet."
                )
            else:
                leave_out(
                    target, "low", "Its matches are below high severity or unrated."
                )
            continue
        if not is_kev and waits_for_release(target):
            suppressed["waiting_for_release_findings"] += 1
            leave_out(
                target,
                "waits-for-release",
                "Homebrew has no newer version. Only a new release can fix it."
                if target.startswith("brew/")
                else "The app has a verdict. Only a new version from its publisher can fix it.",
            )
            continue
        active_findings_by_target.setdefault(target, []).append(f)

    seen_action_targets: set[str] = {a["target"] for a in action_items}

    # Explicit `update` / `replace` verdicts on active (non-archived) local targets always surface calmly
    for target, v in sorted(verdicts.items()):
        if v["verdict"] not in ("update", "replace"):
            continue
        t_row = targets_by_name.get(target)
        if targets_by_name and t_row is None:
            continue
        if _is_archived_target(target, str((t_row or {}).get("path", ""))):
            continue
        if target in seen_action_targets:
            continue
        seen_action_targets.add(target)
        cmd = _action_command(target, outdated_brew)
        action_items.append(
            {
                "score": 78 if v["verdict"] == "replace" else 72,
                "bucket": "action",
                "hard_gate": False,
                "target": target,
                "kind": "review",
                "title": f"{v['verdict'].capitalize()} {target}",
                "why": v["why"] or f"Marked '{v['verdict']}' in Security.md",
                "action_command": cmd,
                "auto_fixable": False,
            }
        )

    for target, rows in sorted(active_findings_by_target.items()):
        if target in seen_action_targets:
            continue
        t_row = targets_by_name.get(target, {})
        v = verdicts.get(target)
        # Targets already actively marked `audit` (not expired) are already tracked; lower score unless KEV
        has_kev = any(_as_bool(r.get("kev")) for r in rows)
        max_epss = max((_as_float(r.get("epss")) for r in rows), default=0.0)
        has_crit = any(str(r.get("severity", "")).lower() == "critical" for r in rows)
        if has_kev:
            score = 95
            bucket = "hard_gate"
            hard_gate = True
        else:
            base = 65 if has_crit else 55
            if v and v["verdict"] == "audit" and not v["expired"]:
                base -= 18  # already triaged to audit, not a fresh surprise
            score = min(84, int(round(base + min(20.0, max_epss * 25.0))))
            bucket = "action" if score >= ACTION_SCORE else "review"
            hard_gate = False
        if bucket == "review":
            leave_out(
                target,
                "audit-verdict",
                f"The verdict 'audit' lowers its score to {score}. An action needs {ACTION_SCORE}.",
            )
            continue
        cmd = _action_command(target, outdated_brew)
        epss_note = f", max EPSS {max_epss:.0%}" if max_epss >= 0.05 else ""
        action_items.append(
            {
                "score": score,
                "bucket": bucket,
                "hard_gate": hard_gate,
                "target": target,
                "kind": "vulnerabilities",
                "title": f"{'KEV alert' if has_kev else 'Fixable vulnerabilities'} in {target} ({counted(len(rows), 'match', 'matches')})",
                "why": f"{_vulnerability_reason(rows)}{epss_note}.",
                "action_command": cmd,
                "auto_fixable": False,
            }
        )

    # 6. Safe 1-click Tier-1 posture auto-harden candidates
    auto_candidates = identify_auto_harden_candidates(snapshot.get("posture", []))
    high_auto = any(c["severity"] == "high" for c in auto_candidates)
    if auto_candidates:
        names = ", ".join(c["path"] for c in auto_candidates)
        action_items.append(
            {
                "score": 68 if high_auto else 48,
                "bucket": "auto_harden",
                "hard_gate": False,
                "target": "mac-posture",
                "kind": "posture",
                "title": f"Auto-harden {counted(len(auto_candidates), 'safe Mac setting')}: {names}",
                "why": "Reversible Tier-1 permissions and package-manager guardrails (saved with .bak backups and 1-click rollback).",
                "action_command": "uv run security/remediate.py auto --apply",
                "auto_fixable": True,
            }
        )

    # The digest does not rank supply-chain signals.
    for row in snapshot.get("supply_chain", []):
        name = str(row.get("target", ""))
        if is_verdict_active_ok(name):
            leave_out(name, "verdict", verdict_reason(name))
        else:
            leave_out(
                name,
                "supply-chain",
                "Supply-chain signals are for review. They do not become actions.",
            )
    acted_on = {item["target"] for item in action_items}

    action_items.sort(
        key=lambda item: (-int(item["score"]), item["target"], item["title"])
    )

    # Determine quiet-unless-actionable notification trigger
    has_hard_gate = any(item["hard_gate"] for item in action_items)
    new_active_urgent = [
        f
        for f in delta.get("new_urgent_findings", [])
        if not _is_archived_target(
            str(f.get("target", "")),
            str(targets_by_name.get(str(f.get("target", "")), {}).get("path", "")),
        )
        and not is_verdict_active_ok(str(f.get("target", "")))
        and match_decision_rule(
            f,
            rules,
            current_version=str(
                targets_by_name.get(str(f.get("target", "")), {}).get("version", "")
            ),
            today=today,
        )
        is None
    ]
    new_untriaged_public_secrets = [
        s
        for s in delta.get("new_secrets", [])
        if str(s.get("visibility", "")).lower() == "public" and not is_secret_triaged(s)
    ]
    has_actionable_delta = bool(
        delta.get("has_previous")
        and (
            delta.get("team_id_changes")
            or delta.get("gatekeeper_regressions")
            or delta.get("new_persistence_items")
            or delta.get("modified_persistence_items")
            or new_listeners
            or has_visible_verdict_alert
            or new_active_urgent
            or new_untriaged_public_secrets
        )
    )
    should_notify = bool(action_items) and (
        has_hard_gate or has_actionable_delta or high_auto
    )

    if any(item["score"] >= 85 for item in action_items):
        status = "urgent"
    elif any(item["score"] >= 45 for item in action_items):
        status = "attention"
    else:
        status = "clean"

    total_suppressed = sum(suppressed.values())
    if not action_items:
        headline = f"All clear — nothing needs action ({total_suppressed} repeat/archived/low rows filtered)."
    elif status == "urgent":
        urgent_n = sum(1 for i in action_items if i["score"] >= 85)
        headline = f"{counted(urgent_n, 'urgent item')} need{'s' if urgent_n == 1 else ''} attention now: {action_items[0]['title']}."
    elif len(action_items) == 1 and action_items[0]["auto_fixable"]:
        headline = (
            f"Almost all clear — {action_items[0]['title']} (1-click reversible fix)."
        )
    else:
        headline = f"{counted(len(action_items), 'item')} to check, starting with: {action_items[0]['title']}."

    return {
        "generated": dt.datetime.now().isoformat(timespec="seconds"),
        "status": status,
        "should_notify": should_notify,
        "headline": headline,
        "actionable_count": len(action_items),
        "hard_gate_count": sum(1 for i in action_items if i["hard_gate"]),
        "untriaged_public_repo_secrets": sum(
            len(v) for v in public_secrets_by_repo.values()
        ),
        "auto_harden_candidates": auto_candidates,
        "action_items": action_items,
        "left_out": [
            {
                "target": name,
                "reason": reasons[min(reasons, key=LEFT_OUT_ORDER.index)],
            }
            for name, reasons in sorted(left_out.items())
            if name not in acted_on
        ],
        "suppressed": suppressed,
        "suppressed_total": total_suppressed,
    }


def render_digest_markdown(digest: dict[str, Any]) -> str:
    """Render a short, scannable plain-English Markdown security digest."""
    status = str(digest.get("status", "clean")).upper()
    lines = [
        "---",
        "type: reference",
        "categories:",
        f'  - "{DASHBOARD_LINK}"',
        f"updated: {digest.get('generated', '')}",
        f"status: {digest.get('status', 'clean')}",
        "---",
        "",
        f"# Security Digest ({status})",
        "",
        f"**{digest.get('headline', '')}**",
        "",
    ]

    items = digest.get("action_items", [])
    non_auto = [i for i in items if not i.get("auto_fixable")]
    auto_candidates = digest.get("auto_harden_candidates", [])

    if non_auto:
        lines.append("## Do now")
        lines.append("")
        for idx, item in enumerate(non_auto[:8], start=1):
            tag = "URGENT" if item.get("hard_gate") else f"score {item.get('score', 0)}"
            lines.append(f"{idx}. **{item['title']}** ({tag}) — {item['why']}")
            if item.get("action_command"):
                lines.append(f"   - Command: `{item['action_command']}`")
        lines.append("")
    else:
        lines.append("## Do now")
        lines.append("")
        lines.append("Nothing urgent needs manual work right now.")
        lines.append("")

    if auto_candidates:
        lines.append("## Safe 1-click hardening")
        lines.append("")
        for c in auto_candidates:
            lines.append(f"- `{c['path']}` ({c['severity']}): {c['detail']}")
        lines.append("")
        lines.append(
            "Preview all: `uv run security/remediate.py auto` · Apply with rollback: `uv run security/remediate.py auto --apply`"
        )
        lines.append("")

    sup = digest.get("suppressed", {})
    lines.append("## Filtered noise")
    lines.append("")
    lines.append(
        f"Calmly filtered **{digest.get('suppressed_total', 0)}** rows: "
        f"{sup.get('verdicted_findings', 0)} covered by active `Security.md` verdicts, "
        f"{sup.get('memory_suppressed_findings', 0)} matched by local decision memory, "
        f"{sup.get('archived_findings', 0)} in offline `_archive/` repos, "
        f"{sup.get('low_or_unfixable_findings', 0)} low/unfixable, "
        f"{sup.get('triaged_public_secrets', 0) + sup.get('triaged_private_secrets', 0)} already-triaged secret rows, and "
        f"{sup.get('generic_private_secrets', 0)} generic secret matches in repos not known to be public."
    )
    lines.append("")
    return "\n".join(lines)
