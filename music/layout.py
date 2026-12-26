"""Map Spotify playlist names to the playlists that hold them in Music.

The layout file is private JSON next to the Spotify migration data:

    {"merge": {"Target": ["Spotify name", ...]}, "pinned": {"Target": ["persistent ID", ...]}}

A Spotify playlist that is not in `merge` has a top-level Music playlist with the same name.
`pinned` keeps a hand-made sequence at the start of a target, before the Spotify tracks.
When present, `playlist_ids` limits playlist writes to the specified targets and IDs.
"""

import json
import re
from pathlib import Path

EMPTY = {"merge": {}, "pinned": {}}


def read_layout(path):
    if not path:
        return EMPTY
    data = json.loads(Path(path).expanduser().read_text(encoding="utf-8"))
    merge, pinned = data.get("merge", {}), data.get("pinned", {})
    if not (
        isinstance(merge, dict)
        and all(isinstance(v, list) for v in merge.values())
        and isinstance(pinned, dict)
        and all(isinstance(v, list) for v in pinned.values())
    ):
        raise ValueError(f"{path}: expected merge and pinned maps of lists")
    sources = [name for names in merge.values() for name in names]
    if len(sources) != len(set(sources)):
        raise ValueError(
            f"{path}: a Spotify playlist is merged into more than one target"
        )
    layout = {"merge": merge, "pinned": pinned}
    if "playlist_ids" in data:
        ids = data["playlist_ids"]
        if not isinstance(ids, dict) or any(
            not name.strip()
            or name in sources
            or not isinstance(pid, str)
            or not re.fullmatch(r"[0-9a-fA-F]{16}", pid)
            for name, pid in ids.items()
        ):
            raise ValueError(
                f"{path}: expected playlist_ids from target names to Music persistent IDs"
            )
        ids = {name: pid.upper() for name, pid in ids.items()}
        if len(set(ids.values())) != len(ids):
            raise ValueError(f"{path}: playlist_ids must not repeat an ID")
        layout["playlist_ids"] = ids
    return layout


def target(name, layout):
    """Return the Music playlist that holds the Spotify playlist `name`."""
    for merged, names in layout["merge"].items():
        if name in names:
            return merged
    return name


def sources(name, layout):
    """Return the Spotify playlists, in order, that a Music playlist holds."""
    return layout["merge"].get(name, [name])


def bound_playlists(library, layout):
    """Return the exact bound playlists, or all playlists for a layout without bindings."""
    if "playlist_ids" not in layout:
        return library["playlists"]
    by_id = {p["persistent_id"]: p for p in library["playlists"]}
    selected = []
    for name, pid in layout["playlist_ids"].items():
        playlist = by_id.get(pid)
        if not playlist or playlist["name"] != name or playlist["folder"]:
            raise ValueError(
                f"playlist binding for {name!r} ({pid}) must match a top-level playlist"
            )
        selected.append(playlist)
    return selected


def destinations(playlists, layout):
    """Resolve one queue row to unique target names and their optional bound IDs."""
    names = dict.fromkeys(
        target(name.strip(), layout) for name in playlists.split("|") if name.strip()
    )
    ids = layout.get("playlist_ids")
    if ids is not None:
        for name in names:
            if name not in ids:
                raise ValueError(f"no playlist ID bound for {name!r}")
    return [
        {"name": name, "id": ids[name] if ids is not None else None} for name in names
    ]
