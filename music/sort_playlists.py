"""Put the top-level Music playlists that hold Spotify playlists back into Spotify order.

queue-fetch can only append a track to a playlist, so after each run the newest imports are at
the end. A playlist layout (see layout.py) can merge several Spotify playlists into one Music
playlist: its order is the pinned sequence, then each source playlist in Spotify order. This command finds the Spotify position of each track from the positions CSV and the
verified ledgers. It rebuilds each playlist that is out of order. Tracks that have no Spotify
position stay in the playlist, after the sorted tracks, in their current relative order.
"""

import csv
import json
import subprocess
import sys
from collections import Counter
from contextlib import ExitStack, contextmanager
from pathlib import Path

from layout import bound_playlists, read_layout, sources
from reconcile import read_ledgers, spotify_uri

# Rewrites one playlist in place, so its persistent ID and cover stay the same. It appends the
# playlist's own entries in the wanted order, then deletes the original block. It never looks
# tracks up in the library, so Apple Music streams and entries that the library does not list
# keep their place. Deleting a track of a user playlist removes it from that playlist only. The
# script stops without a change if the playlist differs from the snapshot the order was planned
# from. `wanted` may hold fewer entries than the playlist: a restore drops the appended copies.
REORDER = """
function run(argv) {
  const [playlistId, name, expected, target, mode] = argv;
  const [planned, wanted] = [JSON.parse(expected), JSON.parse(target)];
  const M = Application("Music");
  const found = M.userPlaylists.whose({persistentID: playlistId})();
  if (found.length !== 1) throw new Error("expected one playlist with ID " + playlistId);
  const list = found[0];
  let parentId = null;
  try { parentId = list.parent.persistentID(); } catch (e) {}
  if (list.name() !== name || list.class() === "folderPlaylist" || list.smart() || parentId)
    throw new Error("destination is not the expected top-level playlist");
  const ids = () => list.tracks().length ? list.tracks.persistentID() : [];
  const before = ids();
  if (JSON.stringify(before) !== JSON.stringify(planned)) throw new Error("playlist changed since the plan; run again");
  const checkPlayback = () => {
    if (M.playerState() === "stopped") return;
    let playingId = null;
    try { playingId = M.currentPlaylist.persistentID(); } catch (e) {}
    if (!playingId || playingId === playlistId) throw new Error("stop Music playback before rewriting this playlist");
  };
  checkPlayback();
  // Pick one unused entry of the current playlist for each wanted ID.
  const used = new Set();
  const picks = wanted.map(pid => {
    const i = planned.findIndex((x, j) => x === pid && !used.has(j));
    if (i < 0) throw new Error("track not in the playlist: " + pid);
    used.add(i);
    return i;
  });
  if (mode === "preview") return JSON.stringify({ready: true});
  if (mode !== "apply") throw new Error("expected preview or apply");
  const library = M.libraryPlaylists[0];
  const libraryBefore = library.tracks.length;
  checkPlayback();
  if (JSON.stringify(ids()) !== JSON.stringify(planned)) throw new Error("playlist changed before the write");
  const entries = list.tracks();
  for (const i of picks) M.duplicate(entries[i], {to: list});
  const all = list.tracks();
  for (let i = planned.length - 1; i >= 0; i--) all[i].delete();
  const after = ids();
  return JSON.stringify({after: after, library_before: libraryBefore, library_after: library.tracks.length});
}
"""


def read_positions(path):
    """Return {playlist: [(position, spotify_uri, music_id)]} from a playlist-positions CSV."""
    with Path(path).expanduser().open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream)
        if not {"playlist", "position", "spotify_uri"} <= set(reader.fieldnames or ()):
            raise ValueError(
                "expected a positions CSV with playlist, position and spotify_uri columns"
            )
        out = {}
        for row in reader:
            uri = spotify_uri(row["spotify_uri"] or "")
            if uri:
                out.setdefault(row["playlist"], []).append(
                    (
                        int(row["position"]),
                        uri,
                        (row.get("music_id") or "").strip().upper() or None,
                    )
                )
    return {name: sorted(rows) for name, rows in out.items()}


def track_ids(positions, links, library):
    """Map each Spotify URI to one Music persistent ID. Skip a URI with no single live track."""
    live = {t["persistent_id"] for t in library["tracks"]}
    by_path = {t["path"]: t["persistent_id"] for t in library["tracks"] if t["path"]}
    ids = {}
    for rows in positions.values():
        for _, uri, music_id in rows:
            found = {music_id} if music_id else set()
            for pid, media_path in links.get(uri, ()):
                found.add(pid or by_path.get(media_path))
            found = {pid for pid in found if pid in live}
            if len(found) == 1:
                ids[uri] = found.pop()
    return ids


def sorted_order(actual, rows, ids, pinned=()):
    """Return the pinned tracks, then the Spotify order of the tracks in `actual`, then the rest."""
    present = set(actual)
    order = [pid for pid in pinned if pid in present]
    for _, uri, _ in rows:
        pid = ids.get(uri)
        if pid in present and pid not in order:
            order.append(pid)
    return order + [pid for pid in actual if pid not in order]


def plan(positions, links, library, layout):
    """Plan each top-level playlist that holds at least one Spotify playlist in `positions`."""
    ids = track_ids(positions, links, library)
    result = []
    for playlist in bound_playlists(library, layout):
        names = [
            name for name in sources(playlist["name"], layout) if name in positions
        ]
        if playlist["folder"] or not names:
            continue
        rows = [row for name in names for row in positions[name]]
        actual = playlist["order"]
        wanted = sorted_order(
            actual, rows, ids, layout["pinned"].get(playlist["name"], ())
        )
        if Counter(actual) != Counter(wanted):
            raise ValueError(
                f"{playlist['name']}: cannot sort a repeated position without losing an occurrence"
            )
        result.append(
            {
                "playlist": playlist["name"],
                "persistent_id": playlist["persistent_id"],
                "status": "in_order" if wanted == actual else "needs_sort",
                "tracks": len(actual),
                "without_position": len(actual)
                - sum(pid in ids.values() for pid in actual),
                "before": actual,
                "after": wanted,
            }
        )
    return result


def reorder(entry, *, apply=True):
    done = subprocess.run(
        [
            "osascript",
            "-l",
            "JavaScript",
            "-e",
            REORDER,
            entry["persistent_id"],
            entry["playlist"],
            json.dumps(entry["before"]),
            json.dumps(entry["after"]),
            "apply" if apply else "preview",
        ],
        capture_output=True,
        text=True,
        timeout=300,
    )
    if done.returncode:
        raise ValueError(f"{entry['playlist']}: {done.stderr.strip()[-300:]}")
    check = json.loads(done.stdout)
    if not apply:
        if check != {"ready": True}:
            raise ValueError(f"{entry['playlist']}: unexpected readiness response")
        return "ready"
    if (
        check["after"] != entry["after"]
        or check["library_before"] != check["library_after"]
    ):
        raise ValueError(f"{entry['playlist']}: read-back does not match")
    return "sorted"


@contextmanager
def exclusive_ledgers(ledgers):
    from queue_fetch import ledger_lock, pending_import

    with ExitStack() as stack:
        for path in sorted({str(Path(p).expanduser().resolve()) for p in ledgers}):
            stack.enter_context(ledger_lock(path))
            if pending_import(path):
                raise ValueError(
                    "resolve the pending Music import before sorting its playlists"
                )
        yield


def check_incomplete_sort(entries, receipts):
    targets = {entry["persistent_id"] for entry in entries}
    for path in receipts.glob("Playlist sort - */sort.json"):
        data = json.loads(path.read_text())
        if data.get("kind") == "music-sort" and any(
            entry["status"] == "applying" and entry["persistent_id"] in targets
            for entry in data["entries"]
        ):
            raise ValueError(
                f"review the interrupted sort before writing these playlists: {path}"
            )


def apply_plan(entries, receipt, ledgers):
    from queue_fetch import write_json

    data = {
        "kind": "music-sort",
        "version": 1,
        "ledgers": [str(Path(p).expanduser().resolve()) for p in ledgers],
        "entries": entries,
    }
    changes = [entry for entry in entries if entry["status"] == "needs_sort"]
    for entry in changes:
        reorder(entry, apply=False)
    write_json(receipt, data)
    print(f"Music sort receipt: {receipt}", file=sys.stderr, flush=True)
    for entry in changes:
        entry["status"] = "applying"
        write_json(receipt, data)
        try:
            entry["status"] = reorder(entry)
        except (ValueError, OSError, subprocess.SubprocessError) as error:
            raise ValueError(f"{error} (sort receipt: {receipt})") from error
        write_json(receipt, data)


def restore_plan(data, library):
    if data.get("kind") != "music-sort" or data.get("version") != 1:
        raise ValueError("not a Music sort receipt")
    entries = [e for e in data["entries"] if e["status"] == "applying"]
    if len(entries) != 1:
        raise ValueError(
            "the receipt must contain exactly one interrupted playlist rewrite"
        )
    entry = entries[0]
    before, intended = entry["before"], entry["after"]
    if Counter(before) != Counter(intended):
        raise ValueError("the sort receipt does not preserve playlist membership")
    matches = [
        p for p in library["playlists"] if p["persistent_id"] == entry["persistent_id"]
    ]
    if (
        len(matches) != 1
        or matches[0]["folder"]
        or matches[0]["name"] != entry["playlist"]
    ):
        raise ValueError(
            "the original top-level playlist no longer matches the receipt"
        )
    current = matches[0]["order"]
    # The rewrite appends the intended order, then deletes the original block from its end.
    states = [before + intended[:k] for k in range(len(intended) + 1)]
    states += [before[:i] + intended for i in range(len(before))]
    if current not in states:
        raise ValueError(
            "playlist order cannot be explained by the interrupted sort; refusing to overwrite edits"
        )
    return entry, entry | {
        "before": current,
        "after": before,
        "status": "original_intact" if current == before else "needs_restore",
    }


def restore(args):
    from queue_fetch import write_json
    from reconcile import snapshot_music

    receipt = Path(args.receipt).expanduser().resolve(strict=True)
    data = json.loads(receipt.read_text())
    with exclusive_ledgers(data.get("ledgers", []) if args.apply else []):
        entry, result = restore_plan(data, snapshot_music())
        if args.apply:
            if result["status"] == "needs_restore":
                reorder(result)
            result["status"] = entry["status"] = "restored"
            write_json(receipt, data)
    print(json.dumps(result, ensure_ascii=False, indent=2))


def run(args):
    from audit import audit
    from enrich import RECEIPTS, receipt_dir
    from reconcile import snapshot_music

    ledgers = args.ledger or []
    receipt = None
    with exclusive_ledgers(ledgers if args.apply else []):
        library = snapshot_music()
        links = read_ledgers(ledgers)
        entries = plan(
            read_positions(args.positions), links, library, read_layout(args.layout)
        )
        if args.apply:
            check_incomplete_sort(entries, RECEIPTS)
        if args.apply and any(e["status"] == "needs_sort" for e in entries):
            receipt = receipt_dir("Playlist sort") / "sort.json"
            apply_plan(entries, receipt, ledgers)
        if args.audit:
            library = snapshot_music() if receipt else library
            report = {
                "playlists": entries,
                "audit": audit(library, links if ledgers else None),
                "receipt": str(receipt) if receipt else None,
            }
        else:
            report = entries
    print(json.dumps(report, ensure_ascii=False, indent=2))
