#!/usr/bin/env python3
"""Turn Reels shared from the iPhone into Reel notes.

The Obsidian share sheet saves a note in `Inbox/Reels/` that holds only my text and
the shared link, `[title](https://www.instagram.com/reel/...)`. This script adds the front
matter the Reels Base reads (vault decision 2026-11-23, `Projects/Reels/Reels.md`):

  type: reel, summary (my first line), categories, topic, source (the link), captured, status: inbox

`reel_note` shows a short excerpt in Bases when the capture contains more than a title.
For existing notes this script fills missing source and excerpt properties without changing
user-set values. It never touches `Reels.md` or rewrites a note body.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

DEFAULT_VAULT = (
    Path.home() / "Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault"
)
FOLDER = "Inbox/Reels"
LAUNCH_AGENT = "local.sjel.reels"
RECORD = Path(__file__).resolve().parents[1] / "web/record"
# launchd starts the agent without the PATH of a shell.
UV = ("/opt/homebrew/bin/uv", str(Path.home() / ".local/bin/uv"))
LINK = re.compile(r"\[([^\]]*)\]\((https?://[^)\s]+)\)|(https?://\S+)")
COMMENT = re.compile(r"<!--.*?-->", re.S)
FRONT = re.compile(r"^---\n(.*?)\n---\n?", re.S)


def clean_url(url: str) -> str:
    """Drop tracking parameters from Instagram links (`?igsh=`, `?fqnt=`, `?utm_*`)."""
    if "instagram.com/" in url:
        return url.split("?", 1)[0]
    return url


def quote(value: str) -> str:
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def captured_date(path: Path) -> str:
    st = path.stat()
    stamp = getattr(st, "st_birthtime", st.st_mtime)
    return dt.date.fromtimestamp(stamp).isoformat()


def split_body(body: str):
    """Return (url, my_text): the first link in the body and the text without that link line."""
    url, lines = "", []
    for line in COMMENT.sub("", body).splitlines():
        m = LINK.search(line)
        if m and not url:
            url = clean_url(m.group(2) or m.group(3))
            rest = LINK.sub("", line).strip()
            if rest:
                lines.append(rest)
            continue
        lines.append(line)
    return url, "\n".join(lines).strip()


def excerpt(text: str) -> str:
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    if len(lines) < 2 and len(text) <= 160:
        return ""
    joined = " ".join(lines)
    return joined if len(joined) <= 240 else joined[:239].rstrip() + "…"


def normalize(path: Path, write: bool) -> str | None:
    text = path.read_text(encoding="utf-8")
    m = FRONT.match(text)
    if m:
        front, body = m.group(1), text[m.end() :]
        if "\ntype: reel" not in "\n" + front:
            return None
        url, mine = split_body(body)
        updated = front
        if url and not re.search(
            r"""^source:[ \t]*(?!["']{2}[ \t]*$)\S""", front, re.M
        ):
            updated = (
                re.sub(r"^source:.*$", "source: " + quote(url), updated, flags=re.M)
                if re.search(r"^source:", updated, re.M)
                else updated + "\nsource: " + quote(url)
            )
        preview = excerpt(mine)
        if preview and not re.search(r"^reel_note:", front, re.M):
            updated += "\nreel_note: " + json.dumps(preview, ensure_ascii=False)
        if updated == front:
            return None
        new = "---\n" + updated + text[m.end(1) :]
        action = "capture properties filled"
    else:
        url, mine = split_body(text)
        if not url and not mine:
            return None
        summary = mine.splitlines()[0].strip()[:160] if mine else ""
        front = "\n".join(
            [
                "type: reel",
                "summary: " + quote(summary),
                "categories:",
                '  - "[[Reels]]"',
                "topic:",
                "source: " + quote(url),
                "captured: " + quote(captured_date(path)),
                "status: inbox",
            ]
        )
        preview = excerpt(mine)
        if preview:
            front += "\nreel_note: " + json.dumps(preview, ensure_ascii=False)
        new = "---\n" + front + "\n---\n\n" + text
        action = "front matter added"
    if write:
        path.write_text(new, encoding="utf-8")
    return action


def send_to_reading(folder: Path) -> int:
    """The web app gets each new Reel as a link. What it has already stays as it is there."""
    uv = next((path for path in UV if Path(path).is_file()), None)
    if not uv:
        print("reels: uv not found, nothing sent to Reading", file=sys.stderr)
        return 1
    command = [uv, "run", "--script", str(RECORD), "links", str(folder), "--write"]
    return subprocess.run(command).returncode


def write_launch_agent(vault: Path, reading: bool) -> Path:
    home = Path.home()
    path = home / "Library/LaunchAgents" / f"{LAUNCH_AGENT}.plist"
    log = str(home / "Library/Logs/sjel-reels.log")
    payload = plistlib.dumps(
        {
            "Label": LAUNCH_AGENT,
            "ProgramArguments": [
                "/bin/sh",
                "-c",
                '/bin/sleep 5; exec /usr/bin/python3 -I "$@"',
                LAUNCH_AGENT,
                str(Path(__file__).resolve()),
                "--vault",
                str(vault),
                *(["--reading"] if reading else []),
            ],
            "WatchPaths": [str(vault / FOLDER)],
            "ThrottleInterval": 10,
            "StandardOutPath": log,
            "StandardErrorPath": log,
        }
    )
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as scratch:
        temporary = Path(scratch) / path.name
        temporary.write_bytes(payload)
        temporary.replace(path)
    return path


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument(
        "--vault", type=Path, default=os.environ.get("SJEL_VAULT") or DEFAULT_VAULT
    )
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true")
    mode.add_argument(
        "--write-launch-agent",
        action="store_true",
        help="generate the plist without loading it",
    )
    ap.add_argument(
        "--reading",
        action="store_true",
        help="then send the new Reels to Reading in the web app",
    )
    args = ap.parse_args()
    vault = args.vault.expanduser().absolute()
    folder = vault / FOLDER
    if not folder.is_dir():
        print(f"reels: {folder} not found", file=sys.stderr)
        return 1
    if args.write_launch_agent:
        print(write_launch_agent(vault, args.reading))
        return 0
    for path in sorted(folder.glob("*.md")):
        if path.name == "Reels.md":
            continue
        action = normalize(path, write=not args.dry_run)
        if action:
            print(f"reels: {action}: {path.name}")
    if args.reading and not args.dry_run:
        return send_to_reading(folder)
    return 0


if __name__ == "__main__":
    sys.exit(main())
