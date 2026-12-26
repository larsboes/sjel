"""One-time Spotify play-history backfill for explicitly verified local recordings."""

from collections import Counter, defaultdict
from contextlib import closing
from datetime import datetime, timezone
import fcntl
import json
from pathlib import Path
import re
import sqlite3

from reconcile import (
    DURATION_TOLERANCE_SECONDS,
    classify,
    library_index,
    music_event,
    read_ledgers,
    read_plan,
    snapshot_music,
    spotify_uri,
    state_dir,
)

MIN_PLAY_PERCENT = 90
WRITE_BATCH_SIZE = 12
JOURNAL_NAME = "Spotify History.sqlite3"
MUSIC_ID = re.compile(r"[0-9A-F]{16}")

MUSIC_STATS = """
if (!target.running()) throw Error("Open Music before reading playback stats");
const tracks = target.libraryPlaylists[0].fileTracks;
JSON.stringify([tracks.persistentID(), tracks.playedCount(), tracks.playedDate(), tracks.dateAdded(),
                tracks.location().map(p => p && String(p))]);
"""

# Recheck the entire batch before writing; do not pause playback or change the queue.
MUSIC_WRITE = """
if (!target.running()) throw Error("Open Music before applying playback stats");
const activeID = () => target.playerState() === "stopped" ? null : target.currentTrack.persistentID();
const date = d => d && d.toISOString();
const stats = t => ({count: t.playedCount(), date: date(t.playedDate())});
const equal = (a, b) => a.count === b.count && a.date === b.date;
const active = activeID();
const files = target.libraryPlaylists[0].fileTracks;
const pairs = rows.map(row => {
    if (active === row.id) throw Error("Wait until Music is no longer playing " + row.id);
    const matches = files.whose({persistentID: row.id})();
    if (matches.length !== 1) throw Error("Music track changed: " + row.id);
    const t = matches[0];
    if (String(t.location()) !== row.live_path || date(t.dateAdded()) !== row.added) {
        throw Error("Music file changed: " + row.id);
    }
    const current = stats(t);
    const partial = {count: row.after.count, date: row.before.date};
    if (!equal(current, row.before) && !(resume && (equal(current, row.after) || equal(current, partial)))) {
        throw Error("Playback stats changed: " + row.id);
    }
    return [row, t, current];
});
JSON.stringify(pairs.map(([row, t, current]) => {
    if (activeID() === row.id || !equal(stats(t), current)) throw Error("Playback changed: " + row.id);
    if (current.count !== row.after.count) t.playedCount = row.after.count;
    if (current.date !== row.after.date) t.playedDate = new Date(row.after.date);
    const confirmed = stats(t);
    if (!equal(confirmed, row.after)) throw Error("Music did not retain playback stats: " + row.id);
    return row.id;
}));
"""


def iso_utc(value):
    date = datetime.fromisoformat(value)
    if date.utcoffset() is None:
        raise ValueError("expected a timestamp with a timezone")
    return (
        date.astimezone(timezone.utc)
        .isoformat(timespec="milliseconds")
        .replace("+00:00", "Z")
    )


def music_stats():
    columns = music_event(MUSIC_STATS, jxa=True)
    rows = {
        pid: {"count": count, "date": played, "added": added, "path": path}
        for pid, count, played, added, path in zip(*columns, strict=True)
    }
    if len(columns) != 5 or len(rows) != len(columns[0]):
        raise ValueError(
            "inconsistent Music play statistics; try again with Music idle"
        )
    return rows


def read_scope(plans):
    scope = defaultdict(list)
    for path in plans:
        playlist, rows = read_plan(path)
        for row in rows:
            if row["type"] in ("", "track") and (
                uri := spotify_uri(row["spotify_uri"])
            ):
                scope[uri].append(row | {"playlist": playlist})
    if not scope:
        raise ValueError("no Spotify songs in the supplied scope CSVs")
    return scope


def read_history(directory, scope):
    paths = sorted(Path(directory).expanduser().glob("Streaming_History_Audio_*.json"))
    if not paths:
        raise ValueError("no Spotify extended streaming history audio JSON files found")
    seen = set()
    streams, finished = defaultdict(set), defaultdict(set)
    for path in paths:
        rows = json.loads(path.read_bytes())
        if not isinstance(rows, list):
            raise ValueError(f"{path.name}: expected a list of audio history events")
        for row in rows:
            uri = row.get("spotify_track_uri")
            # A private play must not contribute even to the review list.
            if uri not in scope or row.get("incognito_mode") is True:
                continue
            seen.add(uri)
            ms = row["ms_played"]
            if type(ms) is not int or ms < 0:
                raise ValueError(f"{path.name}: invalid play duration")
            if not ms:
                continue
            event = (iso_utc(row["ts"]), ms)
            streams[uri].add(event)
            if row.get("reason_end") == "trackdone" and row.get("skipped") is not True:
                finished[uri].add(event)
    return seen, streams, finished


def preview(scope, links, history, library, stats, journaled=()):
    seen, streams, finished = history
    index = library_index(library)
    matches = {}
    for uri in seen:
        sources = scope[uri]
        duration = max((row["duration_seconds"] or 0 for row in sources))
        source = sources[0] | {"duration_seconds": duration or None}
        match = classify(source, links, *index)
        # All scoped occurrences must agree with the verified edition, not just the longest.
        if match["status"] == "reuse":
            track = match["match"]
            if not duration or any(
                row["duration_seconds"]
                and abs(row["duration_seconds"] - track["duration_seconds"])
                > DURATION_TOLERANCE_SECONDS
                for row in sources
            ):
                match = {
                    "status": "review_edition",
                    "reason": "missing or conflicting reference duration",
                    "candidates": [track],
                }
        matches[uri] = (duration, match)
    used_ids = Counter(
        m["match"]["persistent_id"]
        for _, m in matches.values()
        if m["status"] == "reuse"
    )
    updates, review = [], []
    count = Counter()
    receipts = set(journaled)
    for uri, (duration, match) in sorted(matches.items()):
        min_ms = round(duration * 1000) * MIN_PLAY_PERCENT / 100
        eligible = [
            date for date, ms in finished.get(uri, ()) if duration and ms >= min_ms
        ]
        source = scope[uri][0]
        info = {
            "uri": uri,
            "title": source["title"],
            "artist": source["artist"],
            "duration_seconds": duration or None,
            "listens": len(streams.get(uri, ())),
            "finished_plays": len(eligible),
            "positions": [
                {k: row[k] for k in ("playlist", "position")} for row in scope[uri]
            ],
        }
        if match["status"] == "reuse":
            track = match["match"]
            pid = track["persistent_id"]
            if used_ids[pid] != 1:
                match = {
                    "status": "review_edition",
                    "reason": "multiple Spotify URIs point to this Music track",
                    "candidates": [track],
                }
            elif uri in receipts or pid in receipts:
                count["journaled_tracks"] += 1
                continue
            else:
                before = {k: stats[pid][k] for k in ("count", "date")}
                added = stats[pid]["added"]
                if not added:
                    raise ValueError(f"Music Date Added is missing for track {pid}")
                older = [date for date in eligible if date < added]
                count["plays_on_or_after_date_added"] += len(eligible) - len(older)
                if older:
                    last = max(older)
                    after = {
                        "count": before["count"] + len(older),
                        "date": max(last, before["date"] or last),
                    }
                    updates.append(
                        {
                            "uri": uri,
                            "id": pid,
                            "path": track["path"],
                            "added": added,
                            "last_spotify_play": last,
                            "before": before,
                            "after": after,
                        }
                    )
                    count["last_played_changes"] += before["date"] != after["date"]
                continue
        review.append(info | match)
    review.sort(key=lambda row: (-row["finished_plays"], -row["listens"], row["uri"]))
    return {
        "version": 1,
        "counts": {
            "scope_tracks": len(scope),
            "tracks_in_history": len(seen),
            "tracks_to_update": len(updates),
            "review_tracks": len(review),
            "plays_to_add": sum(
                r["after"]["count"] - r["before"]["count"] for r in updates
            ),
            "last_played_changes": count["last_played_changes"],
            "journaled_tracks": count["journaled_tracks"],
            "plays_on_or_after_date_added": count["plays_on_or_after_date_added"],
        },
        "updates": updates,
        "review": review,
    }


def validate_updates(plan):
    def valid_date(value):
        return isinstance(value, str) and value == iso_utc(value)

    seen_uris, seen_ids = set(), set()
    if plan["version"] != 1 or not isinstance(plan["updates"], list):
        raise ValueError("expected a Spotify history preview")
    for row in plan["updates"]:
        uri, pid = row["uri"], row["id"]
        before, after, last = row["before"], row["after"], row["last_spotify_play"]
        if (
            not isinstance(uri, str)
            or spotify_uri(uri) != uri
            or uri in seen_uris
            or not isinstance(pid, str)
            or not MUSIC_ID.fullmatch(pid)
            or pid in seen_ids
            or not Path(row["path"]).is_absolute()
            or not valid_date(row["added"])
            or not valid_date(last)
            or last >= row["added"]
            or set(before) != {"count", "date"}
            or set(after) != {"count", "date"}
            or type(before["count"]) is not int
            or type(after["count"]) is not int
            or not 0 <= before["count"] < after["count"]
            or (before["date"] is not None and not valid_date(before["date"]))
            or after["date"] != max(last, before["date"] or last)
        ):
            raise ValueError("invalid playback update in history preview")
        seen_uris.add(uri)
        seen_ids.add(pid)
    return plan["updates"]


def journal_keys(path):
    if not path.exists():
        return ()
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        return {
            key for row in db.execute("SELECT uri, pid FROM backfill") for key in row
        }


def write_music(rows, *, resume):
    for i in range(0, len(rows), WRITE_BATCH_SIZE):
        batch = rows[i : i + WRITE_BATCH_SIZE]
        script = (
            f"const rows = {json.dumps(batch)};\nconst resume = {json.dumps(resume)};\n"
            + MUSIC_WRITE
        )
        if music_event(script, jxa=True) != [r["id"] for r in batch]:
            raise ValueError("Music did not confirm the full batch")


def apply(updates, path):
    if not updates:
        return {"verified_tracks": 0, "plays_added": 0, "already_applied": False}
    path.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
    with (
        path.with_suffix(".lock").open("a") as lock,
        closing(sqlite3.connect(path)) as db,
    ):
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        db.execute(
            "CREATE TABLE IF NOT EXISTS backfill "
            "(uri TEXT PRIMARY KEY, pid TEXT UNIQUE NOT NULL, payload TEXT NOT NULL, done INTEGER NOT NULL)"
        )
        reserved = []
        prepared = [(r["uri"], r["id"], json.dumps(r, sort_keys=True)) for r in updates]
        for uri, pid, payload in prepared:
            found = db.execute(
                "SELECT payload, done FROM backfill WHERE uri = ? OR pid = ?",
                (uri, pid),
            ).fetchall()
            if found:
                if len(found) != 1 or found[0][0] != payload:
                    raise ValueError(
                        f"{uri} or Music track {pid} already has a different backfill; refusing to add twice"
                    )
                reserved.append(found[0][1])
        if reserved and len(reserved) != len(prepared):
            raise ValueError(
                "this preview overlaps a previous backfill; generate a fresh preview for the remaining tracks"
            )
        if reserved and all(reserved):
            return {
                "verified_tracks": len(reserved),
                "plays_added": 0,
                "already_applied": True,
            }
        has_reservation = bool(reserved)
        try:
            # AppleScript and JXA can spell the same Unicode path differently. Prove they
            # resolve to the same file, then give JXA its own exact spelling for its recheck.
            before = music_stats()
            execution = []
            for row in updates:
                live = before.get(row["id"], {})
                path = live.get("path")
                if (
                    not path
                    or not Path(path).is_file()
                    or not Path(row["path"]).samefile(path)
                    or live["added"] != row["added"]
                ):
                    raise ValueError(
                        f"Music file changed since the preview: {row['id']}"
                    )
                original = row["before"] | {"added": row["added"], "path": path}
                if not reserved and live != original:
                    raise ValueError(
                        f"Music stats changed since the preview: {row['id']}"
                    )
                execution.append(row | {"live_path": path})
            if not reserved:
                with db:
                    db.executemany("INSERT INTO backfill VALUES (?, ?, ?, 0)", prepared)
                has_reservation = True
            write_music(execution, resume=bool(reserved))
            after = music_stats()
            if any(
                after.get(r["id"])
                != r["after"] | {"added": r["added"], "path": r["live_path"]}
                for r in execution
            ):
                raise ValueError(
                    "independent playback stats check did not match this preview"
                )
        except (OSError, ValueError, KeyError) as error:
            recovery = (
                "backfill reserved, retry only with the same preview"
                if has_reservation
                else "nothing reserved or written; generate a fresh preview"
            )
            raise ValueError(f"{error}; {recovery}") from error
        with db:
            db.executemany(
                "UPDATE backfill SET done = 1 WHERE uri = ?",
                [(r["uri"],) for r in updates],
            )
    return {
        "verified_tracks": len(updates),
        "plays_added": sum(r["after"]["count"] - r["before"]["count"] for r in updates),
        "already_applied": False,
    }


def run(args):
    try:
        if args.command == "history-preview":
            scope = read_scope(args.plans)
            result = preview(
                scope,
                read_ledgers(args.ledger),
                read_history(args.export, scope),
                snapshot_music(),
                music_stats(),
                journal_keys(state_dir() / JOURNAL_NAME),
            )
        else:
            plan = json.loads(Path(args.preview).expanduser().read_bytes())
            result = apply(validate_updates(plan), state_dir() / JOURNAL_NAME)
    except (TypeError, sqlite3.Error) as error:
        raise ValueError(f"could not process Spotify play history: {error}") from error
    print(json.dumps(result, ensure_ascii=False, indent=2))
