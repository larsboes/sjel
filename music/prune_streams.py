"""Replace Apple Music streams in playlists with the local file of the same song.

A stream is a playlist entry without a local file of its own: a shared track, or a subscription
download (`.m4p`). A local file is a file track that is not a subscription download and whose
file exists. Two entries are the same song when they share an artist, have the same base title
and edition label (as `queue-fetch` compares them) and their lengths are within
DURATION_TOLERANCE_SECONDS.

If the playlist already holds the local file, the stream is removed. Otherwise, if exactly one
local file in the library matches, it is added to the playlist and the stream is removed (a
swap). More than one match goes to review. Set cuts never substitute for a song, and playlists
in the set folders are skipped.
"""

import json
import subprocess
from pathlib import Path

from queue_fetch import title_parts
from reconcile import DURATION_TOLERANCE_SECONDS, artist_keys, is_set_folder

SNAPSHOT = r"""const M = Application("Music");
if (!M.running()) throw new Error("Open Music before pruning streams");
const folderPath = (p) => {
  let path = "";
  try { let up = p.parent(); while (up) { path = path ? up.name() + "/" + path : up.name(); up = up.parent(); } } catch (e) {}
  return path;
};
const rows = [];
for (const p of M.userPlaylists()) {
  if (p.class() === "folderPlaylist" || p.smart() || p.name() === "Music") continue;
  const t = p.tracks;
  if (!t.length) { rows.push([p.persistentID(), p.name(), folderPath(p), []]); continue; }
  const ids = t.persistentID(), cls = t.class(), cloud = t.cloudStatus(), artists = t.artist(),
        names = t.name(), durations = t.duration();
  const paths = cls.map((c, i) => {
    if (c !== "fileTrack") return "";
    try { const loc = t[i].location(); return loc ? loc.toString() : ""; } catch (e) { return ""; }
  });
  rows.push([p.persistentID(), p.name(), folderPath(p),
    ids.map((x, i) => [x, cls[i], cloud[i], artists[i], names[i], durations[i], paths[i]])]);
}
const ft = M.libraryPlaylists[0].fileTracks;
const files = ft.length ? (() => {
  const ids = ft.persistentID(), cloud = ft.cloudStatus(), artists = ft.artist(), names = ft.name(),
        durations = ft.duration(), locs = ft.location();
  return ids.map((x, i) => [x, "fileTrack", cloud[i], artists[i], names[i], durations[i], locs[i] ? locs[i].toString() : ""]);
})() : [];
JSON.stringify([rows, files]);"""

APPLY = r"""function run(argv) {
  const [playlistId, name, removeJson, addJson, expected] = argv;
  const remove = JSON.parse(removeJson), add = JSON.parse(addJson);
  const M = Application("Music");
  const found = M.userPlaylists.whose({persistentID: playlistId})();
  if (found.length !== 1) throw new Error("expected one playlist with ID " + playlistId);
  const list = found[0];
  if (list.name() !== name || list.smart()) throw new Error("playlist " + playlistId + " is not the planned one");
  if (M.playerState() !== "stopped") {
    let playingId = null;
    try { playingId = M.currentPlaylist.persistentID(); } catch (e) {}
    if (!playingId || playingId === playlistId) throw new Error("Music is playing " + name + "; stop playback first");
  }
  const tracks = list.tracks();
  if (tracks.length !== Number(expected)) throw new Error(name + " changed since the plan; run again");
  const library = M.libraryPlaylists[0];
  const files = add.map(pid => {
    const hit = library.fileTracks.whose({persistentID: pid})();
    if (hit.length !== 1) throw new Error("local file not in library: " + pid);
    return hit[0];
  });
  // Add the local files before removing any stream, so a failure never drops a song.
  for (const f of files) M.duplicate(f, {to: list});
  let removed = 0;
  for (const t of tracks.slice().reverse()) {
    // Remove only entries that are still streams, so a file track with a planned ID stays.
    if (remove.includes(t.persistentID()) && (t.class() !== "fileTrack" || t.cloudStatus() === "subscription")) {
      t.delete();
      removed++;
    }
  }
  const after = list.tracks.length;
  const ids = after ? list.tracks.persistentID() : [];
  return JSON.stringify({added: files.length, removed: removed, after: after,
    left: ids.filter(x => remove.includes(x)), missing: add.filter(x => !ids.includes(x))});
}"""


def is_stream(entry):
    return entry["kind"] != "fileTrack" or entry["cloud"] == "subscription"


def is_local(entry):
    return (
        entry["kind"] == "fileTrack"
        and entry["cloud"] != "subscription"
        and bool(entry["path"])
        and Path(entry["path"]).is_file()
    )


def same_song(a, b):
    return (
        title_parts(a["title"]) == title_parts(b["title"])
        and bool(artist_keys(a["artist"]) & artist_keys(b["artist"]))
        and abs((a["duration"] or 0) - (b["duration"] or 0))
        <= DURATION_TOLERANCE_SECONDS
    )


def describe(stream, local):
    return {
        "id": stream["id"],
        "artist": stream["artist"],
        "title": stream["title"],
        "local_id": local["id"],
        "local_path": local["path"],
    }


def plan(playlists, library=(), only=None, local=is_local):
    """Per playlist: streams to remove, streams to swap for a library file, and streams to review.

    `library` holds the library's file tracks. Tracks in a set-folder playlist are not candidates.
    """
    set_ids = {
        t["id"] for p in playlists if is_set_folder(p["folder"]) for t in p["tracks"]
    }
    candidates = [f for f in library if f["id"] not in set_ids and local(f)]
    result = []
    for playlist in playlists:
        if is_set_folder(playlist["folder"]) or only and playlist["name"] != only:
            continue
        held = [e for e in playlist["tracks"] if local(e)]
        remove, swap, review, seen = [], [], [], set()
        for entry in playlist["tracks"]:
            if not is_stream(entry) or entry["id"] in seen:
                continue
            seen.add(entry["id"])
            match = next((t for t in held if same_song(entry, t)), None)
            if match:
                remove.append(describe(entry, match))
                continue
            matches = [f for f in candidates if same_song(entry, f)]
            if len(matches) == 1:
                swap.append(describe(entry, matches[0]))
                # A later stream of the same song is then held by the playlist.
                held.append(matches[0])
            elif matches:
                review.append(
                    {
                        "id": entry["id"],
                        "artist": entry["artist"],
                        "title": entry["title"],
                        "local_ids": [f["id"] for f in matches],
                    }
                )
        if remove or swap or review:
            result.append(
                {
                    "playlist": playlist["name"],
                    "persistent_id": playlist["id"],
                    "tracks_before": len(playlist["tracks"]),
                    "remove": remove,
                    "swap": swap,
                    "review": review,
                }
            )
    return result


def snapshot():
    done = subprocess.run(
        ["osascript", "-l", "JavaScript", "-e", SNAPSHOT],
        capture_output=True,
        text=True,
        timeout=600,
    )
    if done.returncode:
        raise ValueError(f"Music request failed: {done.stderr.strip()[-300:]}")
    keys = ("id", "kind", "cloud", "artist", "title", "duration", "path")
    rows, files = json.loads(done.stdout)
    playlists = [
        {
            "id": pid,
            "name": name,
            "folder": folder,
            "tracks": [dict(zip(keys, row, strict=True)) for row in tracks],
        }
        for pid, name, folder, tracks in rows
    ]
    return playlists, [dict(zip(keys, row, strict=True)) for row in files]


def apply_entry(entry):
    remove = sorted({r["id"] for r in entry["remove"] + entry["swap"]})
    add = list(dict.fromkeys(r["local_id"] for r in entry["swap"]))
    done = subprocess.run(
        [
            "osascript",
            "-l",
            "JavaScript",
            "-e",
            APPLY,
            entry["persistent_id"],
            entry["playlist"],
            json.dumps(remove),
            json.dumps(add),
            str(entry["tracks_before"]),
        ],
        capture_output=True,
        text=True,
        timeout=300,
    )
    if done.returncode:
        raise ValueError(f"{entry['playlist']}: {done.stderr.strip()[-300:]}")
    result = json.loads(done.stdout)
    expected = entry["tracks_before"] + result["added"] - result["removed"]
    if result["left"] or result["missing"] or result["after"] != expected:
        raise ValueError(f"{entry['playlist']}: read-back failed: {result}")
    return result


def run(args):
    from enrich import receipt_dir

    playlists, library = snapshot()
    entries = plan(playlists, library, only=args.playlist)
    summary = {
        "playlists": len(entries),
        "remove": sum(len(e["remove"]) for e in entries),
        "swap": sum(len(e["swap"]) for e in entries),
        "review": sum(len(e["review"]) for e in entries),
        "plan": entries,
    }
    entries = [e for e in entries if e["remove"] or e["swap"]]
    if not args.apply or not entries:
        print(json.dumps(summary, ensure_ascii=False, indent=2))
        return
    out = receipt_dir("Prune streams")
    (out / "plan.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2))
    results = []
    for entry in entries:
        results.append({"playlist": entry["playlist"]} | apply_entry(entry))
        (out / "result.json").write_text(
            json.dumps(results, ensure_ascii=False, indent=2)
        )
    print(
        json.dumps(
            {"receipt": str(out), "results": results}, ensure_ascii=False, indent=2
        )
    )
