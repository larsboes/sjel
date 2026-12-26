"""Replace low-resolution track artwork and add lyrics to songs in Music.

Both commands only print a plan unless --apply is given. They never touch tracks in the
DJ Sets folder tree: a set has its own episode artwork and no catalog lyrics.
"""

import json
import re
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime
from pathlib import Path

from reconcile import (
    DURATION_TOLERANCE_SECONDS,
    artist_keys,
    base_title,
    is_set_folder,
    normalize,
)

USER_AGENT = "music-library-tool/1.0"
ITUNES = "https://itunes.apple.com/search"
LRCLIB = "https://lrclib.net/api/get"
ARTWORK_TARGET = 1400
ARTWORK_MIN = 1000
RECEIPTS = Path("~/Music/Smiverk Imports").expanduser()

SET_ARTWORK = """
on run argv
  set pid to item 1 of argv
  set f to POSIX file (item 2 of argv)
  tell application "Music"
    set t to (first track of library playlist 1 whose persistent ID is pid)
    set data of artwork 1 of t to (read f as picture)
    set loc to location of t
  end tell
  return POSIX path of loc
end run
"""

LOCATION = """
on run argv
  set pid to item 1 of argv
  tell application "Music" to set loc to location of (first track of library playlist 1 whose persistent ID is pid)
  return POSIX path of loc
end run
"""

SET_LYRICS = """
on run argv
  set pid to item 1 of argv
  set f to POSIX file (item 2 of argv)
  set txt to read f as «class utf8»
  tell application "Music"
    set t to (first track of library playlist 1 whose persistent ID is pid)
    set lyrics of t to txt
    return lyrics of t
  end tell
end run
"""


# Artist names that contain ", " themselves. Spotify joins credited artists with ", ".
COMMA_NAMES = (
    "Tyler, The Creator",
    "Earth, Wind & Fire",
    "Crosby, Stills, Nash & Young",
)


def lead_artist(artist):
    """The first credited artist, so that features group under one artist in Music."""
    for name in COMMA_NAMES:
        if artist == name or artist.startswith(name + ", "):
            return name
    return artist.split(", ")[0]


ATTEMPTS = 4


def fetch(url, timeout=30):
    """Read a URL. Retry a timeout, a connection error or a server error with a growing pause."""
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    for attempt in range(ATTEMPTS):
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                return response.read()
        except urllib.error.HTTPError as error:
            if error.code < 500 and error.code != 429:
                raise
            reason = error
        except (urllib.error.URLError, TimeoutError, OSError) as error:
            reason = error
        if attempt + 1 < ATTEMPTS:
            time.sleep(10 * (attempt + 1))
    raise ValueError(f"network request failed {ATTEMPTS} times: {reason}")


def get_json(url, params):
    """The JSON answer, or None when the service has no entry (404) or rejects the query (400)."""
    try:
        return json.loads(fetch(f"{url}?{urllib.parse.urlencode(params)}"))
    except urllib.error.HTTPError as error:
        if error.code in (400, 404):
            return None
        raise


def songs(library):
    """Tracks with a local file that are not in the DJ Sets folder tree."""
    set_ids = {
        pid
        for p in library["playlists"]
        if is_set_folder(p.get("folder") or "")
        for pid in p["order"]
    }
    return [
        t
        for t in library["tracks"]
        if t["persistent_id"] not in set_ids and t["path"] and Path(t["path"]).is_file()
    ]


def artwork_size(path):
    out = subprocess.run(
        [
            "ffprobe",
            "-v",
            "error",
            "-select_streams",
            "v",
            "-show_entries",
            "stream=width,height",
            "-of",
            "json",
            str(path),
        ],
        capture_output=True,
        text=True,
    )
    streams = json.loads(out.stdout or "{}").get("streams") or [{}]
    return min(streams[0].get("width", 0), streams[0].get("height", 0))


def has_lyrics(path):
    out = subprocess.run(
        [
            "ffprobe",
            "-v",
            "error",
            "-show_entries",
            "format_tags",
            "-of",
            "json",
            str(path),
        ],
        capture_output=True,
        text=True,
    )
    tags = json.loads(out.stdout or "{}").get("format", {}).get("tags", {})
    return any(k.lower() == "lyrics" and v.strip() for k, v in tags.items())


DISTINCT = re.compile(
    r"\b(?:remix|rework|bootleg|vip|live|acoustic|cover|flip)\b", re.I
)


def version(title):
    """The qualifier that makes a different recording, such as "artbat remix"; else empty."""
    tails = re.findall(r"\(([^)]*)\)|\[([^]]*)\]| - (.*)$", title)
    return sorted(
        normalize(t) for group in tails for t in group if t and DISTINCT.search(t)
    )


def same_song(track, title, artist, seconds):
    """True when the candidate has a shared artist, the same base title, the same remix
    or live qualifier and a close length."""
    return (
        version(track["title"]) == version(title)
        and bool(artist_keys(track["artist"]) & artist_keys(artist))
        and base_title(track["title"]) == base_title(title)
        and seconds is not None
        and track["duration_seconds"] is not None
        and abs(track["duration_seconds"] - seconds) <= DURATION_TOLERANCE_SECONDS
    )


def catalog_match(track, results):
    """Pick the catalog song for a track; prefer the same edition, then the same album."""
    found = [
        r
        for r in results
        if r.get("kind") == "song"
        and r.get("artworkUrl100")
        and same_song(
            track,
            r.get("trackName", ""),
            r.get("artistName", ""),
            (r.get("trackTimeMillis") or 0) / 1000 or None,
        )
    ]
    found.sort(
        key=lambda r: (
            normalize(r["trackName"]) != normalize(track["title"]),
            normalize(r.get("collectionName")) != normalize(track["album"]),
        )
    )
    return found[0] if found else None


def artwork_plan(library, limit, pause, country):
    plan = []
    for track in songs(library):
        if limit and sum(e["status"] == "upgrade" for e in plan) >= limit:
            break
        size = artwork_size(track["path"])
        entry = {k: track[k] for k in ("persistent_id", "artist", "title", "album")} | {
            "current_px": size
        }
        if size >= ARTWORK_MIN:
            plan.append(entry | {"status": "keep"})
            continue
        query = f"{track['artist']} {base_title(track['title'])}"
        try:
            results = get_json(
                ITUNES,
                {"term": query, "entity": "song", "limit": 15, "country": country},
            )
        except ValueError as error:
            plan.append(entry | {"status": "error", "reason": str(error)})
            continue
        finally:
            time.sleep(pause)
        match = catalog_match(track, (results or {}).get("results", []))
        if not match:
            plan.append(entry | {"status": "no_match"})
            continue
        url = match["artworkUrl100"].replace(
            "100x100bb", f"{ARTWORK_TARGET}x{ARTWORK_TARGET}bb"
        )
        plan.append(
            entry
            | {
                "status": "upgrade",
                "artwork_url": url,
                "catalog": f"{match['artistName']} — {match['trackName']} ({match.get('collectionName')})",
                "catalog_url": match.get("trackViewUrl"),
            }
        )
    return plan


def osascript(script, *args):
    done = subprocess.run(
        ["osascript", "-e", script, *args], capture_output=True, text=True, timeout=60
    )
    if done.returncode:
        raise ValueError(done.stderr.strip()[-300:])
    return done.stdout.rstrip("\n")


def receipt_dir(kind):
    path = RECEIPTS / f"{kind} - {datetime.now():%Y-%m-%d %H%M%S}"
    path.mkdir(parents=True)
    return path


def write_report(out, plan):
    (out / "report.json").write_text(json.dumps(plan, ensure_ascii=False, indent=2))


def upgrade_one(entry, out):
    pid = entry["persistent_id"]
    new = out / f"{pid}.jpg"
    new.write_bytes(fetch(entry["artwork_url"], timeout=60))
    got = artwork_size(new)
    if got < ARTWORK_MIN:
        return f"skipped: catalog image is {got} px"
    # Music can move a file after a tag change, so ask it for the current location.
    src = osascript(LOCATION, pid)
    # Keep the old cover so a wrong match can be put back.
    subprocess.run(
        [
            "ffmpeg",
            "-v",
            "error",
            "-y",
            "-i",
            src,
            "-an",
            "-c:v",
            "copy",
            str(out / f"{pid}.before.jpg"),
        ],
        check=False,
    )
    after = artwork_size(osascript(SET_ARTWORK, pid, str(new)))
    entry["after_px"] = after
    return "upgraded" if after >= ARTWORK_MIN else f"unverified: file shows {after} px"


def apply_artwork(plan):
    out = receipt_dir("Artwork upgrade")
    for entry in plan:
        if entry["status"] == "upgrade":
            try:
                entry["status"] = upgrade_one(entry, out)
            except ValueError as error:
                entry["status"], entry["reason"] = "error", str(error)
            write_report(out, plan)
    write_report(out, plan)
    return plan


def lyrics_plan(library, limit, pause):
    plan = []
    for track in songs(library):
        if limit and sum(e["status"] == "add" for e in plan) >= limit:
            break
        entry = {k: track[k] for k in ("persistent_id", "artist", "title", "album")}
        if has_lyrics(track["path"]):
            plan.append(entry | {"status": "keep"})
            continue
        params = {
            "artist_name": track["artist"],
            "track_name": track["title"],
            "album_name": track["album"] or "",
            "duration": round(track["duration_seconds"] or 0),
        }
        try:
            found = get_json(LRCLIB, params)
            if not found:
                # Retry with the base title: the catalog often drops "- Original Mix" and similar.
                found = get_json(
                    LRCLIB,
                    params
                    | {"track_name": base_title(track["title"]), "album_name": ""},
                )
        except ValueError as error:
            plan.append(entry | {"status": "error", "reason": str(error)})
            continue
        finally:
            time.sleep(pause)
        if not found:
            plan.append(entry | {"status": "no_match"})
        elif found.get("instrumental"):
            plan.append(entry | {"status": "instrumental"})
        elif not same_song(
            track,
            found.get("trackName", ""),
            found.get("artistName", ""),
            found.get("duration"),
        ):
            plan.append(
                entry
                | {
                    "status": "review",
                    "found": f"{found.get('artistName')} — {found.get('trackName')}",
                }
            )
        elif not (found.get("plainLyrics") or "").strip():
            plan.append(entry | {"status": "no_text"})
        else:
            plan.append(
                entry
                | {
                    "status": "add",
                    "lrclib_id": found["id"],
                    "lyrics": found["plainLyrics"].strip(),
                    "synced": bool(found.get("syncedLyrics")),
                }
            )
    return plan


def lines(text):
    """Music stores lyrics with CR line breaks; compare the text line by line."""
    return [
        line.strip()
        for line in text.replace("\r\n", "\n").replace("\r", "\n").strip().split("\n")
    ]


def apply_lyrics(plan):
    out = receipt_dir("Lyrics")
    for entry in plan:
        if entry["status"] != "add":
            continue
        text = out / f"{entry['persistent_id']}.txt"
        text.write_text(entry["lyrics"])
        try:
            back = osascript(SET_LYRICS, entry["persistent_id"], str(text))
            entry["status"] = (
                "added" if lines(back) == lines(entry["lyrics"]) else "unverified"
            )
        except ValueError as error:
            entry["status"], entry["reason"] = "error", str(error)
        write_report(out, [{k: v for k, v in e.items() if k != "lyrics"} for e in plan])
    return plan


SET_FIELD = """
function run(argv) {
  const [ids, field, values] = [JSON.parse(argv[0]), argv[1], JSON.parse(argv[2])];
  const M = Application("Music");
  const out = [];
  ids.forEach((pid, i) => {
    const t = M.libraryPlaylists[0].tracks.whose({persistentID: pid})()[0];
    t[field] = values[i];
    out.push(t[field]());
  });
  return JSON.stringify(out);
}
"""

READ_TAGS = """
function run() {
  const t = Application("Music").libraryPlaylists[0].fileTracks;
  return JSON.stringify([t.persistentID(), t.artist(), t.albumArtist()]);
}
"""


def tidy_plan(library, tags):
    """Album artist to the lead artist for songs outside the DJ Sets folder tree.

    Music on macOS 27 rejects a scripted change to gapless (-54) and reads it as missing,
    so this command does not set it."""
    set_ids = {
        pid
        for p in library["playlists"]
        if is_set_folder(p.get("folder") or "")
        for pid in p["order"]
    }
    plan = []
    for pid, artist, album_artist in tags:
        if (
            pid not in set_ids
            and album_artist == artist
            and lead_artist(artist) != artist
        ):
            plan.append(
                {
                    "persistent_id": pid,
                    "field": "albumArtist",
                    "before": album_artist,
                    "after": lead_artist(artist),
                }
            )
    return plan


def apply_tidy(plan):
    out = receipt_dir("Tidy tags")
    (out / "before.json").write_text(json.dumps(plan, ensure_ascii=False, indent=2))
    for field in ("albumArtist",):
        rows = [e for e in plan if e["field"] == field]
        for i in range(0, len(rows), 50):
            chunk = rows[i : i + 50]
            done = subprocess.run(
                [
                    "osascript",
                    "-l",
                    "JavaScript",
                    "-e",
                    SET_FIELD,
                    json.dumps([e["persistent_id"] for e in chunk]),
                    field,
                    json.dumps([e["after"] for e in chunk]),
                ],
                capture_output=True,
                text=True,
                timeout=300,
            )
            if done.returncode:
                raise ValueError(f"{field}: {done.stderr.strip()[-300:]}")
            for entry, got in zip(chunk, json.loads(done.stdout), strict=True):
                entry["status"] = "changed" if got == entry["after"] else "unverified"
    (out / "report.json").write_text(json.dumps(plan, ensure_ascii=False, indent=2))
    return plan


def cmd_tidy(args):
    from reconcile import snapshot_music

    done = subprocess.run(
        ["osascript", "-l", "JavaScript", "-e", READ_TAGS],
        capture_output=True,
        text=True,
        timeout=120,
        check=True,
    )
    tags = list(zip(*json.loads(done.stdout), strict=True))
    plan = tidy_plan(snapshot_music(), tags)
    if args.apply:
        plan = apply_tidy(plan)
    counts = {}
    for entry in plan:
        key = f"{entry['field']}: {entry.get('status', 'planned')}"
        counts[key] = counts.get(key, 0) + 1
    print(
        json.dumps({"summary": counts, "changes": plan}, ensure_ascii=False, indent=2)
    )


def summary(plan):
    counts = {}
    for entry in plan:
        counts[entry["status"]] = counts.get(entry["status"], 0) + 1
    return counts


def cmd_artwork(args):
    from reconcile import snapshot_music

    library = snapshot_music()
    plan = artwork_plan(library, args.limit, args.pause, args.country)
    if args.apply:
        plan = apply_artwork(plan)
    print(
        json.dumps(
            {"summary": summary(plan), "tracks": plan}, ensure_ascii=False, indent=2
        )
    )


def cmd_lyrics(args):
    from reconcile import snapshot_music

    plan = lyrics_plan(snapshot_music(), args.limit, args.pause)
    if args.apply:
        plan = apply_lyrics(plan)
    report = [{k: v for k, v in e.items() if k != "lyrics"} for e in plan]
    print(
        json.dumps(
            {"summary": summary(plan), "tracks": report}, ensure_ascii=False, indent=2
        )
    )
