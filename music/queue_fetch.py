"""Pick official YouTube sources for a ranked Spotify queue and record verified imports."""

import csv
import fcntl
import html
import json
import os
import re
import subprocess
import tempfile
import time
from contextlib import contextmanager
from hashlib import file_digest
from pathlib import Path
from uuid import uuid4
from urllib.parse import quote_plus

from reconcile import (
    DURATION_TOLERANCE_SECONDS,
    EDITION,
    artist_keys,
    music_event,
    normalize,
    spotify_uri,
    state_dir,
)
from youtube import youtube_error

SEARCH_RESULTS = 8
# Probe at most this many title matches per song: each probe is one more YouTube request.
PROBES_PER_SONG = 2
# Label-delivered YouTube Music audio carries this description header. Only those uploads are
# accepted, so a lyric video, live cut or fan upload never enters the library.
OFFICIAL_MARK = "Provided to YouTube by"
FEATURING = re.compile(
    r"\s*(?:\((?:feat|ft)\.?\s[^)]*\)|\b(?:feat|ft)\.?\s.*?(?= - |$))", re.I
)
EDITION_EXTRA = re.compile(
    r"\b(?:instrumental|slowed|speed up|sped up|demo|clean|explicit|radio)\b", re.I
)


def title_parts(title):
    plain = (title or "").replace("[", "(").replace("]", ")")
    plain = FEATURING.sub("", plain).strip()
    # Prefer the last parenthesis so a title may include a non-edition subtitle.
    for separator in ("(", " - ") if plain.endswith(")") else (" - ",):
        root, sep, tail = plain.rpartition(separator)
        edition = normalize(tail)
        if (
            sep
            and root.strip()
            and (EDITION.search(tail) or EDITION_EXTRA.search(edition))
        ):
            return normalize(root), "" if edition in {
                "original",
                "original mix",
                "original version",
            } else edition
    return normalize(plain), ""


def read_queue(path):
    with open(path, newline="", encoding="utf-8-sig") as handle:
        rows = list(csv.DictReader(handle))
    required = {"artist", "title", "spotify_seconds", "spotify_url", "playlists"}
    if not rows or not required <= set(rows[0]):
        raise ValueError(
            f"{path}: expected a youtube-queue CSV with columns {sorted(required)}"
        )
    for row in rows:
        row["spotify_uri"] = spotify_uri(row["spotify_url"])
        row["seconds"] = (
            float(row["spotify_seconds"]) if row["spotify_seconds"] else None
        )
    return rows


def yt_json(*args):
    # --ignore-config and no cookies: the requests are not linked to a Google account.
    done = subprocess.run(
        ["yt-dlp", "--ignore-config", "--no-warnings", "--dump-single-json", *args],
        capture_output=True,
        text=True,
        timeout=120,
    )
    if done.returncode:
        raise ValueError(f"YouTube request failed: {youtube_error(done.stderr)}")
    return json.loads(done.stdout)


def search(row):
    """Return title-matching song results from YouTube Music, best ranked first."""
    query = quote_plus(f"{row['artist'].split(',')[0]} {row['title']}")
    found = yt_json(
        "--flat-playlist",
        "--playlist-items",
        f"1-{SEARCH_RESULTS}",
        "--",
        f"https://music.youtube.com/search?q={query}#songs",
    )
    title, _ = title_parts(row["title"])
    return [
        e for e in found.get("entries") or () if title_parts(e.get("title"))[0] == title
    ]


def matches(row, meta):
    """Return None when the video is the official audio of the queue row, else the reason."""
    if not (meta.get("description") or "").startswith(OFFICIAL_MARK):
        return "not label-delivered audio"
    # YouTube can return HTML-escaped names and several artists joined in one string.
    found = set().union(
        *(artist_keys(html.unescape(a)) for a in meta.get("artists") or ())
    )
    if not found & artist_keys(row["artist"]):
        return "artist differs"
    title, edition = title_parts(row["title"])
    got_title, got_edition = title_parts(meta.get("track") or meta.get("title"))
    if got_title != title:
        return "title differs"
    if got_edition != edition:
        return "edition differs or is missing"
    if (
        meta.get("duration") is None
        or abs(meta["duration"] - row["seconds"]) > DURATION_TOLERANCE_SECONDS
    ):
        return "length differs from Spotify"
    return None


def pick(row, entries, details, rejected=None):
    """Probe up to PROBES_PER_SONG search results and return (url, metadata) or (None, reason)."""
    if row["seconds"] is None:
        return None, "queue row has no Spotify duration"
    if not entries:
        return None, "no YouTube Music song with this title"
    reasons = []
    for entry in entries[:PROBES_PER_SONG]:
        url = f"https://music.youtube.com/watch?v={entry['id']}"
        meta = details(url)
        reason = matches(row, meta)
        if reason is None:
            return url, meta
        reasons.append(reason)
        if rejected is not None:
            rejected.append(
                {
                    "url": url,
                    "title": meta.get("track") or meta.get("title"),
                    "reason": reason,
                }
            )
    return None, "; ".join(reasons)


def details(url):
    return yt_json("--no-playlist", "--", url)


def read_ledger(path):
    path = Path(path)
    return json.loads(path.read_text()) if path.is_file() else []


def write_json(path, entries):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        "w", dir=path.parent, delete=False, suffix=".tmp"
    ) as handle:
        json.dump(entries, handle, ensure_ascii=False, indent=2)
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(handle.name, path)


def journal_path(ledger):
    return Path(ledger).with_suffix(".pending.json")


def pending_import(ledger):
    try:
        return json.loads(journal_path(ledger).read_text())
    except FileNotFoundError:
        return None


@contextmanager
def ledger_lock(ledger):
    path = Path(ledger).resolve().with_suffix(".lock")
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise ValueError("another operation is using this Music ledger") from error
        yield


def digest(path):
    with Path(path).open("rb") as stream:
        return file_digest(stream, "sha256").hexdigest()


def record_submission(ledger, row, source, targets, owner, staged, watch_path=None):
    if pending_import(ledger):
        raise ValueError("resolve the pending Music import first")
    pending = {
        "id": uuid4().hex,
        "owner": owner,
        "spotify": row["spotify_uri"],
        "artist": row["artist"],
        "title": row["title"],
        "seconds": row["seconds"],
        "playlist_labels": row["playlists"],
        "targets": targets,
        "source": source,
        "sha256": digest(staged),
        "watch_path": str(watch_path) if watch_path else None,
    }
    write_json(journal_path(ledger), pending)


def tracks_with_marker(source):
    # Use the same comment as Music Inbox. Look up only that marker, not every playlist.
    marker = json.dumps(f"Smiverk source: {source}", ensure_ascii=False)
    rows = music_event(f"""if application id "com.apple.Music" is not running then error "Open Music before recovering an import"
    tell application id "com.apple.Music"
     set hits to every file track of library playlist 1 whose comment is {marker}
     set found to {{}}
     repeat with t in hits
      set loc to location of t
      if loc is not missing value then
       set end of found to {{persistent ID of t, name of t, artist of t, duration of t, POSIX path of loc}}
      end if
     end repeat
     return found
    end tell""")
    keys = ("persistent_id", "title", "artist", "duration_seconds", "path")
    return [dict(zip(keys, row, strict=True)) for row in rows]


def find_import(pending, candidates, recorded_id=None):
    """Require one file with the marker, expected tags, duration and exact staged bytes."""
    if len(candidates) > 1:
        raise ValueError(
            "more than one Music track has the pending source marker; review in Music"
        )
    if not candidates:
        return None
    track = candidates[0]
    if (
        (recorded_id and track["persistent_id"] != recorded_id)
        or normalize(track["title"]) != normalize(pending["title"])
        or normalize(track["artist"]) != normalize(pending["artist"])
        or not track["duration_seconds"]
        or abs(track["duration_seconds"] - pending["seconds"])
        > DURATION_TOLERANCE_SECONDS
        or not Path(track["path"]).is_file()
        or digest(track["path"]) != pending["sha256"]
    ):
        raise ValueError(
            "the local file with the pending source marker does not match the submission"
        )
    return track


def complete_import(ledger_path, ledger, pending, *, wait=False):
    """Verify the file and repair playlist membership; the caller acknowledges the receipt."""
    existing = [row for row in ledger if row["spotify"] == pending["spotify"]]
    if len(existing) > 1:
        raise ValueError("the pending Spotify track has more than one ledger entry")
    deadline = time.monotonic() + (120 if wait else 0)
    while True:
        found = tracks_with_marker(pending["source"])
        track = find_import(
            pending, found, existing[0]["persistent_id"] if existing else None
        )
        if track:
            break
        if time.monotonic() >= deadline:
            waiting = pending.get("watch_path")
            if waiting and Path(waiting).exists():
                raise ValueError(
                    "the pending file is still in the Music watch folder; resume after Music consumes it"
                )
            raise ValueError(
                "Music has not confirmed the pending file. Check Recently Added, then use Resume; no new copy will be submitted."
            )
        time.sleep(5)
    pid = track["persistent_id"]
    if not existing:
        if any(row["persistent_id"] == pid for row in ledger):
            raise ValueError(
                "the pending file is already mapped to a different Spotify track"
            )
        ledger.append(
            {
                "spotify": pending["spotify"],
                "persistent_id": pid,
                "media_path": track["path"],
                "source": pending["source"],
            }
        )
        write_json(ledger_path, ledger)
    result = {k: pending[k] for k in ("spotify", "artist", "title", "source")}
    result |= {
        "status": "verified",
        "persistent_id": pid,
        "playlists": pending["playlist_labels"],
    }
    if pending["targets"] is not None:
        changes = add_to_playlists(pid, pending["targets"])
        if any(change["status"] == "ambiguous" for change in changes):
            raise ValueError("the pending file has an ambiguous playlist destination")
        result["playlist_changes"] = changes
    return result


def acknowledge_import(ledger):
    journal_path(ledger).unlink()


# Appends one track to each named top-level playlist. Music scripting can only append, so the
# track goes to the end of the playlist, not to its Spotify position; sort-playlists fixes that.
ADD_TO_PLAYLISTS = """
function run(argv) {
  const [pid, encodedDestinations] = argv;
  const M = Application("Music");
  const topLevel = p => {
    if (p.class() === "folderPlaylist" || p.smart()) return false;
    try { p.parent.persistentID(); return false; } catch (e) { return true; }
  };
  const track = M.libraryPlaylists[0].tracks.whose({persistentID: pid})()[0];
  const log = [];
  for (const {name, id} of JSON.parse(encodedDestinations)) {
    let found = id ? M.userPlaylists.whose({persistentID: id})() : M.userPlaylists.whose({name})().filter(topLevel);
    if (id && (found.length !== 1 || found[0].name() !== name || !topLevel(found[0]))) {
      throw new Error("playlist binding no longer matches " + name + " (" + id + ")");
    }
    if (found.length === 0) {
      found = [M.make({new: "playlist", withProperties: {name}})];
      log.push({playlist: name, status: "created"});
    }
    if (found.length !== 1) { log.push({playlist: name, status: "ambiguous"}); continue; }
    const list = found[0];
    const entry = {playlist: name, persistent_id: list.persistentID()};
    const contains = () => list.tracks.whose({persistentID: pid})().length > 0;
    if (contains()) { log.push({...entry, status: "already present"}); continue; }
    M.duplicate(track, {to: list});
    if (!contains()) throw new Error("cannot read the added track back from " + name);
    log.push({...entry, status: "added"});
  }
  return JSON.stringify(log);
}
"""


def add_to_playlists(persistent_id, destinations):
    """Append a verified Music track and read back membership in each destination."""
    done = subprocess.run(
        [
            "osascript",
            "-l",
            "JavaScript",
            "-e",
            ADD_TO_PLAYLISTS,
            persistent_id,
            json.dumps(destinations, ensure_ascii=False),
        ],
        capture_output=True,
        text=True,
        timeout=60,
    )
    if done.returncode:
        raise ValueError(
            f"could not add the track to playlists: {done.stderr.strip()[-300:]}"
        )
    return json.loads(done.stdout)


# The queue worker. A request only adds songs to the queue. One worker at a time imports them,
# so a button press during a run never starts a second download.
DAILY_LIMIT = (
    40  # imports per calendar day; keeps the request rate low for one public IP
)
RECENT_RESULTS = 30
# Stop after this many failed songs in a row. This also catches a block whose text is not in BLOCKED.
FAILURES_IN_A_ROW = 3


def queue_dir():
    if folder := os.environ.get("SMIVERK_MUSIC_QUEUE_DIR"):
        return Path(folder).expanduser()
    return state_dir() / "queue"


def default_state():
    return {
        "requested": 0,
        "status": "idle",
        "pid": None,
        "current": None,
        "message": "",
        "day": "",
        "imported_today": 0,
        "review": {},
        "local_sources": {},
        "last_completed_import": None,
        "recent": [],
    }


class QueueState:
    """Read-modify-write of the queue state under an exclusive file lock."""

    def __enter__(self):
        folder = queue_dir()
        folder.mkdir(parents=True, exist_ok=True)
        self.lock = open(folder / "state.lock", "w")
        fcntl.flock(self.lock, fcntl.LOCK_EX)
        self.path = folder / "state.json"
        try:
            self.state = default_state() | (
                json.loads(self.path.read_text()) if self.path.is_file() else {}
            )
            for uri in self.state.pop("no_source", ()):
                self.state["review"].setdefault(uri, {"status": "no_source"})
        except Exception:
            self.lock.close()
            raise
        return self.state

    def __exit__(self, *exc):
        try:
            write_json(self.path, self.state)
        finally:
            self.lock.close()


def queue_settings(registering=None, name=None):
    """One daily budget for every source. Older installs have a single unnamed queue."""
    path = queue_dir() / "config.json"
    if not path.is_file():
        return {"queues": {}, "daily_limit": DAILY_LIMIT, "pause": 30}
    data = json.loads(path.read_text())
    if "queues" not in data:
        source = {
            k: str(Path(data.pop(k)).resolve())
            for k in ("queue", "ledger", "layout")
            if k in data
        }
        active = name if name and source == registering else "Default"
        data.update(active=active, queues={active: source})
    return data


def read_config():
    settings = queue_settings()
    if not settings["queues"]:
        raise ValueError("run 'music queue setup --csv CSV --ledger JSON' first")
    return settings | settings["queues"][settings["active"]]


def select_queue(state, name, source=None, *, daily_limit=None, pause=None):
    """Call under QueueState's lock so a request cannot move to another source."""
    settings = queue_settings(source, name)
    queues = settings["queues"]
    if (
        worker_alive(state)
        or state["requested"]
        or (queues and pending_import(queues[settings["active"]]["ledger"]))
    ):
        raise ValueError(
            "finish or stop the batch and resolve any pending file before switching queues"
        )
    if source is not None:
        if not name and len(queues) > 1:
            raise ValueError("use --name to configure a specific queue")
        name = name or settings.get("active", "Default")
        queues[name] = source
        if daily_limit is not None:
            settings["daily_limit"] = daily_limit
        if pause is not None:
            settings["pause"] = pause
    if not name or name not in queues:
        raise ValueError("select a configured queue with --name")
    target = queues[name]
    if pending_import(target["ledger"]) and name != settings.get("active"):
        raise ValueError("the destination queue has an unresolved import")
    read_queue(target["queue"])
    read_ledger(target["ledger"])
    settings["active"] = name
    write_json(queue_dir() / "config.json", settings)
    state.update(
        status="idle", current=None, batch_total=0, batch_playlist=None, message=""
    )


def worker_alive(state):
    if not state.get("pid"):
        return False
    try:
        os.kill(state["pid"], 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def roll_day(state, today):
    if state["day"] != today:
        state |= {"day": today, "imported_today": 0}


def remember(state, result):
    state["recent"] = [result, *state["recent"]][:RECENT_RESULTS]
