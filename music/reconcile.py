"""Compare a Spotify playlist with Music without changing either library."""

import csv
import json
import math
import re
import subprocess
import unicodedata
from collections import Counter, defaultdict
from pathlib import Path
from urllib.parse import urlsplit

# Comparison guard, not evidence that two recordings with close durations are identical.
DURATION_TOLERANCE_SECONDS = 3
TRACK_ID = r"[A-Za-z0-9]{22}"
STATUSES = ("reuse", "needs_source", "review_edition", "skip")
# Tracks in playlists in this Music folder are DJ sets or set cuts. A set is independent of the
# individual songs: a set cut is never a candidate for a Spotify song, even with the same title.
SET_FOLDER = "DJ Sets"
STATE_DIR = Path.home() / "Library/Application Support/Sjel/Music"
LEGACY_STATE_DIR = Path.home() / "Library/Application Support/smiverk-music"


def state_dir():
    """Private music state: queue, Spotify history journal, imports. Moves the pre-rename folder once."""
    if LEGACY_STATE_DIR.is_dir() and not STATE_DIR.exists():
        STATE_DIR.parent.mkdir(parents=True, exist_ok=True)
        LEGACY_STATE_DIR.rename(STATE_DIR)
    return STATE_DIR


def is_set_folder(folder):
    """True for the set folder and any folder inside it. `folder` is a path such as "DJ Sets/Techno"."""
    return folder == SET_FOLDER or folder.startswith(SET_FOLDER + "/")


MUSIC_SNAPSHOT = r"""const M = Application("Music");
if (!M.running()) throw new Error("Open Music before reconciling");
const lib = M.libraryPlaylists[0];
const total = lib.tracks.length;
const ft = lib.fileTracks;
const trackColumns = [ft.persistentID(), ft.name(), ft.artist(), ft.album(), ft.duration()];
const paths = ft.location().map(loc => loc ? loc.toString() : "");
const ups = M.userPlaylists;
const allPlaylists = ups();
const listNames = ups.name();
const listIDs = ups.persistentID();
if (allPlaylists.length !== listNames.length || allPlaylists.length !== listIDs.length) {
  throw new Error("Music playlists changed during the scan");
}
// Cache each folder playlist's full path so parent() is walked once per folder, not per playlist.
const folderPaths = {};
const resolveFolder = (folder) => {
  const fid = folder.persistentID();
  if (Object.prototype.hasOwnProperty.call(folderPaths, fid)) return folderPaths[fid];
  folderPaths[fid] = "";
  const name = folder.name();
  let prefix = "";
  try {
    const up = folder.parent();
    if (up) prefix = resolveFolder(up);
  } catch (e) {}
  const full = prefix ? prefix + "/" + name : name;
  folderPaths[fid] = full;
  return full;
};
const playlistRows = [];
for (let i = 0; i < allPlaylists.length; i++) {
  const listName = listNames[i];
  if (listName === "Music") continue;
  const p = allPlaylists[i];
  let folderName = "";
  try {
    const parent = p.parent();
    if (parent) folderName = resolveFolder(parent);
  } catch (e) {}
  let trackIDs = [];
  try { trackIDs = p.tracks.persistentID() || []; } catch (e) {}
  playlistRows.push([listName, listIDs[i], trackIDs, folderName]);
}
JSON.stringify([total, trackColumns, paths, playlistRows]);"""


def spotify_uri(value):
    value = value.strip()
    if match := re.fullmatch(rf"spotify:track:({TRACK_ID})", value):
        return f"spotify:track:{match[1]}"
    if value.startswith("https://"):
        url = urlsplit(value)
        if url.netloc == "open.spotify.com" and (
            match := re.fullmatch(rf"/track/({TRACK_ID})/?", url.path)
        ):
            return f"spotify:track:{match[1]}"
    return None


def read_plan(path, playlist=None):
    with Path(path).expanduser().open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream)
        required = {"playlist", "position", "title", "spotify_uri"}
        if not required <= set(reader.fieldnames or ()):
            raise ValueError(
                "expected a Spotify CSV with playlist, position, title and spotify_uri columns"
            )
        rows = [(reader.line_num, row) for row in reader]
    names = {row["playlist"] for _, row in rows}
    if playlist is None:
        if len(names) != 1:
            raise ValueError("select one source playlist with --playlist")
        playlist = next(iter(names))
    if playlist not in names:
        raise ValueError(f"playlist not found in source CSV: {playlist!r}")

    def field(row, key):
        return (row.get(key) or "").strip()

    positions = {}
    for line, row in rows:
        if row["playlist"] != playlist:
            continue
        try:
            position = int(field(row, "position"))
            if position < 1 or position in positions:
                raise ValueError(
                    "positions must be positive and unique within a playlist"
                )
            value = field(row, "duration_ms")
            duration = float(value) / 1000 if value else None
            if duration is not None and (not math.isfinite(duration) or duration <= 0):
                raise ValueError("duration_ms must be positive and finite")
        except ValueError as error:
            raise ValueError(f"{path}:{line}: {error}") from error
        raw_uri = field(row, "spotify_uri")
        positions[position] = {
            "position": position,
            "spotify_uri": spotify_uri(raw_uri) or raw_uri,
            "type": field(row, "type"),
            "title": field(row, "title"),
            "artist": field(row, "artist") or field(row, "artist_or_show"),
            "album": field(row, "album"),
            "duration_seconds": duration,
        }
    return playlist, [positions[pos] for pos in sorted(positions)]


def read_ledgers(paths):
    """Read verified local paths or reports that contain a live Music identity, not staged files."""
    links = defaultdict(set)
    for path in paths:
        data = json.loads(Path(path).expanduser().read_text(encoding="utf-8"))
        if isinstance(data, dict):
            rows = [(uri, None, media_path) for uri, media_path in data.items()]
        elif isinstance(data, list):
            if not all(
                isinstance(row, dict) and isinstance(row.get("live", {}), dict)
                for row in data
            ):
                raise ValueError(f"{path}: expected verified Music track records")
            rows = [
                (
                    row.get("spotify_uri") or row.get("spotify"),
                    row.get("persistent_id") or row.get("live", {}).get("pid"),
                    row.get("media_path") or row.get("live", {}).get("path"),
                )
                for row in data
            ]
        else:
            raise ValueError(f"{path}: expected a verified Music JSON ledger")
        for source, pid, media_path in rows:
            uri = spotify_uri(source) if isinstance(source, str) else None
            if not uri or (pid is not None and not isinstance(pid, str)):
                raise ValueError(f"{path}: invalid Spotify URI or Music persistent ID")
            if media_path is not None and not (
                isinstance(media_path, str) and Path(media_path).is_absolute()
            ):
                raise ValueError(f"{path}: Music media paths must be absolute")
            if not pid and not media_path:
                raise ValueError(
                    f"{path}: {uri} has no verified Music ID or media path"
                )
            links[uri].add((pid.upper() if pid else None, media_path))
    return links


def music_event(script, *, jxa=False):
    try:
        done = subprocess.run(
            [
                "interceptor",
                "macos",
                "intent",
                "dispatch",
                "--bundle",
                "com.apple.Music",
                "--jxa" if jxa else "--script",
                script,
            ],
            capture_output=True,
            text=True,
            timeout=25,
        )
    except FileNotFoundError as error:
        raise ValueError("local Music access requires the interceptor CLI") from error
    except subprocess.TimeoutExpired as error:
        raise ValueError(
            "Music did not respond; check live state before retrying"
        ) from error
    if done.returncode:
        reason = done.stderr.partition("--- script ---")[0].strip()
        raise ValueError(f"Music request failed: {reason or done.returncode}")
    try:
        result = json.loads(done.stdout)["result"]
        return json.loads(result) if jxa else result
    except (ValueError, TypeError, KeyError) as error:
        raise ValueError("could not decode Music's response") from error


def snapshot_music():
    try:
        done = subprocess.run(
            ["osascript", "-l", "JavaScript", "-e", MUSIC_SNAPSHOT],
            capture_output=True,
            text=True,
            timeout=30,
        )
    except FileNotFoundError as error:
        raise ValueError("local Music access requires macOS osascript") from error
    except subprocess.TimeoutExpired as error:
        raise ValueError(
            "Music did not respond; check live state before retrying"
        ) from error
    if done.returncode:
        reason = done.stderr.strip()
        raise ValueError(f"Music request failed: {reason or done.returncode}")
    try:
        result = json.loads(done.stdout)
        total, columns, paths, playlists = result
        keys = ("persistent_id", "title", "artist", "album", "duration_seconds", "path")
        tracks = [
            dict(zip(keys, track, strict=True))
            for track in zip(*columns, paths, strict=True)
        ]
        lists = [
            dict(
                zip(("name", "persistent_id", "order", "folder"), playlist, strict=True)
            )
            for playlist in playlists
        ]
        if total < len(tracks) or len({t["persistent_id"] for t in tracks}) != len(
            tracks
        ):
            raise ValueError("track counts or IDs are inconsistent")
    except (ValueError, TypeError, KeyError) as error:
        raise ValueError(
            "inconsistent Music snapshot; try again with Music idle"
        ) from error
    return {"total": total, "tracks": tracks, "playlists": lists}


def normalize(text):
    text = unicodedata.normalize("NFKD", (text or "").casefold())
    text = "".join(c for c in text if not unicodedata.combining(c))
    return " ".join(re.findall(r"[^\W_]+", text))


EDITION = re.compile(
    r"\b(?:edit|mix|remaster(?:ed)?|version|live|acoustic|remix|bootleg|extended|original)\b",
    re.I,
)


def base_title(title):
    # Only strip a trailing qualifier that actually denotes a version.
    root, sep, tail = title.rpartition(" - ")
    if not sep and title.endswith(")"):
        root, sep, tail = title.rpartition("(")
    return normalize(root if sep and root.strip() and EDITION.search(tail) else title)


def artist_keys(artist):
    return {
        key
        for value in [
            artist,
            *re.split(r"[,;]|\s+(?:&|feat\.?|ft\.?|with)\s+", artist or "", flags=re.I),
        ]
        if (key := normalize(value))
    }


def classify(source, links, by_id, by_path, by_title):
    uri = spotify_uri(source["spotify_uri"])
    if source["type"] not in ("", "track") or not uri:
        return {"status": "skip", "reason": "not a Spotify song"}
    candidates = {}
    for pid, path in links.get(uri, ()):
        # A stale ID must not bind to a different track just because the old path was reused.
        if pid:
            tracks = [by_id[pid]] if pid in by_id else []
        else:
            tracks = by_path.get(path, ())
        candidates.update((track["persistent_id"], track) for track in tracks)
    if len(candidates) == 1:
        track = next(iter(candidates.values()))
        if not track["path"] or not Path(track["path"]).is_file():
            reason = "ledger match has no accessible local file"
        elif source["duration_seconds"] is not None and (
            not track["duration_seconds"]
            or abs(source["duration_seconds"] - track["duration_seconds"])
            > DURATION_TOLERANCE_SECONDS
        ):
            reason = "ledger match disagrees with the Spotify duration"
        else:
            return {
                "status": "reuse",
                "reason": "verified ledger match in Music",
                "match": track,
            }
    elif candidates:
        reason = "ledger points to multiple Music entries"
    elif uri in links:
        reason = "ledger entry no longer resolves in Music"
    elif not source["title"] or not source["artist"]:
        reason = "source title or artist is missing"
    else:
        reason = "title and artist match without a verified recording or edition"
    artists = artist_keys(source["artist"])
    for track in by_title.get(base_title(source["title"]), ()):
        if artists & artist_keys(track["artist"]):
            candidates.setdefault(track["persistent_id"], track)
    if candidates or uri in links or not source["title"] or not source["artist"]:
        return {
            "status": "review_edition",
            "reason": reason,
            "candidates": [candidates[key] for key in sorted(candidates)],
        }
    return {
        "status": "needs_source",
        "reason": "no ledger or title-and-artist match in Music",
    }


def playlist_diff(library, playlist, playlist_id, rows, source_complete):
    found = [
        item
        for item in library["playlists"]
        if (
            item["persistent_id"].upper() == playlist_id.upper()
            if playlist_id
            else item["name"] == playlist
        )
    ]
    if len(found) != 1:
        return {
            "status": "ambiguous" if found else "not_found",
            "candidate_ids": [item["persistent_id"] for item in found],
        }
    selected = found[0]
    actual = selected["order"]
    reusable = [
        (row["position"], row["match"]["persistent_id"])
        for row in rows
        if row["status"] == "reuse"
    ]
    expected = [pid for _, pid in reusable]
    remaining = Counter(actual)
    missing = []
    for position, pid in reusable:
        if remaining[pid]:
            remaining[pid] -= 1
        else:
            missing.append(position)
    complete = source_complete and len(expected) == len(rows)
    return {
        "status": "compared",
        "name": selected["name"],
        "persistent_id": selected["persistent_id"],
        "tracks": len(actual),
        "equals_reusable_sequence": actual == expected,
        "full_source_order_verified": complete and actual == expected,
        "reusable_positions_missing": missing,
        "unaccounted_music_entries": {pid: n for pid, n in remaining.items() if n},
    }


def library_index(library):
    by_id = {track["persistent_id"].upper(): track for track in library["tracks"]}
    set_ids = {
        pid
        for playlist in library.get("playlists", ())
        if is_set_folder(playlist.get("folder") or "")
        for pid in playlist["order"]
    }
    by_path, by_title = defaultdict(list), defaultdict(list)
    for track in library["tracks"]:
        if track["path"]:
            by_path[track["path"]].append(track)
        if track["persistent_id"] not in set_ids:
            by_title[base_title(track["title"])].append(track)
    return by_id, by_path, by_title


def reconcile(
    playlist, tracks, library, links, *, spotify_total=None, playlist_id=None
):
    if spotify_total is not None and spotify_total < tracks[-1]["position"]:
        raise ValueError("--spotify-total is smaller than the last supplied position")
    source_complete = spotify_total is not None and len(tracks) == spotify_total
    index = library_index(library)
    rows = [row | classify(row, links, *index) for row in tracks]
    counts = Counter(row["status"] for row in rows)
    return {
        "source": {
            "playlist": playlist,
            "positions_supplied": len(rows),
            "spotify_total": spotify_total,
            "positions_not_supplied": spotify_total - len(rows)
            if spotify_total is not None
            else None,
            "source_complete": source_complete,
        },
        "library": {"tracks": library["total"], "file_tracks": len(library["tracks"])},
        "counts": {status: counts[status] for status in STATUSES},
        "music_playlist": playlist_diff(
            library, playlist, playlist_id, rows, source_complete
        ),
        "positions": rows,
    }


def run(args):
    playlist, tracks = read_plan(args.csv, args.playlist)
    links = read_ledgers(args.ledger)
    if args.spotify_total is not None and args.spotify_total < tracks[-1]["position"]:
        raise ValueError("--spotify-total is smaller than the last supplied position")
    report = reconcile(
        playlist,
        tracks,
        snapshot_music(),
        links,
        spotify_total=args.spotify_total,
        playlist_id=args.music_playlist_id,
    )
    print(json.dumps(report, ensure_ascii=False, indent=2))
