"""Publish one read-only overview and keep evidence for targeted rescans."""

from __future__ import annotations

import contextlib
import fcntl
import hashlib
import json
import os
import re
import tempfile
import time
import uuid
from collections.abc import Iterator
from pathlib import Path

SCOPES = ("repos", "apps", "installed", "posture")
SCHEMA = 2


def counted(n: int, singular: str, plural: str | None = None) -> str:
    """'1 row', '2 rows'. Text the app shows never says 'row(s)'."""
    return f"{n} {singular if n == 1 else plural or singular + 's'}"


def read_json(path: Path) -> dict:
    try:
        value = json.loads(path.read_bytes())
    except (OSError, ValueError):
        return {}
    return value if isinstance(value, dict) else {}


@contextlib.contextmanager
def report_lock(folder: Path) -> Iterator[None]:
    """Hold the report files of `folder` while they are read and replaced as one set.

    The lock is on the folder itself, so no lock file appears beside the reports. Do not nest it.
    """
    fd = os.open(folder, os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def publish_json(path: Path, value: dict) -> None:
    data = json.dumps(value, indent=2) + "\n"
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        staged = Path(tmp) / path.name
        staged.write_text(data, encoding="utf-8")
        staged.replace(path)


_ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
_FRAME = re.compile(r"[\u2500-\u257f]+")
# A runner's closing line says only that something failed.
_ERROR_LINE = re.compile(
    r"^(?:npm )?(?:error|err!|fatal|failed)\b(?!: script )|\b\w*(?:Error|Exception): |^(?:not ok|✖|✗) ",
    re.IGNORECASE,
)


def failure_reason(output: str, limit: int = 400) -> str:
    """The part of a command's output that says why it failed: from the first error line on, or else the end."""
    text = _FRAME.sub("", _ANSI.sub("", output))
    lines = [line.strip() for line in text.splitlines()]
    lines = [line for line in lines if line.strip("^~|- ")]
    for number, line in enumerate(lines):
        if _ERROR_LINE.search(line):
            return "\n".join(lines[number:])[:limit].rstrip()
    while len(lines) > 1 and len("\n".join(lines)) > limit:
        lines.pop(0)
    return "\n".join(lines)[-limit:]


# Notes in a target's `error` that are no failure: the optional scanner is not installed, or the
# repository has no packages. Every other error means that a scanner did not finish.
OSV_UNAVAILABLE = "OSV unavailable"
OSV_NO_PACKAGES = "OSV found no packages"


def scan_gap(error: str) -> str:
    """What did not finish in the scan of a target, or "" for a completed scan."""
    for note in (OSV_UNAVAILABLE, OSV_NO_PACKAGES):
        error = error.replace(note, "")
    return " ".join(error.split())


def coverage(
    previous: dict, only: str | None, targeted: bool, rows: list[dict]
) -> dict:
    # A one-repository rescan cannot refresh the clock for all repositories.
    times = dict(previous.get("scope_times") or {})
    now = time.time()
    if not targeted:
        for scope in (only,) if only else SCOPES:
            times[scope] = now
    return {
        "generation": uuid.uuid4().hex,
        "scope_times": times,
        "checked_repos": [
            r["name"]
            for r in rows
            if r["kind"] == "repo" and not r["error"] and r["components"] > 0
        ],
    }


DECISIONS = "decisions.json"
DIGEST_KEYS = (
    "status",
    "headline",
    "should_notify",
    "actionable_count",
    "auto_harden_candidates",
    "suppressed_total",
    "untriaged_public_repo_secrets",
    "action_items",
    "left_out",
)
UPDATE_KEYS = (
    "kind",
    "package",
    "current",
    "latest",
    "severity",
    "vuln",
    "auto_updatable",
    "blocked_reason",
    "route",
    "reason",
)


def _project_part(overview: dict) -> dict:
    """Only queue evidence. Never use cached paths or policy as authority to modify a checkout."""
    projects = []
    for project in overview["projects"]:
        updates = [
            {k: u[k] for k in UPDATE_KEYS if k in u}
            for u in project["updates"]
            if u["kind"] == "security" and u["route"] != "snoozed"
        ]
        if updates:
            projects.append(
                {
                    "name": project["name"],
                    "policy": project["policy"],
                    "updates": updates,
                }
            )
    # Group counts let Sjel for Mac summarise all projects without its own copy of the group rule.
    groups = [
        {"name": g["name"], "project_count": g["project_count"]}
        for g in overview.get("groups", [])
    ]
    return {"groups": groups, "projects": projects}


def _digest_part(digest: dict) -> dict:
    # A decision is a group, not a row. Its title can change when more matches arrive.
    occurrences: dict[tuple[str, str], int] = {}
    for item in digest["action_items"]:
        key = (item["target"], item["kind"])
        ordinal = occurrences.get(key, 0)
        occurrences[key] = ordinal + 1
        item["id"] = hashlib.sha256(json.dumps([*key, ordinal]).encode()).hexdigest()[
            :24
        ]
    return {k: digest[k] for k in DIGEST_KEYS if k in digest}


def publish_decisions(
    folder: Path,
    scan: dict,
    *,
    digest: dict | None = None,
    overview: dict | None = None,
) -> bool:
    """Write `decisions.json`, the one snapshot Sjel for Mac reads, in a single atomic step.

    A part that is not given is kept from the previous file only when that file has the same
    scan generation. Without a digest for this generation nothing is written: a snapshot with
    stale decisions is worse than none. Returns whether the file was written.
    """
    previous = read_json(folder / DECISIONS)
    same = previous.get("schema_version") == SCHEMA and previous.get(
        "generation"
    ) == scan.get("generation")
    if digest is not None:
        decisions = _digest_part(digest)
    elif same:
        decisions = {k: previous[k] for k in DIGEST_KEYS if k in previous}
    else:
        return False
    if overview is not None:
        projects = _project_part(overview)
    elif same and previous.get("projects") is not None:
        projects = {
            "groups": previous.get("groups", []),
            "projects": previous["projects"],
        }
    else:
        projects = {"groups": [], "projects": None}
    delta = scan.get("delta", {})
    drift = sum(
        delta.get(key, 0)
        for key in (
            "team_id_changes",
            "new_persistence_items",
            "modified_persistence_items",
            "new_exposed_listeners",
        )
    ) + scan.get("verdict_alerts", 0)
    publish_json(
        folder / DECISIONS,
        {
            "schema_version": SCHEMA,
            "generation": scan.get("generation"),
            "scanned": scan.get("scanned"),
            "scope_times": scan.get("scope_times", {}),
            "scan_errors": len(scan.get("errors", ["missing scan"])),
            "drift_count": drift,
            **decisions,
            **projects,
        },
    )
    return True
