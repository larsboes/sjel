#!/usr/bin/env python3
"""Pause guarded background work while the Mac runs hot or on battery, and resume it after.

Sjel for Mac reports the thermal state and the power source and calls `reconcile`. This
script decides which process trees to pause and sends SIGSTOP or SIGCONT. It records each
process it paused, so it resumes only those, and only while the PID still names the same
process. `release` resumes everything it paused; Sjel calls it when it quits.

Runs under /usr/bin/python3 from the app, so it stays compatible with Python 3.9.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import signal
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable

import services

STATE_FILE = (
    Path.home() / "Library" / "Application Support" / "Sjel" / "hardware-guard.json"
)

HOT_STATES = ("serious", "critical")  # pause at these thermal states
COOL_STATE = "nominal"  # resume only here; "fair" keeps the current decision
LOW_CHARGE = 30  # percent on battery: below it, every group pauses
RESUME_CHARGE = 35  # percent on battery: a low-charge pause ends at or above it
START_TOLERANCE = 3  # seconds: a recorded start time still names the same process


@dataclass(frozen=True)
class Rule:
    """A process tree the guard may pause: the root matches `root`, descendants follow."""

    name: str
    group: str  # heavy: pauses on battery and when hot. agent: pauses when hot or low.
    root: str  # regex searched in the root process's full command line


RULES = (
    Rule("Local LLM (Ollama runner)", "heavy", r"(^|/)ollama runner\b"),
    Rule("Sjel Music worker", "heavy", r"/music/music queue work\b"),
    *(
        Rule(f"Work started by {who}", "agent", re.escape(marker))
        for marker, who in services.AGENT_SHELL_MARKERS.items()
    ),
)


@dataclass
class Decision:
    groups: set[str]
    hot: bool
    low: bool
    reasons: list[str]


def decide(
    thermal: str, on_battery: bool, charge: int, previous: dict[str, Any]
) -> Decision:
    """Which groups to pause. Hot and low-charge pauses hold until clearly over."""
    hot = thermal in HOT_STATES or (bool(previous.get("hot")) and thermal != COOL_STATE)
    low = on_battery and (
        charge < LOW_CHARGE or (bool(previous.get("low")) and charge < RESUME_CHARGE)
    )
    groups: set[str] = set()
    reasons: list[str] = []
    if hot:
        groups |= {"heavy", "agent"}
        reasons.append(f"thermal state {thermal}")
    if low:
        groups |= {"heavy", "agent"}
        reasons.append(f"battery at {charge}%")
    elif on_battery:
        groups.add("heavy")
        reasons.append("on battery")
    return Decision(groups, hot, low, reasons)


def _ancestors(rows: dict[int, services.ProcessRow], pid: int) -> set[int]:
    seen: set[int] = set()
    while pid in rows and pid not in seen and pid > 1:
        seen.add(pid)
        pid = rows[pid].ppid
    return seen


def _guardable(row: services.ProcessRow) -> bool:
    if row.pid <= 1:
        return False
    name = Path(row.exe).name
    if services._classify_process(name, row.args) == "macos":
        return False
    return "/sjel.app/" not in row.args.lower()


def find_targets(
    rows: dict[int, services.ProcessRow], groups: set[str], self_pid: int
) -> dict[int, Rule]:
    """PIDs to pause: each matching root and its descendants, never this process or its callers."""
    protected = _ancestors(rows, self_pid) | {self_pid}
    children: dict[int, list[int]] = {}
    for row in rows.values():
        children.setdefault(row.ppid, []).append(row.pid)
    found: dict[int, Rule] = {}
    for rule in RULES:
        if rule.group not in groups:
            continue
        pattern = re.compile(rule.root)
        stack = [row.pid for row in rows.values() if pattern.search(row.args)]
        while stack:
            pid = stack.pop()
            if pid in found or pid in protected or not _guardable(rows[pid]):
                continue
            found[pid] = rule
            stack.extend(children.get(pid, []))
    return found


def _same_process(row: services.ProcessRow | None, started: float, now: float) -> bool:
    return row is not None and abs((now - row.age_seconds) - started) <= START_TOLERANCE


def _signal(send: Callable[[int, int], None], pid: int, sig: int) -> bool:
    try:
        send(pid, sig)
    except (ProcessLookupError, PermissionError):
        return False
    return True


def reconcile(
    rows: dict[int, services.ProcessRow],
    thermal: str,
    on_battery: bool,
    charge: int,
    state: dict[str, Any],
    self_pid: int,
    now: float,
    send: Callable[[int, int], None] = os.kill,
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Bring the paused set in line with the decision. Returns (new state, report)."""
    decision = decide(thermal, on_battery, charge, state)
    wanted = find_targets(rows, decision.groups, self_pid)
    recorded = {int(p["pid"]): p for p in state.get("paused", [])}

    resumed = 0
    for pid, rec in recorded.items():
        if pid in wanted and _same_process(rows.get(pid), float(rec["started"]), now):
            continue
        if _same_process(rows.get(pid), float(rec["started"]), now):
            resumed += _signal(send, pid, signal.SIGCONT)

    paused: list[dict[str, Any]] = []
    newly = 0
    for pid, rule in sorted(wanted.items()):
        row = rows[pid]
        rec = recorded.get(pid)
        if not (rec and _same_process(row, float(rec["started"]), now)):
            if not _signal(send, pid, signal.SIGSTOP):
                continue
            newly += 1
        paused.append(
            {
                "pid": pid,
                "started": now - row.age_seconds,
                "rule": rule.name,
                "command": row.args[:160],
            }
        )

    new_state = {
        "hot": decision.hot,
        "low": decision.low,
        "reasons": decision.reasons,
        "paused": paused,
        "updated": now,
    }
    report = {
        "reasons": decision.reasons,
        "paused": len(paused),
        "newly_paused": newly,
        "resumed": resumed,
        "rules": sorted({p["rule"] for p in paused}),
    }
    return new_state, report


def release(
    rows: dict[int, services.ProcessRow],
    state: dict[str, Any],
    now: float,
    send: Callable[[int, int], None] = os.kill,
) -> dict[str, Any]:
    """Resume every process this guard paused that still exists."""
    resumed = 0
    for rec in state.get("paused", []):
        pid = int(rec["pid"])
        if _same_process(rows.get(pid), float(rec["started"]), now):
            resumed += _signal(send, pid, signal.SIGCONT)
    return {
        "reasons": [],
        "paused": 0,
        "newly_paused": 0,
        "resumed": resumed,
        "rules": [],
    }


def _load_state(path: Path) -> dict[str, Any]:
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return {}


def _save_state(path: Path, state: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(state, indent=2))
    os.replace(tmp, path)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--state", type=Path, default=STATE_FILE, help="state file")
    sub = parser.add_subparsers(dest="cmd", required=True)
    p_rec = sub.add_parser(
        "reconcile", help="pause or resume to match the current conditions"
    )
    p_rec.add_argument(
        "--thermal", required=True, choices=["nominal", "fair", "serious", "critical"]
    )
    p_rec.add_argument("--power", required=True, choices=["ac", "battery"])
    p_rec.add_argument(
        "--charge", type=int, required=True, help="battery percent; 100 without one"
    )
    sub.add_parser("release", help="resume everything this guard paused")
    sub.add_parser("status", help="print the recorded state")
    sample = sub.add_parser(
        "sample", help="check Mac heat and load without pausing work"
    )
    sample.add_argument(
        "--seconds",
        type=int,
        default=5,
        help="seconds per window (two windows, 1–60 each)",
    )
    sample.add_argument("--json", action="store_true", help="print structured readings")
    args = parser.parse_args(argv)

    if args.cmd == "sample":
        import hardware_sample

        if not 1 <= args.seconds <= 60:
            sample.error("--seconds must be between 1 and 60")
        report = hardware_sample.collect(args.seconds)
        print(
            json.dumps(report, indent=2)
            if args.json
            else hardware_sample.render(report)
        )
        return 0

    state = _load_state(args.state)
    if args.cmd == "status":
        print(json.dumps(state, indent=2))
        return 0
    now = time.time()
    rows = services.live_process_rows(include_args=True)
    if args.cmd == "release":
        report = release(rows, state, now)
        _save_state(
            args.state,
            {"hot": False, "low": False, "reasons": [], "paused": [], "updated": now},
        )
    else:
        new_state, report = reconcile(
            rows,
            args.thermal,
            args.power == "battery",
            args.charge,
            state,
            os.getpid(),
            now,
        )
        _save_state(args.state, new_state)
    print(json.dumps(report))
    return 0


if __name__ == "__main__":
    sys.exit(main())
