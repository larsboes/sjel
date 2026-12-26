"""Report library problems in Music without changing anything."""

from collections import defaultdict
from pathlib import Path

from reconcile import DURATION_TOLERANCE_SECONDS, artist_keys, base_title, is_set_folder


def audit(library, ledger_links=None):
    """Find possible duplicate songs, tracks in no playlist, and tracks with no local file.

    Tracks in the set folder are independent of the individual songs, so they are never
    duplicate candidates. Two cuts of one song in two sets are not a duplicate.
    """
    member = defaultdict(list)
    set_ids = set()
    for playlist in library["playlists"]:
        for pid in playlist["order"]:
            member[pid].append(playlist["name"])
            if is_set_folder(playlist.get("folder") or ""):
                set_ids.add(pid)
    groups = defaultdict(list)
    for track in library["tracks"]:
        if track["persistent_id"] not in set_ids:
            groups[base_title(track["title"])].append(track)
    duplicates = []
    for tracks in groups.values():
        seen = set()
        for i, a in enumerate(tracks):
            same = [
                b
                for b in tracks[i + 1 :]
                if b["persistent_id"] not in seen
                and artist_keys(a["artist"]) & artist_keys(b["artist"])
                and abs((a["duration_seconds"] or 0) - (b["duration_seconds"] or 0))
                <= DURATION_TOLERANCE_SECONDS
            ]
            if same:
                group = [a, *same]
                seen.update(t["persistent_id"] for t in group)
                duplicates.append(
                    [t | {"playlists": member[t["persistent_id"]]} for t in group]
                )
    missing_file = [
        t for t in library["tracks"] if not t["path"] or not Path(t["path"]).is_file()
    ]
    report = {
        "tracks": len(library["tracks"]),
        "set_tracks": len(set_ids),
        "possible_duplicates": duplicates,
        "in_no_playlist": [
            t for t in library["tracks"] if not member[t["persistent_id"]]
        ],
        "missing_file": missing_file,
    }
    if ledger_links is not None:
        missing_ids = {t["persistent_id"] for t in missing_file}
        local = [t for t in library["tracks"] if t["persistent_id"] not in missing_ids]
        local_ids = {t["persistent_id"] for t in local}
        local_paths = {t["path"] for t in local}
        report["ledger_without_local_file"] = [
            uri
            for uri, links in sorted(ledger_links.items())
            if not any(
                pid in local_ids if pid else path in local_paths for pid, path in links
            )
        ]
    return report
