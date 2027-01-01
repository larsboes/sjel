"""Move original documents out of the vault into the folder that Google Drive syncs.

An original leaves the vault only after Drive holds the same bytes and every link to it leads to Drive.
It goes to the Trash. A changed note is kept beside the state first.
"""

from __future__ import annotations

import argparse
import fnmatch
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import unicodedata
from collections import defaultdict
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Callable
from urllib.parse import unquote

from drive_publish import (
    CONFIG,
    IMAGE_EXTENSIONS,
    PublishError,
    Runner,
    config_folder_id,
    gog,
    load_state,
    save_state,
    state_file,
    vault_path,
)

DOCUMENTS = Path.home() / "Documents"
# These belong to the vault itself. Everything else in a folder is a document.
NOTES = {".md", ".base", ".canvas"}
# Drive needs time for a large folder. A second run continues where this one stopped.
WAIT_SECONDS = 540
POLL_SECONDS = 10

LINK = re.compile(
    r"(?P<wiki_embed>!?)\[\[(?P<wiki>[^\]|#\n]+?)(?P<wiki_part>#[^\]|\n]*)?(?:\\?\|(?P<alias>[^\]\n]*))?\]\]"
    r"|(?P<embed>!?)\[(?P<label>[^\]\n]*)\]\((?:<(?P<angle>[^>\n]+)>|(?P<plain>(?:[^()\s]|\([^()\s]*\))+))\)"
)
# A block in a note runs or draws this file, such as a chart from a table.
BLOCK_FILE = re.compile(r"^[>\s]*(?:file|data|src):[ \t]+(.+?)[ \t]*$", re.M)
OBSIDIAN = "obsidian://open?"


@dataclass
class Move:
    source: str  # in the vault
    target: str  # below the documents folder
    links: int = 0


@dataclass
class Plan:
    moves: list[Move] = field(default_factory=list)
    stays: list[tuple[str, str]] = field(default_factory=list)
    unclear: list[tuple[str, str]] = field(default_factory=list)


def nfc(text: str) -> str:
    return unicodedata.normalize("NFC", text)


def digest(path: Path, kind: str = "sha256") -> str:
    with path.open("rb") as file:
        return hashlib.file_digest(file, kind).hexdigest()


def visible(names: list[str]) -> list[str]:
    """Folders to read. Hidden ones and folders of secrets are never opened."""
    return [
        n
        for n in names
        if not n.startswith((".", "node_modules")) and "credential" not in n.lower()
    ]


def note_files(vault: Path, others: list[Path]) -> list[Path]:
    """Every note and canvas that can link to a document."""
    found = []
    for root in (vault, *others):
        for folder, names, files in os.walk(root):
            names[:] = visible(names)
            found += [Path(folder) / n for n in files if n.endswith((".md", ".canvas"))]
    return sorted(found)


class Links:
    """Finds which document a link means, as Obsidian does."""

    def __init__(self, vault: Path, sources: list[str]) -> None:
        self.vault = vault
        self.paths = {nfc(s): s for s in sources}
        self.unclear: set[tuple[str, str]] = set()
        self.names: dict[str, list[str]] = defaultdict(list)
        for folder, names, files in os.walk(vault):
            names[:] = visible(names)
            for name in files:
                if Path(name).suffix.lower() not in NOTES:
                    path = (Path(folder) / name).relative_to(vault).as_posix()
                    self.names[nfc(name).lower()].append(path)

    def document(self, target: str, note: Path) -> str | None:
        target = nfc(unquote(target.strip()))
        if target in self.paths:
            return self.paths[target]
        if note.is_relative_to(self.vault):
            near = os.path.normpath(
                note.parent.relative_to(self.vault) / target.removeprefix("./")
            )
            if nfc(near) in self.paths:
                return self.paths[nfc(near)]
        # A name alone is clear only when one file in the vault has it.
        same = self.names.get(target.lower(), []) if "/" not in target else []
        if len(same) == 1:
            return self.paths.get(nfc(same[0]))
        if any(nfc(path) in self.paths for path in same):
            self.unclear.add((note.name, target))
        return None

    def of(self, match: re.Match, note: Path) -> tuple[str | None, str, str, bool]:
        """The document, the part after #, the words of the link, and if it is shown in the note."""
        if match["wiki"]:
            path = self.document(match["wiki"], note)
            words = match["alias"] or Path(match["wiki"].strip()).stem
            return path, match["wiki_part"] or "", words, bool(match["wiki_embed"])
        target = match["angle"] or match["plain"]
        if target.startswith(OBSIDIAN):
            file = re.search(r"[?&]file=([^&#]+)", target)
            vault = re.search(r"[?&]vault=([^&#]+)", target)
            if not file or not vault or unquote(vault[1]) != self.vault.name:
                return None, "", "", False
            target = unquote(file[1])
        elif re.match(r"[a-z][a-z0-9+.-]*:", target, re.I):
            return None, "", "", False
        target, mark, part = target.partition("#")
        return (
            self.document(target, note),
            mark + part,
            match["label"],
            bool(match["embed"]),
        )


def header_end(text: str) -> int:
    match = re.match(r"---\n.*?\n---(?:\n|$)", text, re.S)
    return match.end() if match else 0


def drive_url(file_id: str) -> str:
    return f"https://drive.google.com/file/d/{file_id}/view"


def rewrite(
    text: str, note: Path, links: Links, found: dict[str, tuple[str, str]]
) -> str:
    """The text with each link to a moved document leading to Drive. `found` maps it to target and ID."""
    header = header_end(text)

    def change(match: re.Match) -> str:
        path, part, words, _ = links.of(match, note)
        if path not in found:
            return match[0]
        target, file_id = found[path]
        url = drive_url(file_id)
        if match.start() < header:
            return url
        page = re.search(r"page=(\d+)", part)
        words = (words or Path(path).stem).replace("[", "(").replace("]", ")")
        title = target.replace("\\", "").replace('"', "'").replace("|", "-")
        # Drive opens no page of a PDF from a link, so the page stays as words.
        return f'[{words}]({url} "{title}")' + (f" (page {page[1]})" if page else "")

    return LINK.sub(change, text)


def make_plan(vault: Path, folder: str, notes: list[Path], skip: list[str]) -> Plan:
    base = vault / folder
    if not base.is_dir() or ".." in Path(folder).parts or len(Path(folder).parts) < 2:
        raise PublishError(f"{folder} is no folder inside an area of the vault")
    area = Path(folder).parts[0]
    plan, files = Plan(), []
    for path in sorted(p for p in base.rglob("*") if p.is_file()):
        name = path.relative_to(vault).as_posix()
        if path.name.startswith(".") or path.suffix.lower() in NOTES:
            continue
        if path.is_symlink() or any(p.startswith(".") for p in Path(name).parts):
            plan.stays.append((name, "a link or a hidden folder"))
        elif any(fnmatch.fnmatch(name, pattern) for pattern in skip):
            plan.stays.append((name, "skipped by --skip"))
        else:
            files.append(name)
    links = Links(vault, files)
    count: dict[str, int] = defaultdict(int)
    shown: dict[str, str] = {}
    for note in notes:
        text = note.read_text(encoding="utf-8", errors="replace")
        if note.suffix == ".canvas":
            for name in files:
                if (
                    json.dumps(name, ensure_ascii=False) in text
                    or json.dumps(name) in text
                ):
                    shown[name] = f"the canvas {note.name} shows it"
            continue
        for match in BLOCK_FILE.finditer(text, header_end(text)):
            path = links.document(match[1].strip("\"'[]"), note)
            if path:
                shown[path] = f"the note {note.stem} uses it"
        for match in LINK.finditer(text):
            path, _, _, embed = links.of(match, note)
            if path:
                count[path] += 1
                if embed and Path(path).suffix[1:].lower() in IMAGE_EXTENSIONS:
                    shown[path] = f"the note {note.stem} shows it"
    for name in files:
        if name in shown:
            plan.stays.append((name, shown[name]))
        else:
            target = Path(name).relative_to(area).as_posix()
            plan.moves.append(Move(name, target, count[name]))
    plan.unclear = sorted(links.unclear)
    return plan


def copy_documents(vault: Path, documents: Path, moves: list[Move]) -> None:
    for move in moves:
        source, target = vault / move.source, documents / move.target
        if target.exists():
            if digest(source) != digest(target):
                raise PublishError(f"another file is already at {target}")
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)
        if digest(source) != digest(target):
            raise PublishError(f"the copy of {move.source} differs from its original")


def children(run: Runner, folder_id: str) -> dict[str, dict]:
    found: dict[str, dict] = {}
    page = ""
    while True:
        answer = run(
            [
                "drive",
                "ls",
                "--parent",
                folder_id,
                "--max",
                "1000",
                "--fields",
                "files(id,name,md5Checksum,mimeType),nextPageToken",
                *(["--page", page] if page else []),
            ]
        )
        found |= {nfc(f["name"]): f for f in answer.get("files") or []}
        page = answer.get("nextPageToken") or ""
        if not page:
            return found


def in_drive(
    run: Runner, root_id: str, documents: Path, moves: list[Move]
) -> dict[str, str]:
    """The Drive ID of each document whose bytes have arrived."""
    folders: dict[str, dict[str, dict] | None] = {"": children(run, root_id)}

    def listing(folder: str) -> dict[str, dict] | None:
        if folder not in folders:
            parent, _, name = folder.rpartition("/")
            entry = (listing(parent) or {}).get(nfc(name))
            folders[folder] = children(run, entry["id"]) if entry else None
        return folders[folder]

    arrived = {}
    for move in moves:
        folder, _, name = move.target.rpartition("/")
        entry = (listing(folder) or {}).get(nfc(name))
        if entry and entry.get("md5Checksum") == digest(documents / move.target, "md5"):
            arrived[move.source] = entry["id"]
    return arrived


def to_trash(path: Path) -> None:
    subprocess.run(["/usr/bin/trash", str(path)], check=True, capture_output=True)


def remove_empty(folder: Path) -> None:
    for path in sorted([folder, *folder.rglob("*")], reverse=True):
        if path.is_dir() and {p.name for p in path.iterdir()} <= {".DS_Store"}:
            (path / ".DS_Store").unlink(missing_ok=True)
            path.rmdir()


def cmd_documents(
    args: argparse.Namespace,
    run: Runner = gog,
    out=None,
    trash: Callable[[Path], None] = to_trash,
    sleep: Callable[[float], None] = time.sleep,
) -> int:
    out = out or sys.stdout
    if not args.folder:
        raise PublishError("name the folder, for example: documents Areas/Travel")
    vault = vault_path(args)
    documents = Path(args.documents or DOCUMENTS).expanduser()
    settings = json.loads(CONFIG.read_text()) if CONFIG.is_file() else {}
    others = [Path(p).expanduser() for p in settings.get("link_folders", [])]
    folder = args.folder.strip("/")
    notes = note_files(vault, others)
    plan = make_plan(vault, folder, notes, args.skip)
    for name, why in plan.stays:
        print(f"stays   {name}: {why}", file=out)
    for move in plan.moves:
        print(f"move    {move.source}  ({move.links} links)", file=out)
    for note, target in plan.unclear:
        print(f"unclear {note}: several files are named {target}", file=out)
    print(
        f"{len(plan.moves)} documents go to {documents}, {len(plan.stays)} stay.",
        file=out,
    )
    if not args.write or not plan.moves:
        return 0
    if plan.unclear:
        raise PublishError("give each unclear link its full path first")

    root_id = config_folder_id("documents_folder_id")
    copy_documents(vault, documents, plan.moves)
    waited = 0
    while len(ids := in_drive(run, root_id, documents, plan.moves)) < len(plan.moves):
        if waited >= WAIT_SECONDS:
            print(
                f"Drive holds {len(ids)} of {len(plan.moves)}. Nothing left the vault. Run this again later.",
                file=out,
            )
            return 1
        sleep(POLL_SECONDS)
        waited += POLL_SECONDS

    state_path = state_file(args, "documents.json")
    state = load_state(state_path)
    state |= {m.target: ids[m.source] for m in plan.moves}
    save_state(state_path, state)

    found = {m.source: (m.target, ids[m.source]) for m in plan.moves}
    links = Links(vault, list(found))
    stamp = f"{datetime.now():%Y-%m-%d %H%M%S}"
    before = state_path.parent / "documents-before" / stamp
    changed = 0
    for note in notes:
        if note.suffix != ".md":
            continue
        # Bytes, so that a note keeps its line ends.
        text = note.read_bytes().decode("utf-8", errors="surrogateescape")
        new = rewrite(text, note, links, found)
        if new == text:
            continue
        kept = before / note.relative_to(note.anchor)
        kept.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(note, kept)
        note.write_bytes(new.encode("utf-8", errors="surrogateescape"))
        changed += 1
    for move in plan.moves:
        if digest(vault / move.source) != digest(documents / move.target):
            raise PublishError(f"{move.source} changed during the move. It stays.")
    # macOS lets no command line tool use the Trash of iCloud. So the originals leave iCloud as one folder first.
    leaving = state_path.parent / f"{Path(folder).name} from the vault {stamp}"
    for move in plan.moves:
        place = leaving / move.source
        place.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(vault / move.source, place)
    remove_empty(vault / folder)
    try:
        trash(leaving)
    except (OSError, subprocess.CalledProcessError):
        print(f"The Trash refused. The originals are in {leaving}.", file=out)
    print(
        f"Moved {len(plan.moves)}. Changed {changed} notes, and kept them as they were in {before}.",
        file=out,
    )
    return 0
