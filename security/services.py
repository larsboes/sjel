#!/usr/bin/env python3
"""Live local ports and services inventory + safe stop actions for Sjel.

Reuses `checks.collect_persistence` and `checks.collect_btm_persistence` so the
CLI, security posture scan, and Sjel for Mac share one source of truth.
"""

from __future__ import annotations

import argparse
import ipaddress
import functools
import json
import os
import re
import shutil
import signal
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict, dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Any

from checks import (
    PersistenceItem,
    collect_btm_persistence,
    collect_persistence,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
LOGIN_ITEMS_SETTINGS = (
    "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
)

# Data-driven catalog of plain-English descriptions, ownership hints, and safe actions.
# Matched by exact launchd label, executable basename, or process name (case-insensitive).
OWN_SERVICES = Path.home() / ".config/sjel/services.json"
KNOWN_SERVICES: dict[str, dict[str, str]] = {
    "io.github.larsboes.sjel.security-drift": {
        "title": "Sjel Security Autopilot",
        "owner": "sjel",
        "sjel_source": "security/remediate.py → security/autopilot.py",
        "explanation": "Runs daily dependency updates and security scans across your ~/Developer repos, apps, and global tools.",
        "consequence": "Pauses automatic daily security scans and dependency updates until re-enabled in Apps & Security.",
    },
    "local.sjel.reels": {
        "title": "Sjel Reels Watcher",
        "owner": "sjel",
        "sjel_source": "reels/normalize.py",
        "explanation": "Watches Vault/Inbox/Reels/ and turns Reels shared from your iPhone into clean Obsidian notes.",
        "consequence": "New Reels shared from iPhone will stay raw in the inbox until you reload this agent.",
    },
    "local.sjel.vault-backup": {
        "title": "Sjel Vault Backup",
        "owner": "sjel",
        "sjel_source": "shell/schedules/local.sjel.vault-backup.plist",
        "explanation": "Copies the Obsidian vault to your external SSD as a dated snapshot daily at 21:00.",
        "consequence": "Stops automatic daily SSD backups of the vault until reloaded.",
    },
    "dev.sjel.mac": {
        "title": "Sjel for Mac",
        "owner": "sjel",
        "sjel_source": "mac/Sjel/",
        "explanation": "Starts Sjel in your menu bar when you log in (legacy bundle ID pointing to ~/Applications/Sjel.app).",
        "consequence": "Sjel will not open automatically at login.",
    },
    "io.github.larsboes.sjel.mac": {
        "title": "Sjel for Mac",
        "owner": "sjel",
        "sjel_source": "mac/Sjel/",
        "explanation": "Your personal Mac companion app for Soundscape, Photo Review, Security, and Agents.",
        "consequence": "Quits Sjel.",
    },
    "controlcenter": {
        "title": "AirPlay Receiver (ControlCenter)",
        "owner": "macos",
        "explanation": "Listens on ports 5000 and 7000 so other Apple devices can AirPlay audio or screen to this Mac.",
        "exposure_note": "All interfaces — disable AirPlay Receiver in System Settings if you do not cast to this Mac (also frees port 5000).",
        "settings_url": "x-apple.systempreferences:com.apple.AirDrop-Handoff-Settings.extension",
        "settings_label": "AirPlay Settings",
        "consequence": "Opens AirDrop & Handoff settings where you can turn off AirPlay Receiver.",
    },
    "rapportd": {
        "title": "Apple Continuity (rapportd)",
        "owner": "macos",
        "explanation": "Handles Handoff, Universal Clipboard, AirDrop discovery, and nearby Apple device communication.",
        "exposure_note": "Intended — required for Continuity with your iPhone and Apple Watch.",
    },
    "ampdevicesagent": {
        "title": "Apple Device Sync (AMPDevicesAgent)",
        "owner": "macos",
        "explanation": "Handles Wi-Fi sync, backup, and Finder discovery for your iPhone and iPad.",
        "exposure_note": "Intended — used for wireless iOS device sync and Xcode/CoreDevice deploys.",
    },
    "sharingd": {
        "title": "AirDrop & Handoff (sharingd)",
        "owner": "macos",
        "explanation": "Powers AirDrop, Handoff, Instant Hotspot, and Shared with You.",
        "exposure_note": "Intended — core macOS sharing daemon.",
    },
    "identityservicesd": {
        "title": "Apple IDS (identityservicesd)",
        "owner": "macos",
        "explanation": "Manages iMessage, FaceTime, and Apple Watch relay sessions.",
        "exposure_note": "Intended — core macOS messaging daemon.",
    },
    "replicatord": {
        "title": "Apple Widget Sync (replicatord)",
        "owner": "macos",
        "explanation": "Replicates widgets and Live Activities between your iPhone, Apple Watch, and Mac.",
        "exposure_note": "Intended — keeps iPhone widgets and Live Activities synced.",
    },
    "homed": {
        "title": "HomeKit Daemon (homed)",
        "owner": "macos",
        "explanation": "Syncs Apple Home accessories and automations over your local network.",
        "exposure_note": "Intended — required for HomeKit.",
    },
    "remotepairingd": {
        "title": "Apple Device Pairing (remotepairingd)",
        "owner": "macos",
        "explanation": "CoreDevice daemon for wireless iPhone and Apple Watch pairing and Xcode/Sjel deploys.",
        "exposure_note": "Intended — required for wireless iOS/watchOS deploys.",
    },
    "interceptor-daemon": {
        "title": "Interceptor Daemon",
        "owner": "third-party",
        "explanation": "Drives Chrome, macOS apps, and iPhone automation for coding agents. Binds to your Tailscale IP so the iPhone runner can dial back without iOS's Local Network prompt.",
        "exposure_note": "Intended — Tailnet-only runner listener for iPhone automation.",
        "consequence": "Stops the Interceptor daemon until the next interceptor CLI command starts it again.",
    },
    "com.interceptor.bridge": {
        "title": "Interceptor Bridge",
        "owner": "third-party",
        "explanation": "Native macOS bridge that gives Interceptor access to Chrome and Accessibility trees.",
        "consequence": "Managed by /Library/LaunchAgents/com.interceptor.bridge.plist (system scope).",
    },
    "rex": {
        "title": "Rex Terminal Server",
        "owner": "third-party",
        "explanation": "Multiplexer server hosting your Rex terminal panes and shells over a local Unix socket (--exit-empty).",
        "exposure_note": "Ephemeral UDP ports opened by Rex server (exact purpose unverified).",
        "consequence": "Stopping Rex server closes all open Rex terminal sessions and agents running inside them.",
    },
    "claude": {
        "title": "Claude Code",
        "owner": "third-party",
        "explanation": "Active Claude Code CLI session listening on a local loopback port for IDE/MCP communication.",
        "exposure_note": "Loopback only — reachable only on this Mac.",
        "consequence": "Terminates this running Claude Code session immediately.",
    },
    "agy": {
        "title": "Antigravity (agy)",
        "owner": "third-party",
        "explanation": "Active Antigravity CLI agent session listening on local loopback ports.",
        "exposure_note": "Loopback only — reachable only on this Mac.",
        "consequence": "Terminates this running Antigravity agent session immediately.",
    },
    "google chrome helper": {
        "title": "Google Chrome (mDNS)",
        "owner": "third-party",
        "explanation": "Chrome's network helper listens on UDP 5353 (mDNS) for Chromecast and local network device discovery.",
        "exposure_note": "Intended while Chrome is open.",
    },
    "sjel": {
        "title": "Sjel for Mac",
        "owner": "sjel",
        "sjel_source": "mac/Sjel/",
        "explanation": "Starts Sjel in your menu bar when you log in (~/Applications/Sjel.app).",
        "consequence": "Sjel will not open automatically at login.",
    },
    "vorssaint": {
        "title": "Vorssaint",
        "owner": "third-party",
        "explanation": "Mac utility and fan-control companion started at login.",
        "consequence": "Toggle in System Settings → Login Items.",
    },
    "tailscale": {
        "title": "Tailscale",
        "owner": "third-party",
        "explanation": "Private WireGuard mesh VPN connecting your Mac, iPhone, and home server.",
        "consequence": "Toggle in System Settings → Login Items.",
    },
    "protonvpn": {
        "title": "Proton VPN",
        "owner": "third-party",
        "explanation": "VPN client required by Sjel media and reel downloads.",
        "consequence": "Toggle in System Settings → Login Items.",
    },
    "rectangle": {
        "title": "Rectangle",
        "owner": "third-party",
        "explanation": "Keyboard window-snapping utility.",
        "consequence": "Open Login Items to remove or toggle this entry.",
    },
    "google drive": {
        "title": "Google Drive",
        "owner": "third-party",
        "explanation": "Google Drive desktop sync app.",
        "consequence": "Open Login Items to remove this stale entry.",
    },
    "squirrel": {
        "title": "Ollama Updater (Squirrel)",
        "owner": "third-party",
        "explanation": "App-embedded updater agent for Ollama. Does not run a model server unless you open Ollama.",
        "consequence": "Toggle in System Settings → Login Items.",
    },
    "com.ollama.ollama": {
        "title": "Ollama Updater",
        "owner": "third-party",
        "explanation": "App-embedded Squirrel agent for Ollama. Not running a model server unless you open Ollama.",
        "consequence": "Managed inside /Applications/Ollama.app (toggle in System Settings → Login Items).",
    },
    "dev.orbstack.orbstack.privhelper": {
        "title": "OrbStack Helper",
        "owner": "third-party",
        "explanation": "Privileged helper daemon for OrbStack/Docker containers. Idle when OrbStack is closed.",
        "consequence": "System daemon in /Library/LaunchDaemons (requires admin rights to remove).",
    },
    "com.vorssaint.utils": {
        "title": "Vorssaint",
        "owner": "third-party",
        "explanation": "Mac utility and fan-control companion started at login.",
        "consequence": "Toggle in System Settings → Login Items.",
    },
    "com.vorssaint.utils.fan-control": {
        "title": "Vorssaint Fan Control",
        "owner": "third-party",
        "explanation": "Background daemon that manages custom fan curves for Vorssaint.",
        "consequence": "Toggle in System Settings → Login Items.",
    },
    "io.tailscale.ipn.macsys": {
        "title": "Tailscale",
        "owner": "third-party",
        "explanation": "Private WireGuard mesh VPN connecting your Mac, iPhone, and home server.",
        "consequence": "Toggle in System Settings → Login Items.",
    },
    "ch.protonvpn.mac": {
        "title": "Proton VPN",
        "owner": "third-party",
        "explanation": "VPN client required by Sjel media and reel downloads.",
        "consequence": "Toggle in System Settings → Login Items.",
    },
    "com.knollsoft.rectangle": {
        "title": "Rectangle",
        "owner": "third-party",
        "explanation": "Keyboard window-snapping utility started at login.",
        "consequence": "Toggle in System Settings → Login Items.",
    },
    "com.google.drivefs": {
        "title": "Google Drive",
        "owner": "third-party",
        "explanation": "Google Drive desktop sync app.",
        "consequence": "Open Login Items to remove this stale entry.",
    },
    "com.google.googleupdater.wake": {
        "title": "Google Updater",
        "helper_group": "Google Updater",
        "owner": "third-party",
        "explanation": "Periodic updater for Google Chrome.",
        "consequence": "Stops automatic background Chrome updates until Chrome re-registers it.",
    },
    "com.google.googleupdater.wake.system": {
        "title": "Google Updater (system)",
        "helper_group": "Google Updater",
        "owner": "third-party",
        "explanation": "Checks for updates to Google software installed for all users.",
    },
    "com.google.keystone.agent": {
        "title": "Google Keystone Updater",
        "owner": "third-party",
        "explanation": "Legacy Google software update agent.",
        "consequence": "Unloads the legacy Google updater agent.",
    },
    "com.google.keystone.xpcservice": {
        "title": "Google Keystone XPC",
        "owner": "third-party",
        "explanation": "Legacy Google updater XPC helper.",
        "consequence": "Unloads the legacy Google updater XPC service.",
    },
    "com.discord.discord.shipit": {
        "title": "Discord Updater",
        "owner": "third-party",
        "explanation": "Background updater for Discord.",
        "consequence": "Managed inside Discord.app.",
    },
}

DEV_BINARIES = {
    "bun",
    "node",
    "deno",
    "vite",
    "esbuild",
    "next-server",
    "uvicorn",
    "gunicorn",
    "flask",
    "rails",
    "ruby",
    "php",
    "wrangler",
    "workerd",
    "hugo",
    "air",
    "cargo",
    "postgres",
    "redis-server",
}

MACOS_PROCESSES = {
    "controlcenter",
    "rapportd",
    "ampdevicesagent",
    "sharingd",
    "identityservicesd",
    "replicatord",
    "homed",
    "mdnsresponder",
    "airplayxpchelper",
    "remotepairingdeviced",
}

_SAFE_BREW_NAME = re.compile(r"^[A-Za-z0-9._@+-]+$")


@dataclass
class PortEndpoint:
    proto: str  # TCP | UDP
    host: str
    port: int
    exposure: str  # loopback | tailscale | lan


@dataclass
class StopAction:
    kind: str  # process | launchagent-bootout | brew-stop | interceptor-stop | open-settings
    label: str
    target: str
    consequence: str
    expected_name: str = ""
    destructive: bool = False


@dataclass
class PortItem:
    id: str
    title: str
    process: str
    pid: int
    parent: str
    started_via: str
    owner: str  # sjel | macos | third-party | dev
    endpoints: list[PortEndpoint] = field(default_factory=list)
    exposure: str = "loopback"  # loopback | tailscale | lan
    exposure_note: str = ""
    explanation: str = ""
    command: str = ""
    sjel_source: str = ""
    attention: bool = False
    stop_action: StopAction | None = None


@dataclass
class ServiceItem:
    id: str
    title: str
    label: str
    kind: str  # launch-agent | launch-daemon | login-item | brew | docker
    state: str  # running | loaded | stopped | stale
    pid: int | None
    owner: str  # sjel | macos | third-party | dev
    path: str
    explanation: str
    helper_group: str = ""
    sjel_source: str = ""
    attention: bool = False
    stop_action: StopAction | None = None


@dataclass
class ProcessRow:
    pid: int
    ppid: int
    rss_kb: int
    cpu: float
    age_seconds: int
    exe: str
    args: str


@dataclass
class AppUsage:
    app: str
    owner: str  # sjel | macos | third-party | dev
    processes: int
    memory_mb: int
    cpu: float


@dataclass
class RunningItem:
    id: str
    title: str
    pid: int
    reason: str  # deleted-program | agent-started
    explanation: str
    memory_mb: int
    age_hours: float
    command: str
    stop_action: StopAction | None = None


# Shell commands that agents run in the background. A child of one of these shells that
# runs longer than AGENT_CHILD_HOURS is probably a forgotten dev server.
AGENT_SHELL_MARKERS = {
    "/.claude/shell-snapshots/": "a Claude Code shell",
}
AGENT_CHILD_HOURS = 2
LSOF_MISSING_NOTE = "lsof is not on PATH, so no listening ports are listed."
TOP_APPS = 15


def _run(cmd: list[str], timeout: int = 10) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(
            cmd, capture_output=True, text=True, timeout=timeout, check=False
        )
    except Exception as exc:
        return subprocess.CompletedProcess(cmd, 1, "", str(exc))


def classify_host_exposure(host: str) -> str:
    h = host.strip("[]").lower()
    if h in ("127.0.0.1", "::1", "localhost"):
        return "loopback"
    if h in ("*", "0.0.0.0", "::"):
        return "lan"
    try:
        ip = ipaddress.ip_address(h)
        if ip.is_loopback:
            return "loopback"
        # Tailscale CGNAT range 100.64.0.0/10 or Tailscale IPv6 fd7a:115c:a1e0::/48
        if ip in ipaddress.ip_network("100.64.0.0/10") or ip in ipaddress.ip_network(
            "fd7a:115c:a1e0::/48"
        ):
            return "tailscale"
    except ValueError:
        pass
    return "lan"


def _worst_exposure(exposures: list[str]) -> str:
    rank = {"loopback": 0, "tailscale": 1, "lan": 2}
    if not exposures:
        return "loopback"
    return max(exposures, key=lambda e: rank.get(e, 0))


def parse_lsof_sockets(
    stdout: str, proto: str
) -> list[tuple[int, str, str, PortEndpoint]]:
    """Parse `lsof -nP -iTCP -sTCP:LISTEN` or `lsof -nP -iUDP` output."""
    rows: list[tuple[int, str, str, PortEndpoint]] = []
    seen: set[tuple[int, str, str, int]] = set()
    lines = stdout.splitlines()
    for line in lines[1:]:
        parts = line.split()
        if len(parts) < 9:
            continue
        proc = parts[0]
        try:
            pid = int(parts[1])
        except ValueError:
            continue
        user = parts[2]
        name = parts[-2] if parts[-1] == "(LISTEN)" else parts[-1]
        # Skip outbound connected UDP sockets and unbound *:* noise.
        if "->" in name or name == "*:*":
            continue
        host, sep, port_str = name.rpartition(":")
        if not sep or not port_str.isdigit():
            continue
        port = int(port_str)
        exposure = classify_host_exposure(host)
        key = (pid, proto, host, port)
        if key in seen:
            continue
        seen.add(key)
        rows.append(
            (
                pid,
                proc,
                user,
                PortEndpoint(proto=proto, host=host, port=port, exposure=exposure),
            )
        )
    return rows


def _inspect_processes(pids: set[int]) -> dict[int, dict[str, Any]]:
    if not pids:
        return {}
    pid_arg = ",".join(str(p) for p in sorted(pids) if p > 0)
    if not pid_arg:
        return {}
    res = _run(["ps", "-ww", "-o", "pid=,ppid=,user=,args=", "-p", pid_arg], timeout=5)
    comm_res = _run(["ps", "-ww", "-o", "pid=,comm=", "-p", pid_arg], timeout=5)
    comms: dict[int, str] = {}
    for line in comm_res.stdout.splitlines():
        m = re.match(r"^\s*(\d+)\s+(.*)$", line)
        if m:
            comms[int(m.group(1))] = m.group(2).strip()

    info: dict[int, dict[str, Any]] = {}
    for line in res.stdout.splitlines():
        m = re.match(r"^\s*(\d+)\s+(\d+)\s+(\S+)\s+(.*)$", line)
        if not m:
            continue
        pid = int(m.group(1))
        ppid = int(m.group(2))
        user = m.group(3)
        args = m.group(4).strip()
        exe = comms.get(pid) or (args.split()[0] if args else "")
        basename = Path(exe).name if exe else ""
        info[pid] = {
            "pid": pid,
            "ppid": ppid,
            "user": user,
            "args": args,
            "exe": exe,
            "basename": basename,
        }
    return info


def _parse_launchctl_list() -> dict[str, tuple[int | None, int | None]]:
    res = _run(["launchctl", "list"], timeout=5)
    jobs: dict[str, tuple[int | None, int | None]] = {}
    for line in res.stdout.splitlines()[1:]:
        parts = line.split("\t")
        if len(parts) < 3:
            parts = line.split(None, 2)
        if len(parts) < 3:
            continue
        pid_raw, status_raw, label = (
            parts[0].strip(),
            parts[1].strip(),
            parts[2].strip(),
        )
        pid = int(pid_raw) if pid_raw.isdigit() else None
        status = int(status_raw) if status_raw.lstrip("-").isdigit() else None
        jobs[label] = (pid, status)
    return jobs


@functools.cache
def own_services(path: Path = OWN_SERVICES) -> dict[str, dict[str, str]]:
    """Descriptions of your own background programs, by label. They have the form of KNOWN_SERVICES."""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    if not isinstance(data, dict):
        return {}
    return {
        label.lower(): {str(k): str(v) for k, v in entry.items()}
        for label, entry in data.items()
        if isinstance(entry, dict)
    }


def _lookup_known(key_candidates: list[str]) -> dict[str, str]:
    for key in key_candidates:
        if not key:
            continue
        hit = own_services().get(key.lower()) or KNOWN_SERVICES.get(key.lower())
        if hit:
            return hit
    return {}


def _classify_process(proc_name: str, args: str, label: str = "") -> str:
    lower_args = args.lower()
    lower_label = label.lower()
    base = Path(args.split()[0]).name.lower() if args else proc_name.lower()
    if (
        lower_label.startswith("local.sjel.")
        or lower_label.startswith("io.github.larsboes.sjel")
        or "/developer/sjel/" in lower_args
        or "/sjel.app/" in lower_args
    ):
        return "sjel"
    if (
        lower_args.startswith("/system/")
        or lower_args.startswith("/usr/libexec/")
        or lower_label.startswith("com.apple.")
        or base in MACOS_PROCESSES
        or proc_name.lower() in MACOS_PROCESSES
    ):
        return "macos"
    if base in DEV_BINARIES or (
        base in ("python", "python3")
        and any(
            tok in lower_args
            for tok in ("http.server", "uvicorn", "flask", "manage.py", "fastapi")
        )
    ):
        return "dev"
    return "third-party"


def _parse_lsof_cwds(output: str) -> dict[int, str]:
    """Parse `lsof -a -p p1,p2,... -d cwd -Fn` output into `{pid: cwd}`."""
    cwds: dict[int, str] = {}
    current_pid: int | None = None
    for line in output.splitlines():
        if line.startswith("p") and line[1:].isdigit():
            current_pid = int(line[1:])
        elif line.startswith("n") and current_pid is not None:
            cwds[current_pid] = line[1:].strip()
    return cwds


def _process_cwds(pids: list[int] | set[int]) -> dict[int, str]:
    valid = [pid for pid in pids if pid > 0]
    if not valid:
        return {}
    pid_arg = ",".join(str(pid) for pid in valid)
    res = _run(["lsof", "-a", "-p", pid_arg, "-d", "cwd", "-Fn"], timeout=5)
    return _parse_lsof_cwds(res.stdout)


def _process_cwd(pid: int) -> str:
    return _process_cwds([pid]).get(pid, "")


def _dev_explanation(pid: int, args: str, endpoints: list[PortEndpoint]) -> str:
    ports = ", ".join(str(e.port) for e in endpoints[:4])
    cwd = _process_cwd(pid)
    source = cwd or args
    repo_match = re.search(r"/Developer/([^/\s]+)", source)
    if repo_match:
        where = f" in ~/Developer/{repo_match.group(1)}"
    elif cwd:
        where = f" in {cwd.replace(str(Path.home()), '~')}"
    else:
        where = ""
    return (
        f"Local dev process{where}. Stopping ends this process and frees port {ports}."
    )


def _build_port_items(
    tcp_rows: list[tuple[int, str, str, PortEndpoint]],
    udp_rows: list[tuple[int, str, str, PortEndpoint]],
    launchctl_jobs: dict[str, tuple[int | None, int | None]],
    self_pid: int | None,
) -> list[PortItem]:
    by_pid: dict[int, dict[str, Any]] = {}
    for pid, proc, user, ep in tcp_rows + udp_rows:
        bucket = by_pid.setdefault(pid, {"proc": proc, "user": user, "endpoints": []})
        bucket["endpoints"].append(ep)

    proc_info = _inspect_processes(set(by_pid.keys()))
    parent_pids = {p["ppid"] for p in proc_info.values() if p["ppid"] > 1}
    parent_info = _inspect_processes(parent_pids)
    pid_to_label = {
        pid: label for label, (pid, _) in launchctl_jobs.items() if pid is not None
    }

    items: list[PortItem] = []
    for pid, bucket in sorted(
        by_pid.items(), key=lambda kv: (min(e.port for e in kv[1]["endpoints"]), kv[0])
    ):
        info = proc_info.get(pid, {})
        args = info.get("args", bucket["proc"])
        basename = info.get("basename") or bucket["proc"]
        # Normalize helper names like "Google Chrome Helper (Aperitif)"
        normalized = (
            "google chrome helper"
            if "google chrome helper" in args.lower()
            else basename.lower()
        )
        # Claude Code binary is often named by semver (e.g. 2.1.346) while args say "claude"
        if args.strip() == "claude" or args.strip().startswith("claude "):
            normalized = "claude"
            basename = "claude"

        label = pid_to_label.get(pid, "")
        known = _lookup_known([label, normalized, basename, bucket["proc"]])
        owner = known.get("owner") or _classify_process(basename, args, label)

        ppid = info.get("ppid", 0)
        pinfo = parent_info.get(ppid, {})
        if ppid == 1:
            parent_str = "launchd (1)"
        elif pinfo:
            parent_str = f"{pinfo.get('basename') or pinfo.get('args', '')} ({ppid})"
        else:
            parent_str = f"PID {ppid}" if ppid else "unknown"

        if label:
            started_via = f"launchd ({label})"
        elif ppid == 1 and owner == "macos":
            started_via = "macOS system launchd agent"
        elif normalized == "interceptor-daemon":
            started_via = "On-demand daemon (with com.interceptor.bridge)"
        elif pinfo and pinfo.get("basename", "").lstrip("-") in (
            "zsh",
            "bash",
            "fish",
            "sh",
        ):
            started_via = "Interactive shell"
        elif pinfo and "rex" in pinfo.get("args", "").lower():
            started_via = "Rex terminal"
        elif pinfo and pinfo.get("basename"):
            started_via = pinfo["basename"]
        else:
            started_via = "launchd" if ppid == 1 else "Process"

        endpoints: list[PortEndpoint] = sorted(
            bucket["endpoints"], key=lambda e: (e.proto, e.port, e.host)
        )
        exposure = _worst_exposure([e.exposure for e in endpoints])

        title = known.get("title") or basename
        explanation = known.get("explanation") or (
            _dev_explanation(pid, args, endpoints)
            if owner == "dev"
            else f"Started via {started_via}. Listening on {', '.join(f'{e.proto} {e.port}' for e in endpoints[:4])}."
        )
        exposure_note = known.get("exposure_note") or (
            "Loopback only — reachable only on this Mac."
            if exposure == "loopback"
            else "Reachable on your Tailscale network."
            if exposure == "tailscale"
            else "Listening on all network interfaces — verify this is expected."
        )

        # Determine safe stop action
        stop_action: StopAction | None = None
        is_self = (
            self_pid is not None and pid == self_pid
        ) or "/sjel.app/" in args.lower()
        if known.get("settings_url"):
            stop_action = StopAction(
                kind="open-settings",
                label=f"Open {known.get('settings_label', 'Settings')}",
                target=known["settings_url"],
                consequence=known.get("consequence", "Opens macOS System Settings."),
            )
        elif normalized == "interceptor-daemon":
            stop_action = StopAction(
                kind="interceptor-stop",
                label="Stop Daemon",
                target="interceptor-daemon",
                consequence=known.get(
                    "consequence", "Stops Interceptor daemon until next use."
                ),
            )
        elif (
            not is_self
            and owner != "macos"
            and normalized != "rex"
            and normalized != "google chrome helper"
        ):
            stop_action = StopAction(
                kind="process",
                label="Stop Process",
                target=str(pid),
                expected_name=basename,
                consequence=known.get(
                    "consequence",
                    f"Sends SIGTERM to {title} (PID {pid}) and frees its port.",
                ),
                destructive=(owner == "third-party"),
            )

        attention = owner == "dev" or (
            exposure == "lan"
            and owner not in ("macos",)
            and normalized != "google chrome helper"
        )

        items.append(
            PortItem(
                id=f"port-{pid}",
                title=title,
                process=basename,
                pid=pid,
                parent=parent_str,
                started_via=started_via,
                owner=owner,
                endpoints=endpoints,
                exposure=exposure,
                exposure_note=exposure_note,
                explanation=explanation,
                command=args[:240],
                sjel_source=known.get("sjel_source", ""),
                attention=attention,
                stop_action=stop_action,
            )
        )
    return items


def _collect_brew_services() -> list[ServiceItem]:
    res = _run(["brew", "services", "list"], timeout=8)
    if res.returncode != 0:
        return []
    items: list[ServiceItem] = []
    for line in res.stdout.splitlines()[1:]:
        parts = line.split()
        if len(parts) < 2:
            continue
        name, status = parts[0], parts[1].lower()
        plist_path = parts[3] if len(parts) >= 4 else ""
        is_running = status in ("started", "running")
        items.append(
            ServiceItem(
                id=f"brew-{name}",
                title=f"Homebrew: {name}",
                label=name,
                kind="brew",
                state="running" if is_running else "stopped",
                pid=None,
                owner="third-party",
                path=plist_path,
                explanation=(
                    f"Homebrew service '{name}' is currently running."
                    if is_running
                    else f"Homebrew formula '{name}' provides a background service, currently stopped."
                ),
                stop_action=(
                    StopAction(
                        kind="brew-stop",
                        label="Stop Service",
                        target=name,
                        consequence=f"Runs `brew services stop {name}` and disables auto-start.",
                    )
                    if is_running
                    else None
                ),
            )
        )
    return items


def _collect_docker_containers() -> list[ServiceItem]:
    # Fast check: avoid slow socket hangs when OrbStack/Docker is not running.
    sockets = [
        Path.home() / ".orbstack/run/docker.sock",
        Path("/var/run/docker.sock"),
    ]
    if not any(s.exists() for s in sockets):
        return []
    res = _run(
        [
            "docker",
            "ps",
            "--format",
            "{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.Ports}}\t{{.Status}}",
        ],
        timeout=4,
    )
    if res.returncode != 0:
        return []
    items: list[ServiceItem] = []
    for line in res.stdout.splitlines():
        parts = line.split("\t")
        if len(parts) < 5:
            continue
        cid, name, image, ports, status = parts[:5]
        port_note = f" Ports: {ports}." if ports else ""
        items.append(
            ServiceItem(
                id=f"docker-{cid}",
                title=f"Container: {name}",
                label=image,
                kind="docker",
                state="running",
                pid=None,
                owner="dev",
                path=cid,
                explanation=f"Running Docker container ({image}). {status}.{port_note}",
                attention=True,
            )
        )
    return items


def _login_items() -> tuple[list[PersistenceItem], str]:
    """Keep the Automation request in the on-demand Services command."""
    items = collect_btm_persistence()
    if items is not None:
        return items, ""

    # System Events lists Open at Login. It cannot replace the security scan's
    # inventory of background helpers. Keep those two sources separate.
    script = """JSON.stringify(Application("System Events").loginItems().map(
        item => ({name: item.name(), path: item.path()})
    ))"""
    result = _run(["/usr/bin/osascript", "-l", "JavaScript", "-e", script], timeout=45)
    if result.returncode == 0:
        try:
            rows = json.loads(result.stdout)
        except ValueError:
            rows = None
        if isinstance(rows, list) and all(
            isinstance(row, dict)
            and isinstance(row.get("name"), str)
            and row["name"].strip()
            and isinstance(row.get("path"), str)
            and row["path"].startswith("/")
            for row in rows
        ):
            return (
                [
                    PersistenceItem(
                        scope="open-at-login",
                        label=row["name"],
                        path=row["path"],
                        program="",
                        run_at_load=True,
                        keep_alive=False,
                        sha256="",
                    )
                    for row in rows
                ],
                "Showing Open at Login. Check Background App Activity in Settings.",
            )
    if "-1743" in result.stderr:
        return (
            [],
            "Login Items unavailable. Allow System Events in Privacy & Security → Automation, then refresh.",
        )
    return [], "Could not read Login Items. Check them in System Settings."


def _build_service_items(
    persistence: list[PersistenceItem],
    login_items: list[PersistenceItem],
    launchctl_jobs: dict[str, tuple[int | None, int | None]],
    home: Path,
) -> list[ServiceItem]:
    items: list[ServiceItem] = []
    seen_labels: set[str] = set()
    user_agents_dir = (home / "Library" / "LaunchAgents").resolve()

    for p in persistence:
        label = p.label
        seen_labels.add(label.lower())
        pid, _status = launchctl_jobs.get(label, (None, None))
        is_loaded = label in launchctl_jobs
        runner = Path(p.program.split()[0]).name if p.program.strip() else ""
        known = _lookup_known([label, runner])
        owner = known.get("owner") or _classify_process(label, p.program, label)
        kind = "launch-daemon" if p.scope == "system-daemon" else "launch-agent"
        state = "running" if pid is not None else ("loaded" if is_loaded else "stopped")

        stop_action: StopAction | None = None
        plist_path = Path(p.path)
        if (
            p.scope == "user-agent"
            and plist_path.parent.resolve() == user_agents_dir
            and is_loaded
        ):
            stop_action = StopAction(
                kind="launchagent-bootout",
                label="Unload Agent",
                target=str(plist_path),
                consequence=known.get(
                    "consequence",
                    f"Unloads {label} from launchd now. The plist file stays on disk so you can reload it later.",
                ),
            )

        explanation = known.get("explanation") or (
            f"Scheduled or background {kind.replace('-', ' ')} ({p.program[:100]})."
            if p.program
            else f"Registered {kind.replace('-', ' ')} at {p.path}."
        )

        items.append(
            ServiceItem(
                id=f"plist-{p.path}",
                helper_group=known.get(
                    "helper_group", runner if owner == "sjel" else ""
                ),
                title=known.get("title") or label,
                label=label,
                kind=kind,
                state=state,
                pid=pid,
                owner=owner,
                path=p.path,
                explanation=explanation,
                sjel_source=known.get("sjel_source", ""),
                stop_action=stop_action,
            )
        )

    for b in login_items:
        clean_label = b.label
        if clean_label.lower() in seen_labels:
            continue
        seen_labels.add(clean_label.lower())
        resolved_path = b.path
        is_trashed = "/.Trash/" in resolved_path or (
            resolved_path.startswith("/") and not Path(resolved_path).exists()
        )

        path_stem = (
            Path(resolved_path).stem
            if resolved_path and resolved_path != "(null)"
            else ""
        )
        known = _lookup_known([clean_label, path_stem, b.program])
        owner = known.get("owner") or _classify_process(
            clean_label, resolved_path, clean_label
        )
        if owner == "macos":
            continue

        # Check if app is running via launchctl application.<bundle>.*
        running_pid: int | None = None
        for job_label, (job_pid, _) in launchctl_jobs.items():
            if job_pid is not None and clean_label.lower() in job_label.lower():
                running_pid = job_pid
                break

        state = "stale" if is_trashed else ("running" if running_pid else "loaded")
        explanation = (
            f"Login item path is missing or in Trash. Check {resolved_path} in Login Items."
            if is_trashed
            else known.get("explanation")
            or f"Enabled in macOS Login Items ({resolved_path})."
        )
        stop_action = StopAction(
            kind="open-settings",
            label="Open Login Items",
            target=LOGIN_ITEMS_SETTINGS,
            consequence=known.get(
                "consequence",
                "Opens macOS System Settings → General → Login Items.",
            ),
        )

        items.append(
            ServiceItem(
                id=f"btm-{clean_label}",
                title=f"{known.get('title') or clean_label} (Stale)"
                if is_trashed
                else (known.get("title") or clean_label),
                label=clean_label,
                kind="login-item",
                state=state,
                pid=running_pid,
                owner=owner,
                path=resolved_path,
                explanation=explanation,
                sjel_source=known.get("sjel_source", ""),
                attention=is_trashed,
                stop_action=stop_action,
            )
        )

    items.extend(_collect_brew_services())
    items.extend(_collect_docker_containers())
    return items


def parse_etime(value: str) -> int:
    """Seconds from ps etime: [[dd-]hh:]mm:ss."""
    days, _, clock = value.strip().rpartition("-")
    parts = [int(p) for p in clock.split(":")]
    while len(parts) < 3:
        parts.insert(0, 0)
    hours, minutes, seconds = parts
    return ((int(days or 0) * 24 + hours) * 60 + minutes) * 60 + seconds


def parse_ps_table(stats_out: str, args_out: str) -> dict[int, ProcessRow]:
    """Join `ps -o pid=,ppid=,rss=,%cpu=,etime=,comm=` with `ps -o pid=,args=` by PID."""
    args: dict[int, str] = {}
    for line in args_out.splitlines():
        m = re.match(r"^\s*(\d+)\s+(.*)$", line)
        if m:
            args[int(m.group(1))] = m.group(2).strip()
    rows: dict[int, ProcessRow] = {}
    for line in stats_out.splitlines():
        m = re.match(r"^\s*(\d+)\s+(\d+)\s+(\d+)\s+([\d.]+)\s+(\S+)\s+(.*)$", line)
        if not m:
            continue
        pid = int(m.group(1))
        rows[pid] = ProcessRow(
            pid=pid,
            ppid=int(m.group(2)),
            rss_kb=int(m.group(3)),
            cpu=float(m.group(4)),
            age_seconds=parse_etime(m.group(5)),
            exe=m.group(6).strip(),
            args=args.get(pid, m.group(6).strip()),
        )
    return rows


def app_name(exe: str) -> str:
    """The outermost .app bundle in the program path, else the program name."""
    for part in Path(exe).parts:
        if part.endswith(".app"):
            return part[:-4]
    return Path(exe).name or exe


def summarize_apps(rows: dict[int, ProcessRow], top: int = TOP_APPS) -> list[AppUsage]:
    groups: dict[str, AppUsage] = {}
    for row in rows.values():
        name = app_name(row.exe)
        usage = groups.setdefault(
            name,
            AppUsage(
                app=name,
                owner=_classify_process(Path(row.exe).name, row.exe),
                processes=0,
                memory_mb=0,
                cpu=0.0,
            ),
        )
        usage.processes += 1
        usage.memory_mb += row.rss_kb // 1024
        usage.cpu = round(usage.cpu + row.cpu, 1)
    return sorted(groups.values(), key=lambda u: (-u.memory_mb, u.app))[:top]


def find_attention(
    rows: dict[int, ProcessRow], exists=os.path.exists, self_pid: int | None = None
) -> list[RunningItem]:
    """Processes whose program was deleted, and long-running children of agent shells."""
    items: list[RunningItem] = []
    home = str(Path.home())
    for row in rows.values():
        if row.pid in (0, 1, self_pid):
            continue
        parent = rows.get(row.ppid)
        starter = next(
            (
                who
                for marker, who in AGENT_SHELL_MARKERS.items()
                if parent and marker in parent.args
            ),
            "",
        )
        if row.exe.startswith("/") and not exists(row.exe):
            reason = "deleted-program"
            explanation = (
                f"Its program {row.exe.replace(home, '~')} no longer exists, "
                "so the tool was probably uninstalled while this process kept running."
            )
        elif starter and row.age_seconds >= AGENT_CHILD_HOURS * 3600:
            reason = "agent-started"
            where = _process_cwd(row.pid).replace(home, "~")
            explanation = (
                f"Started by {starter}{f' in {where}' if where else ''} and still running. "
                "Check that no agent session still needs it before you stop it."
            )
        else:
            continue
        name = Path(row.exe).name
        owner = _classify_process(name, row.args)
        stop = None
        if owner not in ("macos", "sjel"):
            stop = StopAction(
                kind="process",
                label="Stop",
                target=str(row.pid),
                consequence=f"Sends SIGTERM to {name} (PID {row.pid}).",
                expected_name=name,
                destructive=True,
            )
        items.append(
            RunningItem(
                id=f"proc-{row.pid}",
                title=name,
                pid=row.pid,
                reason=reason,
                explanation=explanation,
                memory_mb=row.rss_kb // 1024,
                age_hours=round(row.age_seconds / 3600, 1),
                command=row.args[:300],
                stop_action=stop,
            )
        )
    return sorted(items, key=lambda i: (i.reason, -i.memory_mb))


def live_process_rows(*, include_args: bool) -> dict[int, ProcessRow]:
    stats = _run(["ps", "-axww", "-o", "pid=,ppid=,rss=,%cpu=,etime=,comm="])
    args = _run(["ps", "-axww", "-o", "pid=,args="]).stdout if include_args else ""
    return parse_ps_table(stats.stdout, args)


def collect_running(self_pid: int | None = None) -> dict[str, Any]:
    rows = live_process_rows(include_args=True)
    return {
        "processes": len(rows),
        "memory_mb": sum(r.rss_kb for r in rows.values()) // 1024,
        "apps": [asdict(a) for a in summarize_apps(rows)],
        "attention": [asdict(i) for i in find_attention(rows, self_pid=self_pid)],
    }


def collect_snapshot(
    home: Path | None = None, self_pid: int | None = None
) -> dict[str, Any]:
    home = (home or Path.home()).resolve()
    with ThreadPoolExecutor(max_workers=6) as pool:
        tcp_fut = pool.submit(
            _run, ["lsof", "-nP", "-iTCP", "-sTCP:LISTEN"], timeout=10
        )
        udp_fut = pool.submit(_run, ["lsof", "-nP", "-iUDP"], timeout=10)
        launchctl_fut = pool.submit(_parse_launchctl_list)
        persistence_fut = pool.submit(collect_persistence, home, include_empty=False)
        login_fut = pool.submit(_login_items)
        running_fut = pool.submit(collect_running, self_pid)

        tcp_res = tcp_fut.result()
        udp_res = udp_fut.result()
        launchctl_jobs = launchctl_fut.result()
        persistence = persistence_fut.result()
        login_items, login_note = login_fut.result()
        running = running_fut.result()

    tcp_rows = parse_lsof_sockets(tcp_res.stdout, "TCP")
    udp_rows = parse_lsof_sockets(udp_res.stdout, "UDP")

    ports = _build_port_items(tcp_rows, udp_rows, launchctl_jobs, self_pid=self_pid)
    services = _build_service_items(persistence, login_items, launchctl_jobs, home=home)

    non_loopback_count = sum(1 for p in ports if p.exposure != "loopback")
    dev_count = sum(1 for p in ports if p.owner == "dev") + sum(
        1 for s in services if s.owner == "dev"
    )
    sjel_count = sum(1 for p in ports if p.owner == "sjel") + sum(
        1 for s in services if s.owner == "sjel"
    )
    attention_count = (
        sum(1 for p in ports if p.attention)
        + sum(1 for s in services if s.attention)
        + len(running["attention"])
    )

    return {
        "checked_at": datetime.now().astimezone().isoformat(timespec="seconds"),
        "note": " ".join(
            [
                "lsof ran as the current user; root-owned system listeners (such as mDNSResponder) are excluded."
            ]
            + ([LSOF_MISSING_NOTE] if shutil.which("lsof") is None else [])
        ),
        "login_items": {"note": login_note, "settings": LOGIN_ITEMS_SETTINGS},
        "summary": {
            "listening_processes": len(ports),
            "non_loopback": non_loopback_count,
            "dev_processes": dev_count,
            "sjel_services": sjel_count,
            "background_services": len(services),
            "attention": attention_count,
        },
        "ports": [asdict(p) for p in ports],
        "services": [asdict(s) for s in services],
        "running": running,
    }


def stop_target(
    kind: str, target: str, expected_name: str = "", home: Path | None = None
) -> dict[str, Any]:
    """Execute one allowlisted stop/unload action and return a structured result."""
    home = (home or Path.home()).resolve()

    if kind == "process":
        if not target.isdigit():
            return {"ok": False, "message": f"Invalid PID: {target}"}
        pid = int(target)
        if pid <= 1 or pid == os.getpid():
            return {"ok": False, "message": f"Refused to stop protected PID {pid}."}
        info = _inspect_processes({pid}).get(pid)
        if not info:
            return {"ok": True, "message": f"Process {pid} is already stopped."}
        owner = _classify_process(info["basename"], info["args"])
        if owner == "macos" or "/sjel.app/" in info["args"].lower():
            return {
                "ok": False,
                "message": f"Refused to stop protected process {info['basename']} (PID {pid}).",
            }
        if expected_name:
            actual_base = info["basename"].lower()
            expected_low = expected_name.lower()
            if (
                expected_low not in actual_base
                and expected_low not in info["args"].lower()
            ):
                return {
                    "ok": False,
                    "message": f"PID {pid} now belongs to '{info['basename']}', not '{expected_name}'. Refresh and try again.",
                }
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            return {"ok": True, "message": f"Process {pid} was already gone."}
        except PermissionError:
            return {
                "ok": False,
                "message": f"Permission denied sending SIGTERM to PID {pid}.",
            }
        # Wait briefly for graceful exit.
        for _ in range(15):
            time.sleep(0.1)
            if pid not in _inspect_processes({pid}):
                return {
                    "ok": True,
                    "message": f"Stopped {info['basename']} (PID {pid}).",
                }
        return {
            "ok": True,
            "message": f"Sent SIGTERM to {info['basename']} (PID {pid}); it may still be shutting down.",
        }

    if kind == "launchagent-bootout":
        plist = Path(target).expanduser().resolve()
        allowed_dir = (home / "Library" / "LaunchAgents").resolve()
        if plist.parent != allowed_dir or plist.suffix != ".plist":
            return {
                "ok": False,
                "message": f"Only user ~/Library/LaunchAgents/*.plist items can be unloaded: {target}",
            }
        if not plist.is_file():
            return {"ok": False, "message": f"LaunchAgent plist not found: {plist}"}
        uid = os.getuid()
        proc = _run(["launchctl", "bootout", f"gui/{uid}", str(plist)], timeout=15)
        if proc.returncode == 0:
            return {"ok": True, "message": f"Unloaded {plist.name}."}
        detail = proc.stderr.strip() or f"exit code {proc.returncode}"
        return {"ok": False, "message": f"Failed to unload {plist.name}: {detail}"}

    if kind == "brew-stop":
        if not _SAFE_BREW_NAME.match(target):
            return {"ok": False, "message": f"Invalid Homebrew service name: {target}"}
        proc = _run(["brew", "services", "stop", target], timeout=20)
        if proc.returncode == 0:
            return {"ok": True, "message": f"Stopped Homebrew service {target}."}
        detail = (
            proc.stderr.strip() or proc.stdout.strip() or f"exit code {proc.returncode}"
        )
        return {"ok": False, "message": f"Failed to stop {target}: {detail}"}

    if kind == "interceptor-stop":
        proc = _run(["interceptor", "daemon", "stop", "--reason", "manual"], timeout=15)
        if proc.returncode == 0:
            return {"ok": True, "message": "Stopped Interceptor daemon."}
        detail = (
            proc.stderr.strip() or proc.stdout.strip() or f"exit code {proc.returncode}"
        )
        return {"ok": False, "message": f"Failed to stop Interceptor daemon: {detail}"}

    return {"ok": False, "message": f"Unsupported stop action kind: {kind}"}


def _format_text(snapshot: dict[str, Any]) -> str:
    s = snapshot["summary"]
    lines = [
        f"Local ports & services ({snapshot['checked_at']})",
        f"  Ports: {s['listening_processes']} ({s['non_loopback']} non-loopback, {s['dev_processes']} dev) · Sjel: {s['sjel_services']} · Services: {s['background_services']}",
        "",
        "LISTENING PORTS",
    ]
    if note := snapshot["login_items"]["note"]:
        lines.insert(2, f"  {note}")
    for p in snapshot["ports"]:
        eps = ", ".join(f"{e['proto']} {e['host']}:{e['port']}" for e in p["endpoints"])
        lines.append(
            f"  [{p['owner']:11}] {p['title']} (PID {p['pid']}) — {eps} [{p['exposure']}]"
        )
        lines.append(f"                {p['explanation']}")
    lines.append("")
    lines.append("LOCAL SERVICES")
    for svc in snapshot["services"]:
        pid_txt = f" (PID {svc['pid']})" if svc["pid"] else ""
        lines.append(
            f"  [{svc['owner']:11}] {svc['title']}{pid_txt} — {svc['kind']}, {svc['state']}"
        )
        lines.append(f"                {svc['explanation']}")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="List local listening ports and background services, or stop one."
    )
    sub = parser.add_subparsers(dest="command")

    p_list = sub.add_parser("list", help="Print live ports and services")
    p_list.add_argument("--json", action="store_true", help="Emit JSON snapshot")
    p_list.add_argument(
        "--self-pid", type=int, default=None, help="Protect this PID from stop actions"
    )

    p_stop = sub.add_parser("stop", help="Stop an allowlisted process or service")
    p_stop.add_argument(
        "--kind",
        required=True,
        choices=["process", "launchagent-bootout", "brew-stop", "interceptor-stop"],
    )
    p_stop.add_argument("--target", required=True)
    p_stop.add_argument("--expected-name", default="")

    # Allow running with no subcommand (defaults to list, supporting --json directly).
    parser.add_argument("--json", action="store_true", help="Emit JSON snapshot")
    parser.add_argument(
        "--self-pid", type=int, default=None, help="Protect this PID from stop actions"
    )

    args = parser.parse_args(argv)
    if args.command == "stop":
        result = stop_target(args.kind, args.target, expected_name=args.expected_name)
        print(json.dumps(result))
        return 0 if result["ok"] else 1

    snap = collect_snapshot(self_pid=args.self_pid)
    if args.json:
        print(json.dumps(snap, indent=2))
    else:
        print(_format_text(snap))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
