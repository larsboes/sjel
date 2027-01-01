#!/usr/bin/env python3
"""Export the gear, places, people and trips of the vault as one bundle for the web app.

It never writes to the vault. Its output holds totals only, because the notes describe other people.
The names behind the totals go to the private file of `--details`.
"""

import argparse
import ctypes
import json
import os
import posixpath
import re
import sys
import tempfile
import unicodedata
import uuid
from collections import Counter
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import UTC, date, datetime, timedelta
from decimal import Decimal
from pathlib import Path

import yaml

SCHEMA = 1
CLOUD = Path.home() / "Library/Mobile Documents"
VAULT = CLOUD / "iCloud~md~obsidian/Documents/Vault"
FOLDERS = {
    "items": "Atlas/Items",
    "places": "Atlas/Places",
    "people": "Atlas/People",
    "trips": "Atlas/Events/Trips",
}
TYPES = {"items": "item", "places": "place", "people": "person", "trips": "event"}
# Never listed: unsorted captures, and the old inbox with the folder that agents may not read.
SKIPPED = {"Inbox", "Resources/Inbox"}
# Fixed forever: another value gives every note without a `sjel_id` a new ID.
NAMESPACE = uuid.UUID("5b0d6c1e-3f55-4c0e-9a57-0f6f2f6f7a11")

# An error stops `export` and `compare`, because the bundle would miss a note or mix two up.
ERRORS = {
    "not_downloaded": "iCloud has not downloaded the note",
    "unreadable": "the file or folder cannot be read",
    "bad_frontmatter": "the properties are missing or are not valid YAML",
    "bad_id": "`sjel_id` is not text",
    "duplicate_id": "two notes have the same ID",
    "place_missing": "a trip uses a place that is not in the bundle",
}
WARNINGS = {
    "hub_stays": "hub note, not in the bundle",
    "note_stays": "note of another type, not in the bundle",
    "yaml_comment": "a comment in the properties is not in the bundle",
    "unresolved_link": "the link has no target",
    "ambiguous_link": "the link has several targets",
    "other_link": "a Markdown or obsidian: link to a note has no ID",
    "trip_dates": "the trip has no valid start and end",
    "day_without_trip": "the day note names no trip or several, not in the bundle",
    "day_outside_trip": "the day is not between the start and the end of its trip",
    "day_repeated": "two day notes of a trip have the same date",
}

FRONTMATTER = re.compile(
    r"\A---[ \t]*\r?\n(.*?)^---[ \t]*(?:\r?\n|\Z)", re.DOTALL | re.MULTILINE
)
CODE = re.compile(
    r"^[ \t>]*(?P<fence>`{3,}|~{3,}).*?^[ \t>]*(?P=fence)[ \t]*$"
    r"|(?<!`)(?P<tick>`+)(?!`)[^\n]+?(?<!`)(?P=tick)(?!`)",
    re.DOTALL | re.MULTILINE,
)
WIKILINK = re.compile(r"(!?)\[\[([^\[\]\n]+)\]\]")
OTHER_LINK = re.compile(
    r"\]\(<?(?:obsidian:|(?![a-z][a-z0-9+.-]*:)[^)\n]*\.md\b)", re.IGNORECASE
)


class Refused(Exception):
    """A message for the user. It must not hold a name or a value from a note."""


# Properties


class Properties(yaml.SafeLoader):
    """YAML as Obsidian reads it. PyYAML alone turns `10:30` into 630 and `022` into 18."""

    yaml_implicit_resolvers = {}


for tag, pattern, first in (
    ("null", r"^(?:~|null|Null|NULL|)$", ["~", "n", "N", ""]),
    ("bool", r"^(?:true|True|TRUE|false|False|FALSE)$", list("tTfF")),
    ("float", r"^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?$", list("-0123456789")),
):
    Properties.add_implicit_resolver(
        f"tag:yaml.org,2002:{tag}", re.compile(pattern), first
    )


def number(text: str) -> int | float | str:
    """A number only when JavaScript reads back the same value. A long product code stays text."""
    value = float(text)
    if abs(value) >= 2**53 or Decimal(repr(value)) != Decimal(text):
        return text
    return value if "." in text else int(text)


def build(node: yaml.Node, source: str):
    if isinstance(node, yaml.MappingNode):
        result = {}
        for key, value in node.value:
            if not isinstance(key, yaml.ScalarNode) or key.value in result:
                raise yaml.YAMLError("a property is there twice or has no plain name")
            result[key.value] = build(value, source)
        return result
    if isinstance(node, yaml.SequenceNode):
        raw = source[node.start_mark.index : node.end_mark.index]
        # YAML reads an unquoted [[link]] as a nested list.
        if len(node.value) == 1 and raw.startswith("[[") and raw.endswith("]]"):
            return raw
        return [build(item, source) for item in node.value]
    match node.tag.removeprefix("tag:yaml.org,2002:"):
        case "null":
            return None
        case "bool":
            return node.value.lower() == "true"
        case "float":
            return number(node.value)
        case "str":
            return node.value
    raise yaml.YAMLError("unknown YAML tag")


def has_comment(source: str) -> bool:
    """YAML drops comments. What lies between two tokens is a comment or a space."""
    end = 0
    for token in yaml.scan(source, Loader=Properties):
        if "#" in source[end : token.start_mark.index]:
            return True
        end = max(end, token.end_mark.index)
    return "#" in source[end:]


# Notes


@dataclass
class Note:
    kind: str
    source: str
    fields: dict
    text: str
    id: str = ""
    links: list[dict] = field(default_factory=list)
    # The IDs that the text links to, in order. An embed does not count.
    linked: list[str] = field(default_factory=list)
    # Links to a place without a record: the note is gone, of another type or not unique.
    lost_places: list[str] = field(default_factory=list)

    @property
    def name(self) -> str:
        return posixpath.basename(self.source).removesuffix(".md")


@dataclass
class Vault:
    root: Path
    notes: list[Note] = field(default_factory=list)
    problems: list[dict] = field(default_factory=list)
    totals: Counter = field(default_factory=Counter)
    # Every file of the vault by its lowercase name, for the links.
    files: dict[str, list[str]] = field(default_factory=dict)

    def problem(self, type: str, kind: str, source: str, detail: str = "") -> None:
        self.problems.append(
            {"type": type, "kind": kind, "source": source, "detail": detail}
        )

    @property
    def errors(self) -> int:
        return sum(problem["type"] in ERRORS for problem in self.problems)


def nfc(text: str) -> str:
    return unicodedata.normalize("NFC", text)


def is_dataless(path: Path) -> bool:
    """True for a file that iCloud removed from this Mac. SF_DATALESS is in <sys/stat.h>."""
    return bool(getattr(path.stat(), "st_flags", 0) & 0x40000000)


def forbid_downloads() -> None:
    """Reading a missing file then fails, so this tool cannot change what is on the Mac."""
    if sys.platform == "darwin":
        ctypes.CDLL(None).setiopolicy_np(3, 0, 1)


def kind_of(source: str) -> str:
    return next((k for k, f in FOLDERS.items() if source.startswith(f + "/")), "")


def scan(vault: Vault) -> None:
    """Index every file name for the links, and read the notes of the four folders."""

    def failed(error: OSError) -> None:
        folder = nfc(os.path.relpath(error.filename, vault.root))
        vault.problem("unreadable", kind_of(folder + "/") or "vault", folder)

    for kind, folder in FOLDERS.items():
        if not (vault.root / folder).is_dir():
            vault.problem("unreadable", kind, folder)
    for current, folders, files in os.walk(vault.root, onerror=failed):
        relative = Path(current).relative_to(vault.root)
        folders[:] = sorted(
            name
            for name in folders
            if not name.startswith(".") and nfc(str(relative / name)) not in SKIPPED
        )
        for name in folders:
            source = nfc(str(relative / name))
            if kind_of(source) and (Path(current) / name).is_symlink():
                vault.problem("unreadable", kind_of(source), source)
        for name in sorted(files):
            missing = re.fullmatch(r"\.(.+)\.icloud", name)
            if name.startswith(".") and not missing:
                continue
            source = nfc(str(relative / (missing[1] if missing else name)))
            key = posixpath.basename(source).casefold()
            vault.files.setdefault(key, []).append(source)
            kind = kind_of(source)
            if not kind:
                continue
            if not source.endswith(".md"):
                vault.totals[kind, "files"] += 1
            elif missing:
                vault.problem("not_downloaded", kind, source)
            else:
                read(vault, kind, source, Path(current) / name)


def read(vault: Vault, kind: str, source: str, path: Path) -> None:
    try:
        if is_dataless(path):
            vault.problem("not_downloaded", kind, source)
            return
        content = path.read_bytes().decode("utf-8")
    except (OSError, UnicodeDecodeError) as error:
        vault.problem("unreadable", kind, source, type(error).__name__)
        return
    head = FRONTMATTER.match(content)
    if not head:
        vault.problem("bad_frontmatter", kind, source, "no properties")
        return
    try:
        node = yaml.compose(head[1], Loader=Properties)
        fields = build(node, head[1]) if node else {}
        if not isinstance(fields, dict):
            raise yaml.YAMLError("not a list of properties")
        comment = has_comment(head[1])
    except (yaml.YAMLError, RecursionError) as error:
        vault.problem("bad_frontmatter", kind, source, str(error))
        return
    if fields.get("type") != TYPES[kind]:
        if kind == "trips" and day_number(fields) is not None:
            kind = "days"
        else:
            hub = fields.get("type") == "moc"
            vault.problem("hub_stays" if hub else "note_stays", kind, source)
            return
    if comment:
        vault.problem("yaml_comment", kind, source)
    vault.notes.append(Note(kind, source, fields, content[head.end() :]))


def give_ids(vault: Vault) -> None:
    """An existing `sjel_id` wins. The other ID comes from the path, so it changes with a rename."""
    owners: dict[str, list[Note]] = {}
    for note in vault.notes:
        if note.kind == "days":
            continue
        given = note.fields.get("sjel_id")
        if given in (None, ""):
            note.id = str(uuid.uuid5(NAMESPACE, note.source))
            vault.totals[note.kind, "derived"] += 1
        elif isinstance(given, str) and given.strip():
            note.id = given.strip()
        else:
            vault.problem("bad_id", note.kind, note.source)
            continue
        owners.setdefault(note.id.casefold(), []).append(note)
    for notes in owners.values():
        if len(notes) > 1:
            for note in notes:
                vault.problem("duplicate_id", note.kind, note.source, note.id)


# Links


def targets(vault: Vault, source: str, link: str) -> list[str]:
    """The files that a link can mean. Obsidian picks the nearest one, this tool does not choose."""
    # A link in a table has its `|` escaped.
    path = nfc(link.split("|")[0].removesuffix("\\").split("#")[0].strip()).casefold()
    if path.startswith(("./", "../")):
        folder = posixpath.dirname(source).casefold()
        path = "/" + posixpath.normpath(posixpath.join(folder, path))
    from_root = path.startswith("/")
    path = path.lstrip("/")
    for wanted in (path.removesuffix(".md") + ".md", path):
        files = vault.files.get(posixpath.basename(wanted), [])
        found = [file for file in files if file.casefold() == wanted]
        if not found and not from_root:
            found = [
                file for file in files if ("/" + file.casefold()).endswith("/" + wanted)
            ]
        if found:
            return found
    return []


def is_lost_place(link: str, found: list[str], records: dict, hubs: set) -> bool:
    """A link to `Atlas/Places` that names no single record. A hub note and a file are no places."""
    if len(found) == 1 and found[0] in records:
        return False
    if not found:
        return kind_of(nfc(link).strip().lstrip("/")) == "places"
    return any(
        file.endswith(".md") and kind_of(file) == "places" and file not in hubs
        for file in found
    )


def strings(value) -> list[str]:
    if isinstance(value, str):
        return [value]
    if isinstance(value, dict):
        value = list(value.values())
    if isinstance(value, list):
        return [text for item in value for text in strings(item)]
    return []


def resolve_links(vault: Vault) -> None:
    records = {note.source: note for note in vault.notes if note.kind != "days"}
    hubs = {p["source"] for p in vault.problems if p["type"] == "hub_stays"}
    for note in vault.notes:
        body = CODE.sub(" ", note.text)
        parts = [
            (key, text) for key, value in note.fields.items() for text in strings(value)
        ]
        for match in OTHER_LINK.finditer(body):
            vault.problem("other_link", note.kind, note.source, match[0])
        for place, text, in_body in [
            *((key, text, False) for key, text in parts),
            ("text", body, True),
        ]:
            for match in WIKILINK.finditer(text):
                embed, link = match.groups()
                if not link.split("|")[0].split("#")[0].strip():
                    continue  # a heading of the same note
                found = targets(vault, note.source, link)
                entry = {"in": place, "text": match[0], "id": None}
                if is_lost_place(link, found, records, hubs):
                    note.lost_places.append(match[0])
                if len(found) == 1:
                    if found[0] not in records:
                        vault.totals[note.kind, "outside"] += 1
                        continue
                    entry["id"] = records[found[0]].id
                    vault.totals[note.kind, "links"] += 1
                    if in_body and not embed:
                        note.linked.append(entry["id"])
                else:
                    entry["problem"] = "ambiguous" if found else "unresolved"
                    vault.problem(
                        f"{entry['problem']}_link",
                        note.kind,
                        note.source,
                        f"{place}: {match[0]}",
                    )
                note.links.append(entry)


# Trips. The rules for days and stops match TripPlan in sjel-kit, which the apps use.


def day_number(fields: dict) -> int | None:
    value = str(fields.get("day"))
    return int(value) if re.fullmatch(r"[0-9]{1,4}", value) else None


def day_of(value) -> date | None:
    try:
        return date.fromisoformat(value[:10]) if isinstance(value, str) else None
    except ValueError:
        return None


def trip_days(vault: Vault) -> dict[str, list[dict]]:
    trips = {note.id: note for note in vault.notes if note.kind == "trips"}
    places = {note.id: note for note in vault.notes if note.kind == "places"}
    on_trip = {
        (place.id, link["id"])
        for place in places.values()
        for link in place.links
        if link["in"] == "trips"
    }
    spans = {}
    for id, trip in trips.items():
        start = day_of(trip.fields.get("date_start"))
        end = day_of(trip.fields.get("date_end"))
        if not start or not end or end < start:
            vault.problem("trip_dates", "trips", trip.source)
        spans[id] = (start, end)
    days: dict[str, list[dict]] = {id: [] for id in trips}
    for note in vault.notes:
        if note.kind != "days":
            continue
        named = {link["id"] for link in note.links if link["id"] in trips}
        if len(named) != 1:
            vault.problem("day_without_trip", "days", note.source)
            continue
        trip = named.pop()
        start, end = spans[trip]
        number = day_number(note.fields)
        when = day_of(note.fields.get("date"))
        if not when and start:
            when = start + timedelta(days=number - 1)
        if when and start and end and not start <= when <= end:
            vault.problem("day_outside_trip", "days", note.source)
        if when and any(day["date"] == when.isoformat() for day in days[trip]):
            vault.problem("day_repeated", "days", note.source)
        stops = [
            id
            for id in dict.fromkeys(note.linked)
            if (id, trip) in on_trip and places[id].fields.get("kind") != "hotel"
        ]
        vault.totals["days", "stops"] += len(stops)
        days[trip].append(
            {
                "day": number,
                "date": when.isoformat() if when else None,
                "title": note.name.partition(" - ")[2].strip() or None,
                "text": note.text,
                "stops": stops,
                "source": note.source,
                "fields": note.fields,
                "links": note.links,
            }
        )
    for planned in days.values():
        planned.sort(key=lambda day: (day["day"], day["source"]))
    return days


# Bundle


def load(root: Path) -> tuple[Vault, dict]:
    vault = Vault(root)
    scan(vault)
    vault.notes.sort(key=lambda note: note.source)
    give_ids(vault)
    resolve_links(vault)
    days = trip_days(vault)
    bundle: dict = {"schema_version": SCHEMA} | {kind: [] for kind in FOLDERS}
    for note in vault.notes:
        vault.totals[note.kind, "notes"] += 1
        vault.totals[note.kind, "values"] += len(note.fields)
        if note.kind == "days":
            continue
        record = {
            "id": note.id,
            "source": note.source,
            "name": note.name,
            "fields": note.fields,
            "text": note.text,
            "links": note.links,
        }
        if note.kind == "trips":
            title = note.fields.get("title")
            record["name"] = title if isinstance(title, str) and title else note.name
            record["days"] = days[note.id]
        bundle[note.kind].append(record)
    return vault, bundle


def only_trips(vault: Vault, bundle: dict) -> dict:
    """The trips, and the places that their stops or links use. Nothing else leaves the vault."""
    trips = bundle["trips"]
    parts = [part for trip in trips for part in (trip, *trip["days"])]
    linked = {link["id"] for part in parts for link in part["links"]}
    stops = {id for trip in trips for day in trip["days"] for id in day["stops"]}
    places = [p for p in bundle["places"] if p["id"] in linked | stops]
    in_bundle = {part["source"] for part in parts}
    for note in vault.notes:
        if note.source in in_bundle:
            for link in note.lost_places:
                vault.problem("place_missing", note.kind, note.source, link)
    for _ in stops - {place["id"] for place in places}:
        vault.problem("place_missing", "days", "")
    return bundle | {"items": [], "people": [], "places": places}


def only_kind(kind: str) -> Callable[[Vault, dict], dict]:
    """One kind alone. A link keeps its text and the ID of its target, but the target stays in the vault."""
    others = {other: [] for other in FOLDERS if other != kind}
    return lambda vault, bundle: bundle | others


def dump(value) -> str:
    return json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n"


def check_target(path: Path, vault: Path) -> Path:
    """The target with its real folder. A bundle must not reach a synced or a published folder."""
    folder = path.expanduser().parent.resolve()
    if not folder.is_dir():
        raise Refused("the folder of the output file does not exist")
    for parent in (folder, *folder.parents):
        if vault.exists() and parent.samefile(vault):
            raise Refused("the output file must not be in the vault")
        if CLOUD.exists() and parent.samefile(CLOUD):
            raise Refused("the output file must not be in iCloud")
        if (parent / ".git").exists():
            raise Refused("the output file must not be in a Git repository")
    target = folder / path.name
    if os.path.lexists(target):
        raise Refused("the output file exists already")
    return target


def write_private(target: Path, value: dict) -> None:
    """Mode 0600, complete or not at all, and never over an existing file."""
    handle, draft = tempfile.mkstemp(dir=target.parent, prefix=".records-export-")
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as file:
            file.write(dump(value))
            file.flush()
            os.fsync(file.fileno())
        os.link(draft, target)
    finally:
        os.unlink(draft)


# Compare


def read_bundle(path: Path) -> dict:
    try:
        bundle = json.loads(path.expanduser().read_text(encoding="utf-8"))
        if bundle["schema_version"] != SCHEMA:
            raise Refused("the bundle has another schema_version")
        for kind in FOLDERS:
            for record in bundle[kind]:
                _ = record["id"], record["source"], record["text"], {**record["fields"]}
        return bundle
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise Refused(f"the bundle is not readable ({type(error).__name__})") from None


def parts(record: dict) -> dict[str, str]:
    """Each part as JSON text, so that 1, 1.0 and true differ."""
    fields = {f"fields.{key}": dump(value) for key, value in record["fields"].items()}
    return fields | {k: dump(value) for k, value in record.items() if k != "fields"}


def differences(old: dict, new: dict) -> list[dict]:
    found = []
    for kind in FOLDERS:
        before = {record["id"]: record for record in old[kind]}
        after = {record["id"]: record for record in new[kind]}
        gone = [before[id] for id in sorted(before.keys() - after.keys())]
        for id in sorted(after.keys() - before.keys()):
            record = after[id]
            # Without a `sjel_id`, a renamed note has a new ID and the same content.
            same = (record["fields"], record["text"])
            twins = [old for old in gone if (old["fields"], old["text"]) == same]
            change = {"kind": kind, "source": record["source"], "change": "added"}
            if len(twins) == 1:
                gone.remove(twins[0])
                change |= {"change": "renamed", "before": twins[0]["source"]}
            found.append(change)
        for record in gone:
            found.append(
                {"kind": kind, "source": record["source"], "change": "removed"}
            )
        for id in sorted(before.keys() & after.keys()):
            a, b = parts(before[id]), parts(after[id])
            changed = sorted(k for k in a.keys() | b.keys() if a.get(k) != b.get(k))
            if changed:
                change = {"kind": kind, "source": after[id]["source"]}
                found.append(change | {"change": "changed", "parts": changed})
    return found


# Output: totals only


def show(vault: Vault) -> None:
    for kind in (*FOLDERS, "days"):
        labels = {
            "notes": "notes",
            "values": "values",
            "links": "links with an ID",
            "outside": "links to other files",
        }
        if kind == "days":
            labels |= {"stops": "stops"}
        else:
            labels |= {"derived": "IDs from the path", "files": "files stay"}
        counts = (f"{vault.totals[kind, key]} {name}" for key, name in labels.items())
        print(f"{kind}: {', '.join(counts)}")
    counts = Counter((p["type"], p["kind"]) for p in vault.problems)
    for (type, kind), count in sorted(counts.items()):
        level = "error" if type in ERRORS else "warning"
        print(f"{level} {type}, {kind}: {count} ({(ERRORS | WARNINGS)[type]})")
    print(f"{vault.errors} errors, {len(vault.problems) - vault.errors} warnings")


def may_be_place(link: dict) -> bool:
    """An unresolved link that could name a place without a note. An embed, a file, another folder or a person cannot."""
    if link.get("problem") != "unresolved" or link["text"].startswith("!"):
        return False
    path = link["text"].strip("[]").split("|")[0].split("#")[0].rstrip("\\").strip()
    is_file = re.search(r"\.[A-Za-z][A-Za-z0-9]{1,4}$", path.removesuffix(".md"))
    return (
        link["in"] not in ("people", "categories") and "/" not in path and not is_file
    )


def show_trips(vault: Vault, bundle: dict) -> None:
    """What the filter keeps. A place that names a trip, but that no trip uses, stays in the vault."""
    trips = {trip["id"] for trip in bundle["trips"]}
    used = {place["id"] for place in bundle["places"]}
    left = sum(
        note.kind == "places"
        and note.id not in used
        and any(link["in"] == "trips" and link["id"] in trips for link in note.links)
        for note in vault.notes
    )
    days = [day for trip in bundle["trips"] for day in trip["days"]]
    print(
        f"bundle: {len(trips)} trips, {len(days)} days, "
        f"{sum(len(day['stops']) for day in days)} stops, {len(used)} places, 0 items, 0 people"
    )
    print(f"not in the bundle: {left} places that name a trip, but that no trip uses")
    links = [link for part in (*bundle["trips"], *days) for link in part["links"]]
    unresolved = sum(link.get("problem") == "unresolved" for link in links)
    places = sum(may_be_place(link) for link in links)
    print(
        f"could an unresolved link be a missing place: {'yes' if places else 'no'}, "
        f"{places} of {unresolved}"
    )


def show_sizes(vault: Vault, bundle: dict) -> None:
    print("bundle: " + ", ".join(f"{len(bundle[kind])} {kind}" for kind in FOLDERS))


# What `--only` keeps, and what it prints about the result.
ONLY = {"trips": (only_trips, show_trips)} | {
    kind: (only_kind(kind), show_sizes) for kind in ("items", "places", "people")
}


def run(arguments: argparse.Namespace) -> int:
    root = Path(os.environ.get("SJEL_VAULT") or VAULT).expanduser().resolve()
    details = arguments.details and check_target(arguments.details, root)
    out = arguments.action == "export" and check_target(arguments.out, root)
    if details and details == out:
        raise Refused("--out and --details must be two files")
    old = read_bundle(arguments.file) if arguments.action == "compare" else None
    forbid_downloads()
    vault, bundle = load(root)
    if arguments.only:
        bundle = ONLY[arguments.only][0](vault, bundle)
    if not vault.notes and not vault.errors:
        raise Refused("the vault has no notes in the four folders")
    show(vault)
    if arguments.only:
        ONLY[arguments.only][1](vault, bundle)
    changes = differences(old, bundle) if old and not vault.errors else []
    if old and not vault.errors:
        counts = Counter((change["kind"], change["change"]) for change in changes)
        for (kind, change), count in sorted(counts.items()):
            print(f"{kind}: {count} {change}")
        print(f"{len(changes)} differences")
    if details:
        write_private(details, {"problems": vault.problems, "changes": changes})
        print("Details written. The file names people: delete it after the review.")
    if vault.errors:
        if arguments.action != "preview":
            print(f"No {arguments.action}: correct the errors first.")
        return 1
    if out:
        write_private(out, bundle | {"generated": datetime.now(UTC).isoformat()})
        print("Bundle written. It holds private facts: delete it after the import.")
    return int(bool(changes))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    commands = {
        "preview": "count the records and the problems, write nothing",
        "export": "write the bundle to a new private file",
        "compare": "count what changed in the vault since a bundle",
    }
    for name, text in commands.items():
        command = actions.add_parser(name, help=text, description=text)
        command.add_argument(
            "--details",
            type=Path,
            help="new private file for the names behind the totals",
        )
        command.add_argument(
            "--only",
            choices=ONLY,
            help="only one kind. The trips come with the places that they use",
        )
        if name == "export":
            command.add_argument("--out", type=Path, required=True)
        if name == "compare":
            command.add_argument("file", type=Path)
    arguments = parser.parse_args()
    try:
        return run(arguments)
    except Refused as error:
        print(f"records-export: {error}", file=sys.stderr)
    except Exception as error:
        # A traceback can hold the name of a person's note.
        print(f"records-export: failed ({type(error).__name__})", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
