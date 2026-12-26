#!/usr/bin/env python3
"""Import Google Saved places into Sjel and match Timeline visits locally."""

from __future__ import annotations

import argparse
import csv
import filecmp
import io
import json
import math
import os
import re
import shutil
import sys
import time
import urllib.error
import urllib.parse
import uuid
import urllib.request
from dataclasses import dataclass, field
from datetime import date, datetime
from pathlib import Path
from typing import Callable, Iterable, Sequence

APP_FILE = Path.home() / ".config/sjel/web-url"
PLACES = "/api/records/places"
DEFAULT_STATE_DIR = Path.home() / ".local" / "state" / "sjel" / "travel"
NOMINATIM_URL = "https://nominatim.openstreetmap.org/search"
# Nominatim's usage policy asks for an identifying User-Agent. The tool name is enough.
USER_AGENT = "sjel-travel/0.1"
NOMINATIM_INTERVAL_SECONDS = 1.1
DEFAULT_RADIUS_M = 100.0


class TravelError(RuntimeError):
    """User-facing CLI error."""


# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------


def resolve_state_dir(override: str | Path | None = None) -> Path:
    if override is not None:
        return Path(override).expanduser()
    value = os.environ.get("SJEL_TRAVEL_STATE_DIR")
    return Path(value).expanduser() if value else DEFAULT_STATE_DIR


# ---------------------------------------------------------------------------
# Sjel records
# ---------------------------------------------------------------------------


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def app_url(given: str | None) -> str:
    parsed = urllib.parse.urlsplit(given or APP_FILE.read_text().strip())
    local = parsed.scheme == "http" and parsed.hostname in ("localhost", "127.0.0.1")
    if (
        not parsed.hostname
        or parsed.username is not None
        or not (parsed.scheme == "https" or local)
    ):
        raise TravelError("Use the HTTPS address of Sjel or HTTP on localhost.")
    return f"{parsed.scheme}://{parsed.netloc}"


def request(app: str, path: str, method: str = "GET", body: dict | None = None) -> dict:
    req = urllib.request.Request(
        app + path,
        method=method,
        headers={"X-Sjel": "1", "Content-Type": "application/json"},
        data=json.dumps(body).encode() if body is not None else None,
    )
    try:
        with urllib.request.build_opener(NoRedirect).open(req, timeout=30) as reply:
            result = json.load(reply)
    except urllib.error.HTTPError as error:
        error.close()
        if error.code == 409:
            raise TravelError(
                "The record changed or is read-only. Check a fresh dry run."
            ) from None
        raise TravelError(
            f"Sjel returned HTTP {error.code}. Check the app and run again without --write."
        ) from None
    if not isinstance(result, dict):
        raise TravelError("Unexpected response from Sjel.")
    return result


@dataclass
class Place:
    id: str
    name: str
    revision: str
    fields: dict

    @property
    def point(self) -> tuple[float, float] | None:
        return parse_point(self.fields.get("coordinates"))

    @property
    def cid(self) -> str:
        return str(
            self.fields.get("google_cid")
            or google_cid(str(self.fields.get("google_url", "")))
        )

    def update(self, app: str, values: dict) -> None:
        path = PLACES + "/" + urllib.parse.quote(self.id, safe="")
        request(app, path, "PATCH", {"revision": self.revision, "values": values})


def load_places(app: str, ids: set[str] | None = None) -> list[Place]:
    data = request(app, PLACES)
    if (
        data.get("schema") != 1
        or data.get("kind") != "places"
        or data.get("editable") is not True
    ):
        raise TravelError(
            "Expected app-owned places in format 1. Check the Sjel release and ownership."
        )
    places = []
    for row in data["records"]:
        if ids is None or row["id"] in ids:
            places.append(Place(row["id"], row["name"], row["revision"], row["fields"]))
    return places


def load_trip(app: str, trip_id: str | None) -> dict | None:
    if trip_id is None:
        return None
    if not re.fullmatch(r"[a-zA-Z0-9_-]+", trip_id):
        raise TravelError("Give the trip ID from the Sjel address, not a note path.")
    trip = request(app, "/api/trips/" + trip_id)
    if (
        trip.get("id") != trip_id
        or trip["plan"].get("format") != 1
        or trip.get("home") != "app"
    ):
        raise TravelError("Expected an app-owned trip in format 1.")
    return trip


def normalise(title: str) -> str:
    return re.sub(r"[^\w]+", " ", title.casefold()).strip()


# ---------------------------------------------------------------------------
# Coordinates
# ---------------------------------------------------------------------------


def parse_point(value: object) -> tuple[float, float] | None:
    """Accept `[lat, lon]`, `"lat, lon"`, `"lat°, lon°"` and `"geo:lat,lon"`."""
    if isinstance(value, list):
        parts = value
    elif isinstance(value, str):
        parts = value.removeprefix("geo:").replace("°", "").split(",")
    else:
        return None
    if len(parts) != 2:
        return None
    try:
        lat, lon = float(str(parts[0]).strip()), float(str(parts[1]).strip())
    except ValueError:
        return None
    if not (
        math.isfinite(lat) and math.isfinite(lon) and abs(lat) <= 90 and abs(lon) <= 180
    ):
        return None
    return lat, lon


def distance_m(a: tuple[float, float], b: tuple[float, float]) -> float:
    lat1, lon1, lat2, lon2 = map(math.radians, (*a, *b))
    h = (
        math.sin((lat2 - lat1) / 2) ** 2
        + math.cos(lat1) * math.cos(lat2) * math.sin((lon2 - lon1) / 2) ** 2
    )
    return 2 * 6_371_000 * math.asin(math.sqrt(h))


# ---------------------------------------------------------------------------
# saved-import
# ---------------------------------------------------------------------------

CID_FROM_DATA = re.compile(r"0x[0-9a-f]+:0x([0-9a-f]+)", re.I)
CID_FROM_QUERY = re.compile(r"[?&]cid=(\d+)")


def google_cid(url: str) -> str:
    """The CID is the second hex number in `…!1s0x…:0x…` or the `cid=` query value."""
    if m := CID_FROM_QUERY.search(url):
        return m.group(1)
    if m := CID_FROM_DATA.search(urllib.parse.unquote(url)):
        return str(int(m.group(1), 16))
    return ""


@dataclass
class SavedRow:
    title: str
    note: str
    url: str
    tags: str = ""
    comment: str = ""

    @property
    def cid(self) -> str:
        return google_cid(self.url)


def read_saved_csv(text: str) -> list[SavedRow]:
    """Find the header row (Title … URL), then read the rows below it."""
    lines = text.lstrip("﻿").splitlines()
    for start, line in enumerate(lines):  # noqa: B007 -- `start` is read after the loop
        header = [h.strip().casefold() for h in next(csv.reader([line]), [])]
        if "title" in header and "url" in header:
            break
    else:
        raise TravelError("No header with Title and URL; is this a Takeout Saved CSV?")
    rows = []
    for raw in csv.DictReader(io.StringIO("\n".join(lines[start:]))):
        row = {k.strip().casefold(): (v or "").strip() for k, v in raw.items() if k}
        if not row.get("title") and not row.get("url"):
            continue
        rows.append(
            SavedRow(
                row.get("title", ""),
                row.get("note", ""),
                row.get("url", ""),
                row.get("tags", ""),
                row.get("comment", ""),
            )
        )
    return rows


@dataclass
class ImportPlan:
    create: list[SavedRow] = field(default_factory=list)
    link: list[tuple[SavedRow, Place]] = field(default_factory=list)
    unchanged: list[tuple[SavedRow, Place]] = field(default_factory=list)
    gone: list[Place] = field(default_factory=list)


def plan_import(
    rows: Sequence[SavedRow], places: Sequence[Place], linked: set[str] | None
) -> ImportPlan:
    by_cid: dict[str, list[Place]] = {}
    by_name: dict[str, list[Place]] = {}
    for place in places:
        if place.cid:
            by_cid.setdefault(place.cid, []).append(place)
        by_name.setdefault(normalise(place.name), []).append(place)
    plan = ImportPlan()
    seen: dict[str, str] = {}
    added: dict[str, str] = {}
    cids: set[str] = set()

    # Match the record editor's limits (UTF-16 code units) before the first write.
    def size(value: str) -> int:
        return len(value.encode("utf-16-le")) // 2

    for number, row in enumerate(rows, 1):
        if size(row.title) > 200 or any(c in row.title for c in "[]|#^\r\n"):
            raise TravelError(
                f"Saved row {number}: use a name of at most 200 characters without [ ] | # ^ or line breaks."
            )
        if row.url and (
            size(row.url) > 500
            or not row.url.startswith("https://")
            or not urllib.parse.urlsplit(row.url).hostname
        ):
            raise TravelError(
                f"Saved row {number}: use an HTTPS address of at most 500 characters."
            )
        if size(row.note) > 4000 or size(row.comment) > 200_000:
            raise TravelError(f"Saved row {number}: shorten the note or comment.")
        key = normalise(row.title)
        if not key:
            raise TravelError(f"Give Saved row {number} a name before importing.")
        matches = by_cid.get(row.cid) or by_name.get(key, [])
        if len(matches) > 1:
            raise TravelError(
                "More than one place matches a Saved row. Check the names and CIDs."
            )
        if not matches:
            if row.cid and row.cid in cids:
                continue
            if key in added and row.cid != added[key]:
                raise TravelError(
                    "Different Saved places have the same name. Rename one before importing."
                )
            if key not in added:
                plan.create.append(row)
                added[key] = row.cid
                cids.add(row.cid)
            continue
        place = matches[0]
        if row.cid and place.cid and row.cid != place.cid:
            raise TravelError(
                "A matching name has a different CID. Check the place before importing."
            )
        if place.id in seen:
            if row.cid != seen[place.id]:
                raise TravelError(
                    "Two different Saved entries match one existing place."
                )
            continue
        seen[place.id] = row.cid
        if linked is not None and place.id not in linked:
            plan.link.append((row, place))
        else:
            plan.unchanged.append((row, place))
    if linked is not None:
        plan.gone = [p for p in places if p.id in linked and p.cid and p.id not in seen]
    return plan


def apply_import(plan: ImportPlan, app: str, trip_id: str | None, city: str) -> None:
    def values(row: SavedRow, existing: dict) -> dict:
        source = {
            "google_cid": row.cid,
            "google_url": row.url,
            "save_for_trip": trip_id,
        }
        return {k: v for k, v in source.items() if v and not existing.get(k)}

    for row in plan.create:
        fields = values(row, {})
        if city:
            fields["city"] = city
        if row.note:
            fields["summary"] = row.note
        request(
            app,
            PLACES,
            "POST",
            {
                "id": str(uuid.uuid4()),
                "name": row.title,
                "values": fields,
                "text": row.comment,
            },
        )
    for row, place in plan.link:
        place.update(app, values(row, place.fields))


def cmd_saved_import(args: argparse.Namespace, out=sys.stdout) -> int:
    app = app_url(args.app)
    trip = load_trip(app, args.trip)
    rows = read_saved_csv(Path(args.csv).read_text(encoding="utf-8-sig"))
    plan = plan_import(rows, load_places(app), set(trip["places"]) if trip else None)
    goal = f" for {trip['plan']['title']}" if trip else ""
    print(f"{len(rows)} rows in {Path(args.csv).name}{goal}", file=out)
    for row in plan.create:
        print(
            f"  create  {row.title}" + ("" if row.cid else "  (no CID in URL)"),
            file=out,
        )
    for _, note in plan.link:
        print(f"  link    {note.name}", file=out)
    for _, note in plan.unchanged:
        print(f"  ok      {note.name}", file=out)
    for note in plan.gone:
        print(
            f"  gone    {note.name}  (on the trip, no longer in this list; not changed)",
            file=out,
        )
    if not args.write:
        print("Dry run. Add --write to apply.", file=out)
        return 0
    apply_import(plan, app, args.trip, args.city or "")
    print(f"Wrote {len(plan.create) + len(plan.link)} places.", file=out)
    return 0


# ---------------------------------------------------------------------------
# geocode
# ---------------------------------------------------------------------------

Fetch = Callable[[str], list[dict]]


def nominatim_fetch(cache_path: Path) -> Fetch:
    """Fetch with a disk cache and the policy's rate limit of at most one request per second."""
    cache: dict[str, list[dict]] = (
        json.loads(cache_path.read_text()) if cache_path.is_file() else {}
    )
    last = [0.0]

    def fetch(query: str) -> list[dict]:
        if query in cache:
            return cache[query]
        wait = NOMINATIM_INTERVAL_SECONDS - (time.monotonic() - last[0])
        if wait > 0:
            time.sleep(wait)
        url = (
            NOMINATIM_URL
            + "?"
            + urllib.parse.urlencode({"q": query, "format": "jsonv2", "limit": 3})
        )
        request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        with urllib.request.urlopen(request, timeout=20) as response:
            result = json.load(response)
        last[0] = time.monotonic()
        cache[query] = result
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        cache_path.write_text(json.dumps(cache, ensure_ascii=False, indent=1))
        return result

    return fetch


@dataclass
class Candidate:
    name: str
    point: tuple[float, float]
    osm: str

    @classmethod
    def from_nominatim(cls, item: dict) -> "Candidate | None":
        point = parse_point([item.get("lat", ""), item.get("lon", "")])
        if point is None:
            return None
        osm = f"https://www.openstreetmap.org/{item.get('osm_type', '')}/{item.get('osm_id', '')}"
        return cls(str(item.get("display_name", "")), point, osm)


def candidates(fetch: Fetch, query: str) -> list[Candidate]:
    return [c for item in fetch(query) if (c := Candidate.from_nominatim(item))]


def cmd_geocode(
    args: argparse.Namespace,
    fetch: Fetch | None = None,
    ask: Callable[[str], str] = input,
    out=sys.stdout,
) -> int:
    app = app_url(args.app)
    trip = load_trip(app, args.trip)
    fetch = fetch or nominatim_fetch(
        resolve_state_dir(args.state_dir) / "nominatim-cache.json"
    )
    places = load_places(app, set(trip["places"]) if trip else None)
    todo = [p for p in places if p.fields.get("coordinates") in (None, "", [])]
    print(
        f"{len(todo)} {'trip ' if trip else ''}places without coordinates. Data © OpenStreetMap contributors, ODbL.",
        file=out,
    )
    centre = next(iter(candidates(fetch, args.near)), None) if args.near else None
    written = 0
    for note in todo:
        city = str(note.fields.get("city", "")) or args.near or ""
        found = candidates(fetch, f"{note.name}, {city}" if city else note.name)
        print(f"\n{note.name}", file=out)
        if not found:
            print("  no match; set coordinates by hand", file=out)
            continue
        for i, c in enumerate(found, 1):
            km = (
                f"{distance_m(centre.point, c.point) / 1000:.1f} km from {args.near}"
                if centre
                else ""
            )
            print(
                f"  {i}. {c.name}  ({c.point[0]:.5f}, {c.point[1]:.5f})  {km}", file=out
            )
        if not args.write:
            continue
        choice = ask("  Pick 1–3, or Enter to skip: ").strip()
        if not choice.isdigit() or not 1 <= int(choice) <= len(found):
            continue
        pick = found[int(choice) - 1]
        lat, lon = pick.point
        note.update(app, {"coordinates": f"{lat:.5f}, {lon:.5f}", "osm_url": pick.osm})
        written += 1
    print(
        f"\nWrote coordinates to {written} places."
        if args.write
        else "\nDry run. Add --write to pick and save.",
        file=out,
    )
    return 0


# ---------------------------------------------------------------------------
# timeline-visits
# ---------------------------------------------------------------------------


@dataclass
class Visit:
    start: datetime
    end: datetime
    point: tuple[float, float]
    place_id: str
    semantic_type: str


def _visit(start: str, end: str, candidate: dict) -> Visit | None:
    location = candidate.get("placeLocation")
    if isinstance(location, dict):
        location = location.get("latLng")
    point = parse_point(location)
    try:
        begin, finish = datetime.fromisoformat(start), datetime.fromisoformat(end)
    except (TypeError, ValueError):
        return None
    if point is None:
        return None
    return Visit(
        begin,
        finish,
        point,
        str(candidate.get("placeId") or candidate.get("placeID") or ""),
        str(candidate.get("semanticType", "")),
    )


def read_timeline(data: object) -> list[Visit]:
    """Read visits from the phone export. Android uses `semanticSegments` with `lat°, lon°`.
    iOS uses a top-level list with `geo:lat,lon`. Both carry `startTime` and `endTime`."""
    segments = data.get("semanticSegments", []) if isinstance(data, dict) else data
    if not isinstance(segments, list):
        raise TravelError("No semanticSegments or visit list in this file")
    visits = []
    for segment in segments:
        if not isinstance(segment, dict) or not isinstance(segment.get("visit"), dict):
            continue
        candidate = segment["visit"].get("topCandidate")
        if isinstance(candidate, dict) and (
            visit := _visit(segment.get("startTime"), segment.get("endTime"), candidate)
        ):
            visits.append(visit)
    return sorted(visits, key=lambda v: v.start)


def in_trip(visit: Visit, start: date, end: date) -> bool:
    # The timestamps carry the local offset at recording time, so their date is the local date.
    return visit.start.date() <= end and visit.end.date() >= start


def match_visits(
    visits: Iterable[Visit], places: Sequence[Place], radius_m: float
) -> list[tuple[Visit, Place | None]]:
    located = [(n, n.point) for n in places if n.point]
    matched = []
    for visit in visits:
        best = min(
            ((distance_m(visit.point, p), n) for n, p in located),
            default=None,
            key=lambda t: t[0],
        )
        matched.append((visit, best[1] if best and best[0] <= radius_m else None))
    return matched


def visits_csv(matched: Sequence[tuple[Visit, Place | None]]) -> str:
    """Matched visits only: no raw coordinates."""
    buffer = io.StringIO()
    writer = csv.writer(buffer, lineterminator="\n")
    writer.writerow(["start", "end", "place_id", "google_place_id"])
    for visit, note in matched:
        if note is None:
            continue
        writer.writerow(
            [
                visit.start.isoformat(timespec="minutes"),
                visit.end.isoformat(timespec="minutes"),
                note.id,
                visit.place_id,
            ]
        )
    return buffer.getvalue()


def cmd_timeline_visits(args: argparse.Namespace, out=sys.stdout) -> int:
    app = app_url(args.app)
    trip = load_trip(app, args.trip)
    if trip:
        plan = trip["plan"]
        if not plan["start"] or not plan["end"]:
            raise TravelError("Set the trip dates in Sjel first.")
        start, end = date.fromisoformat(plan["start"]), date.fromisoformat(plan["end"])
    elif args.first and args.last and args.first <= args.last:
        start, end = args.first, args.last
    else:
        raise TravelError(
            "Give the days with --from and --to, or a trip ID with --trip."
        )
    source = Path(args.export)
    visits = [
        v
        for v in read_timeline(json.loads(source.read_text(encoding="utf-8")))
        if in_trip(v, start, end)
    ]
    places = load_places(app, set(trip["places"]) if trip else None)
    matched = match_visits(visits, places, args.radius)
    hits = [(v, n) for v, n in matched if n]
    print(
        f"{len(visits)} visits from {start} to {end}; {len(hits)} within {args.radius:.0f} m of a {'trip ' if trip else ''}place.",
        file=out,
    )
    for visit, note in hits:
        print(f"  {visit.start:%a %d %b %H:%M}  {note.name}", file=out)
    name = args.trip or f"{start}_{end}"
    archive = resolve_state_dir(args.state_dir) / "timeline" / name
    target = archive / "visits.csv"
    if not args.write:
        print(
            f"Dry run. --write saves {target} and copies the export to {archive}.",
            file=out,
        )
        return 0
    archive.mkdir(parents=True, exist_ok=True)
    os.chmod(archive, 0o700)
    copy = archive / source.name
    if copy == target:
        raise TravelError("Rename the raw export before archiving it.")
    if copy.exists():
        if not filecmp.cmp(source, copy, shallow=False):
            raise TravelError(
                "A different export has that name. Rename the new file first."
            )
    else:
        shutil.copy2(source, copy)
    target.write_text(visits_csv(matched), encoding="utf-8")
    print(f"Wrote {target}. Raw export: {copy}", file=out)
    return 0


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="travel", description=__doc__.splitlines()[0])
    parser.add_argument("--app", help="Sjel address (default: ~/.config/sjel/web-url)")
    parser.add_argument(
        "--state-dir", help="Private state (default: ~/.local/state/sjel/travel)"
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser(
        "saved-import", help="Create or link places in Sjel from one Takeout Saved CSV"
    )
    p.add_argument("csv")
    p.add_argument(
        "--trip",
        help="Trip ID from the Sjel address. Save places without scheduling stops.",
    )
    p.add_argument("--city", help="City for new places")
    p.add_argument(
        "--write", action="store_true", help="Apply the plan (default: dry run)"
    )
    p.set_defaults(run=cmd_saved_import)

    p = sub.add_parser("geocode", help="Pick coordinates for places from OpenStreetMap")
    p.add_argument("--trip", help="Only places saved for this trip ID")
    p.add_argument(
        "--near", help="City added to each search; also the centre for distances"
    )
    p.add_argument(
        "--write",
        action="store_true",
        help="Ask for a pick and save it (default: list only)",
    )
    p.set_defaults(run=cmd_geocode)

    p = sub.add_parser(
        "timeline-visits", help="Record Timeline visits that match places"
    )
    p.add_argument(
        "export", help="Timeline JSON exported from Google Maps on the phone"
    )
    p.add_argument("--trip", help="Trip ID for the dates and places")
    p.add_argument(
        "--from", dest="first", type=date.fromisoformat, help="First day, YYYY-MM-DD"
    )
    p.add_argument(
        "--to", dest="last", type=date.fromisoformat, help="Last day, YYYY-MM-DD"
    )
    p.add_argument(
        "--radius", type=float, default=DEFAULT_RADIUS_M, help="Match radius in metres"
    )
    p.add_argument(
        "--write", action="store_true", help="Write visits.csv and archive the export"
    )
    p.set_defaults(run=cmd_timeline_visits)
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return args.run(args)
    except (KeyError, TypeError, AttributeError):
        print(
            "travel: Unexpected record format. Check the Sjel release.", file=sys.stderr
        )
        return 1
    except (TravelError, OSError, ValueError) as error:
        print(f"travel: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
