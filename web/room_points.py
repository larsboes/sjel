"""What the LiDAR points of a room capture say about its furniture: which way a sofa looks, and the colour of a piece.

`send-scans` and `render-room` use it. The points stay on this Mac.
"""

from __future__ import annotations

import json
import math
import struct
from pathlib import Path
from statistics import median

# How a PLY file names its numbers, as `struct` reads them.
NUMBERS = {"float": "f", "float32": "f", "double": "d", "uchar": "B", "uint8": "B"}
# Points so many metres outside the measured box still belong to the piece.
EDGE = 0.05
# Below this height a point can be the floor or a rug.
ABOVE_FLOOR = 0.15
# The end of a sofa: the outer part of its depth, without its arms.
END, WITHOUT_ARMS = 0.3, 0.3
# Require a clear rise from the seat to the back before choosing a direction.
BACK_RISES = 0.15
FEWEST = 20

Point = tuple[float, ...]


def read_points(capture: Path) -> list[Point]:
    """x, y, z in metres of the scan, then red, green and blue from 0 to 1. Empty without a readable file."""
    try:
        room = json.loads((capture / "capture.json").read_text())["room_from_capture"]
        raw = (capture / "points.ply").read_bytes()
        start = raw.index(b"end_header\n") + len(b"end_header\n")
        head = [line.split() for line in raw[:start].decode("ascii").splitlines()]
        count = next(int(line[2]) for line in head if line[:2] == ["element", "vertex"])
        fields = [line[1:] for line in head if line[:1] == ["property"]]
        if ["format", "binary_little_endian", "1.0"] not in head:
            return []
        row = struct.Struct("<" + "".join(NUMBERS[kind] for kind, _ in fields))
        names = [name for _, name in fields]
        x, y, z, *colour = (
            names.index(n) for n in ("x", "y", "z", "red", "green", "blue")
        )
        # `room` is stored column by column.
        return [
            (
                *(
                    room[r] * p[x]
                    + room[4 + r] * p[y]
                    + room[8 + r] * p[z]
                    + room[12 + r]
                    for r in range(3)
                ),
                *(p[c] / 255 for c in colour),
            )
            for p in row.iter_unpack(raw[start : start + count * row.size])
        ]
    except (
        OSError,
        ValueError,
        KeyError,
        IndexError,
        TypeError,
        StopIteration,
        struct.error,
    ):
        return []


def points_of(points: list[Point], size: list[float], place: list[float]) -> list:
    """The points of one piece: across its width, along its depth, above its base, and the point itself.

    `size` is width, height and depth. `place` is its matrix in the scan, column by column.
    """
    (width, height, depth), length = size, math.hypot(place[0], place[2])
    cos, sin = place[0] / length, place[2] / length
    half, base = math.hypot(width, depth) / 2 + EDGE, place[13] - height / 2
    found = []
    for p in points:
        dx, dz = p[0] - place[12], p[2] - place[14]
        if abs(dx) > half or abs(dz) > half:
            continue
        across, along, above = dx * cos + dz * sin, dz * cos - dx * sin, p[1] - base
        if (
            abs(across) < width / 2 + EDGE
            and abs(along) < depth / 2 + EDGE
            and 0 <= above < height + EDGE
        ):
            found.append((across, along, above, p))
    return found


def placed(scan: dict) -> list[tuple[dict, list[float]]]:
    """Each measured piece of an upload of `send-scans` with its matrix."""
    plan = scan["plan"]
    parts = plan.get("rooms") or []
    found = plan.get("objects") or [o for p in parts for o in p.get("objects") or []]
    places = {o["identifier"]: o["transform"] for o in found if "identifier" in o}
    return [
        (o, places[o["source_id"]])
        for o in scan["objects"]["objects"]
        if o.get("source_id") in places
    ]


def find_fronts(points: list[Point], scan: dict) -> dict[str, dict[str, int]]:
    """The front of each sofa whose back is clearly higher than its seat, as a step along its width and depth."""
    fronts = {}
    for piece, place in placed(scan):
        if "sofa" not in piece["category"].lower():
            continue
        width, _, depth = piece["dimensions_m"]
        if not width or not depth:
            continue
        ends: dict[int, list[float]] = {-1: [], 1: []}
        for across, along, above, _ in points_of(points, piece["dimensions_m"], place):
            if (
                above > ABOVE_FLOOR
                and abs(across) < WITHOUT_ARMS * width
                and abs(along) > END * depth
            ):
                ends[1 if along > 0 else -1].append(above)
        if min(map(len, ends.values())) < FEWEST:
            continue
        rise = median(ends[-1]) - median(ends[1])
        if abs(rise) >= BACK_RISES:
            fronts[piece["id"]] = {"x": 0, "y": 1 if rise > 0 else -1}
    return fronts
