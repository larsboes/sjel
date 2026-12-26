#!/usr/bin/env python3
"""Propose filing destinations for a reviewed staging subfolder. Never move files.

Usage: sort-imported-documents.py plan --subfolder NAME

Signals: filename, readable non-PDF text and Sjel category. Dates are suggestions only.
PDFs stay staged for Document Review in Sjel for Mac.
The private CSV contains names and paths; never copy it into the vault or Git history.
"""

import argparse
import csv
import datetime as dt
import json
import os
import re
import subprocess
import tempfile
from pathlib import Path

DEFAULT_VAULT = Path(
    os.environ.get("SJEL_VAULT")
    or Path.home() / "Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault"
)
DEFAULT_STATE = Path.home().resolve() / ".local/state/local-tools/vault-intake"
TODAY = dt.date.today()

KEYWORDS = (
    Path(__file__).resolve().parent / "Sources/VaultIntakeKit/FilingKeywords.json"
)
AREAS = json.loads(KEYWORDS.read_text(encoding="utf-8"))

SJEL = {
    "Finance": "Finance",
    "Tax": "Finance",
    "Insurance": "Finance",
    "Contracts": "Contracts",
    "Housing": "Housing",
    "Move": "Housing",
    "Electricity": "Housing",
    "Health": "Health",
    "Employment": "Work",
    "Education": "Education",
    "Identity": "Identity",
    "Events": "Travel",
    "Vehicles & Travel": "Travel",
    "Reference": "Library",
}


def pattern(w):
    # Long words also match inside German compounds; short words match as whole words only.
    return re.compile(re.escape(w) if len(w) >= 6 else rf"(?<!\w){re.escape(w)}(?!\w)")


KW = {a: [pattern(w) for w in ws.split()] for a, ws in AREAS.items()}

D_ISO = re.compile(r"(20\d\d)[-_.]?(0[1-9]|1[0-2])[-_.]?([0-2]\d|3[01])")
D_DE = re.compile(r"\b([0-2]?\d|3[01])\.(0?[1-9]|1[0-2])\.(20\d\d)\b")
D_YM = re.compile(r"(20\d\d)[-_](0[1-9]|1[0-2])\b")
D_DE2 = re.compile(r"\b([0-2]?\d|3[01])\.(0?[1-9]|1[0-2])\.(\d\d)\b(?!\.)")
MONTHS = {
    m: i
    for i, ms in enumerate(
        [
            "januar jan january",
            "februar feb february",
            "märz mär march mar",
            "april apr",
            "mai may",
            "juni jun june",
            "juli jul july",
            "august aug",
            "september sep sept",
            "oktober okt october oct",
            "november nov",
            "dezember dez december dec",
        ],
        1,
    )
    for m in ms.split()
}
MN = "|".join(sorted(MONTHS, key=len, reverse=True))
D_DMY = re.compile(rf"\b([0-2]?\d|3[01])\.?\s+({MN})\.?\s+(20\d\d)\b", re.I)
D_MDY = re.compile(rf"\b({MN})\.?\s+([0-2]?\d|3[01]),?\s+(20\d\d)\b", re.I)


def text_of(p: Path) -> str:
    ext = p.suffix.lower()
    try:
        if ext in (".docx", ".doc", ".odt", ".html"):
            return subprocess.run(
                ["textutil", "-convert", "txt", "-stdout", str(p)],
                capture_output=True,
                text=True,
                timeout=30,
            ).stdout
        if ext in (".txt", ".csv"):
            return p.read_text(errors="ignore")[:6000]
    except Exception:
        pass
    return ""


def valid(y, m, d):
    try:
        x = dt.date(int(y), int(m), int(d))
    except ValueError:
        return None
    return x if dt.date(2005, 1, 1) <= x <= TODAY else None


def date_of(name: str, text: str):
    for m in D_ISO.finditer(name):
        x = valid(*m.groups())
        if x:
            return x, "name"
    m = D_YM.search(name)
    if m and valid(m.group(1), m.group(2), 1):
        return valid(m.group(1), m.group(2), 1), "name-month"
    found = [valid(y, mo, d) for d, mo, y in D_DE.findall(text)]
    found += [valid(*g) for g in D_ISO.findall(text)]
    found += [valid("20" + y, mo, d) for d, mo, y in D_DE2.findall(text)]
    found += [valid(y, MONTHS[m.lower()], d) for d, m, y in D_DMY.findall(text)]
    found += [valid(y, MONTHS[m.lower()], d) for m, d, y in D_MDY.findall(text)]
    found = [f for f in found if f]
    if found:
        return max(found), "text"
    return None, "none"


def score(name: str, text: str, sjel: str):
    n, t = name.lower(), text.lower()
    s = {a: 0 for a in AREAS}
    for a, words in KW.items():
        for w in words:
            if w.search(n):
                s[a] += 3
            if w.search(t):
                s[a] += 1
    if sjel in SJEL:
        s[SJEL[sjel]] += 2
    ranked = sorted(s.items(), key=lambda kv: -kv[1])
    return ranked


def plan(folder, vault, state):
    vault = vault.expanduser().resolve()
    inbox = vault / "Resources/Inbox/Documents"
    stage = inbox / folder
    if not folder or Path(folder).name != folder or folder.startswith((".", "_")):
        raise SystemExit("Select one non-private staging subfolder by name")
    if not stage.is_dir() or stage.is_symlink() or stage.resolve().parent != inbox:
        raise SystemExit("Selected staging subfolder does not exist or is a symlink")
    with (inbox / "_manifest.csv").open(newline="", encoding="utf-8") as source:
        manifest = {r["path"]: r for r in csv.DictReader(source)}
    rows = []
    for rel, r in manifest.items():
        p = vault / rel
        if p.parent != stage or p.is_symlink() or not p.is_file():
            continue
        text = text_of(p)
        (best, b), (second, s2) = score(p.name, text, r["category"])[:2]
        date, how = date_of(p.name, text)
        area = best if b > 0 else "_Unsorted"
        year = str(date.year) if date else "Undated"
        stem = re.sub(r"^\d{4}[-_.]?\d{2}[-_.]?\d{2}[ _-]*", "", p.stem) or p.stem
        new = (
            f"{date.isoformat()} {stem}{p.suffix}"
            if date and how != "name-month"
            else p.name
        )
        dated = area != "Education"
        # PDFs need page-level review; a Library suggestion needs a human-chosen topic.
        unsure = (
            p.suffix.lower() == ".pdf"
            or area in ("Library", "_Unsorted")
            or b < 4
            or b - s2 < 2
            or (dated and not date)
        )
        dest = rel if unsure else f"Areas/{area}/{year}/{new}"
        rows.append(
            {
                "id": r["id"],
                "from": rel,
                "to": dest,
                "area": area,
                "score": b,
                "runner_up": f"{second}:{s2}",
                "date_from": how,
                "chars": len(text),
                "unsure": int(unsure),
            }
        )
    if not rows:
        raise SystemExit("No staged manifest entries in the selected subfolder")
    state = state.expanduser().absolute()
    state.mkdir(parents=True, mode=0o700, exist_ok=True)
    if (
        state.resolve() != state
        or state.stat().st_uid != os.getuid()
        or state.stat().st_mode & 0o077
    ):
        raise SystemExit("Intake state directory is not private")
    with tempfile.NamedTemporaryFile(
        mode="w",
        newline="",
        encoding="utf-8",
        delete=False,
        dir=state,
        prefix="sort-plan-",
        suffix=".csv",
    ) as f:
        w = csv.DictWriter(f, list(rows[0]))
        w.writeheader()
        w.writerows(rows)
    print(f"{len(rows)} proposals saved to {f.name}. No files moved.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("command", choices=["plan"])
    parser.add_argument("--subfolder", required=True)
    parser.add_argument("--vault", type=Path, default=DEFAULT_VAULT)
    parser.add_argument("--state-dir", type=Path, default=DEFAULT_STATE)
    args = parser.parse_args()
    plan(args.subfolder, args.vault, args.state_dir)
