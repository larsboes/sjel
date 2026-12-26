#!/usr/bin/env python3
"""Preview, create and compare the JSON records of the item notes. It never writes to the vault."""

import argparse
import ctypes
import json
import os
import re
import sys
import tempfile
import unicodedata
import uuid
from collections import Counter
from datetime import date
from pathlib import Path

import yaml

SCHEMA = 1
DOCUMENTS = Path.home() / "Library/Mobile Documents"
VAULT = DOCUMENTS / "iCloud~md~obsidian/Documents/Vault"
RECORDS = DOCUMENTS / "iCloud~io~github~larsboes~sjel/Documents/Gear"
# These two only place the note in Obsidian.
NOTE_ONLY = {"type", "categories"}


def paths() -> tuple[Path, Path]:
    vault = os.environ.get("SJEL_VAULT")
    records = os.environ.get("SJEL_ITEM_RECORDS")
    if vault and not records:
        # A test vault must not reach the real records.
        sys.exit("item-records: set SJEL_ITEM_RECORDS together with SJEL_VAULT")
    return Path(vault or VAULT), Path(records or RECORDS)


def allow_downloads() -> None:
    """Let this process load a file that iCloud removed from the Mac. Background jobs may not do so by default."""
    if sys.platform == "darwin":
        ctypes.CDLL(None).setiopolicy_np(3, 0, 2)


def plain(value):
    if isinstance(value, date):
        return value.isoformat()
    if isinstance(value, dict):
        return {str(key): plain(item) for key, item in value.items()}
    if isinstance(value, list):
        match value:
            case [[str(link)]]:  # YAML reads an unquoted [[link]] as a nested list.
                return f"[[{link}]]"
        return [plain(item) for item in value]
    return value


def read_notes(vault: Path) -> tuple[dict[str, dict], list[str]]:
    """The fields of each item note by note name, and the problems. The apps read the same folder without subfolders."""
    items, problems = {}, []
    for path in sorted((vault / "Atlas/Items").glob("*.md")):
        name = unicodedata.normalize("NFC", path.stem)
        head = re.match(r"---\n(.*?)\n?---\n", path.read_text(encoding="utf-8"), re.S)
        if not head:
            problems.append(f"{name}: no frontmatter")
            continue
        try:
            fields = yaml.safe_load(head[1]) or {}
        except yaml.YAMLError as error:
            problems.append(f"{name}: {str(error).splitlines()[0]}")
            continue
        if fields.get("type") == "item":
            items[name] = {
                str(key): plain(value)
                for key, value in fields.items()
                if key not in NOTE_ONLY
            }
    return items, problems


def record(name: str, fields: dict) -> dict:
    return {
        "schema": SCHEMA,
        "id": fields.get("sjel_id") or str(uuid.uuid4()),
        "note": f"Atlas/Items/{name}.md",
        "fields": fields,
    }


def dump(value: dict) -> str:
    """The layout that Swift's JSONEncoder writes, so a change in the app touches only its own line."""
    text = json.dumps(
        value, ensure_ascii=False, indent=2, sort_keys=True, separators=(",", " : ")
    )
    return (
        re.sub(r"^( *)(.*)(\[|\{)([]}],?)$", r"\1\2\3\n\n\1\4", text, flags=re.M) + "\n"
    )


def read_records(folder: Path) -> tuple[dict[str, dict], list[str]]:
    records, problems = {}, []
    for path in sorted(folder.glob("*.json")):
        name = unicodedata.normalize("NFC", path.stem)
        try:
            value = json.loads(path.read_text(encoding="utf-8"))
            if value["schema"] != SCHEMA:
                raise ValueError(f"format {value['schema']}")
            records[name] = value["fields"]
        except (OSError, ValueError, KeyError, TypeError) as error:
            problems.append(f"{name}: unreadable record ({error})")
    return records, problems


def differences(notes: dict[str, dict], records: dict[str, dict]) -> list[str]:
    """Empty and missing mean the same. A number that the app wrote as text equals the number."""

    def same(a, b):
        if a in (None, "", []) and b in (None, "", []):
            return True
        if isinstance(a, bool) or isinstance(b, bool):
            return a == b
        return a == b or (
            not isinstance(a, (list, dict))
            and not isinstance(b, (list, dict))
            and str(a) == str(b)
        )

    found = [f"{name}: no record" for name in sorted(notes.keys() - records.keys())]
    found += [f"{name}: no note" for name in sorted(records.keys() - notes.keys())]
    for name in sorted(notes.keys() & records.keys()):
        note, saved = notes[name], records[name]
        for key in sorted(note.keys() | saved.keys()):
            if not same(note.get(key), saved.get(key)):
                found.append(
                    f"{name}: {key}: note {note.get(key)!r}, record {saved.get(key)!r}"
                )
    return found


def create(notes: dict[str, dict], folder: Path) -> int:
    """Add the missing records. An existing record is never replaced."""
    folder.mkdir(parents=True, exist_ok=True)
    existing = {
        unicodedata.normalize("NFC", path.stem) for path in folder.glob("*.json")
    }
    for name in sorted(notes.keys() - existing):
        handle, draft = tempfile.mkstemp(dir=folder, prefix=".")
        with os.fdopen(handle, "w", encoding="utf-8") as file:
            file.write(dump(record(name, notes[name])))
        os.link(draft, folder / f"{name}.json")  # fails if the app created it meanwhile
        os.unlink(draft)
    return len(notes.keys() - existing)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["preview", "create", "compare"])
    action = parser.parse_args().action
    vault, folder = paths()
    if action == "create" and (
        vault.resolve() == VAULT.resolve() or folder.resolve() == RECORDS.resolve()
    ):
        sys.exit(
            "item-records: Gear lives in Sjel. Use create only with separate test folders."
        )
    allow_downloads()
    notes, problems = read_notes(vault)
    if not notes:
        sys.exit(f"item-records: no item notes in {vault}/Atlas/Items")
    if action == "preview":
        # Through the file format and back, exactly as the apps will read it.
        records = {
            name: json.loads(dump(record(name, fields)))["fields"]
            for name, fields in notes.items()
        }
        count = Counter(key for fields in notes.values() for key in fields)
        print(
            f"{len(notes)} items, {sum(count.values())} values in {len(count)} fields"
        )
        print(", ".join(f"{key} {number}" for key, number in count.most_common()))
    else:
        if action == "create":
            print(f"{create(notes, folder)} records created in {folder}")
        records, broken = read_records(folder)
        problems += broken
    found = differences(notes, records)
    print("\n".join(problems + found))
    print(f"{len(problems)} problems, {len(found)} differences")
    return int(bool(problems or found))


if __name__ == "__main__":
    sys.exit(main())
