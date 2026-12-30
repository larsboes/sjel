"""Suggest missing views from the trained apartment's cameras and RoomPlan geometry."""

import argparse
from pathlib import Path

import numpy as np

import combine
import room_capture as rc


def targets(plan, frames):
    """Reuse occupied camera positions, avoiding lines of sight through measured walls."""
    walls, centre, _, _ = combine.layout(plan)
    floor = float(centre[1])
    origins = np.array([f.pose[:3, 3] for f in frames])
    rotations = np.array([f.pose[:3, :3] for f in frames])
    lens = np.array([[f.fx, f.fy, f.cx, f.cy, f.width, f.height] for f in frames])
    candidates = []
    for group in ("windows", "doors", "objects", "walls"):
        for item in plan.get(group, []):
            size = item["dimensions"]
            if group == "walls" and size[0] < 1.5:
                continue
            if group == "objects" and max(size) < 0.55:
                continue
            kind = next(iter(item.get("category", {})), group[:-1])
            aim = np.array(item["transform"][12:15], dtype=float)
            if kind == "table":
                aim[1] += size[1] / 2
            rays = aim - origins
            distance = np.linalg.norm(rays[:, [0, 2]], axis=1)
            clear = np.ones(len(frames), dtype=bool)
            for wall in walls:
                n = wall.axes[:, 2]
                denominator = rays @ n
                t = np.divide(
                    (wall.centre - origins) @ n,
                    denominator,
                    out=np.zeros_like(distance),
                    where=abs(denominator) > 1e-6,
                )
                across = (origins + rays * t[:, None] - wall.centre) @ wall.axes[:, 0]
                clear &= ~((t > 0.02) & (t < 0.96) & (abs(across) < wall.half[0]))
            x, y, z = np.einsum("nij,ni->nj", rotations, rays).T
            fx, fy, cx, cy, w, h = lens.T
            u, v = (
                cx + fx * x / np.maximum(-z, 0.01),
                cy - fy * y / np.maximum(-z, 0.01),
            )
            seen = (
                clear
                & (z < -0.3)
                & (distance < 3.5)
                & (u > w * 0.1)
                & (u < w * 0.9)
                & (v > h * 0.1)
                & (v < h * 0.9)
            )
            # A burst from one direction counts once per height and azimuth sector.
            headings = np.arctan2(rays[:, 0], rays[:, 2])
            sectors = np.rint(headings / (np.pi / 4)).astype(int) % 8
            observed = set(
                zip(sectors[seen], origins[seen, 1] - floor > 1.25, strict=True)
            )
            options = []
            old = rays[seen] / np.linalg.norm(rays[seen], axis=1)[:, None]
            for i in np.flatnonzero(clear & (distance >= 1.0) & (distance <= 2.6)):
                for height in (1.05, 1.55):
                    if (sectors[i], height > 1.25) in observed:
                        continue
                    stand = origins[i].copy()
                    stand[1] = floor + height
                    if len(old):
                        direction = (aim - stand) / np.linalg.norm(aim - stand)
                        gap = float(
                            np.degrees(
                                np.arccos(np.clip(np.max(old @ direction), -1, 1))
                            )
                        )
                    else:
                        gap = 90.0
                    if gap >= 14:
                        options.append(
                            (min(gap, 65) - 10 * abs(distance[i] - 1.6), stand)
                        )
            if options:
                score, stand = max(options, key=lambda o: o[0])
                candidates.append(
                    (
                        len(observed),
                        -score,
                        dict(
                            label=kind,
                            stand=stand.round(3).tolist(),
                            aim=aim.round(3).tolist(),
                            angles=len(observed),
                        ),
                    )
                )
    selected = []
    for _, _, target in sorted(candidates, key=lambda row: row[:2]):
        if any(
            t["label"] == target["label"]
            or np.linalg.norm(np.subtract(t["aim"], target["aim"])) < 0.55
            for t in selected
        ):
            continue
        selected.append(target)
    return floor, selected


def make(folder: Path, scans: Path):
    merge = rc.read_json(folder / "merge.json")
    scan = scans / folder.name
    if not rc.splat_manifest(folder) or merge != rc.read_json(scan / "merge.json"):
        raise rc.CaptureError(
            "Use a trained combined scan with matching merge records."
        )
    primary = rc.child(scans, merge["primary"])
    original = rc.child(folder.parent, primary.name)
    world = primary / "worldmap.arworldmap"
    if not world.is_file() or world.is_symlink():
        raise rc.CaptureError("The reference scan needs a saved AR map.")
    capture = rc.verify_room(original)
    if (
        not capture.get("has_depth")
        or rc.digest(original / "capture.json")
        != merge["combined_inputs"][primary.name]["capture"][0]
    ):
        raise rc.CaptureError("The reference capture changed.")
    path = (
        scan / "structure.json"
        if (scan / "structure.json").is_file()
        else scan / "room.json"
    )
    floor, suggestions = targets(rc.read_json(path), rc.read_frames(folder))
    guide = dict(
        format="sjel-walk/1",
        source=folder.name,
        primary=primary.name,
        worldHash=rc.digest(world),
        floor=floor,
        targets=suggestions,
        roomFromMap=capture["room_from_capture"],
    )
    if (scan / "walk-guide.json").is_file() and rc.read_json(
        scan / "walk-guide.json"
    ) == guide:
        return guide
    rc.write_json(scan / "walk-guide.json", guide)
    return guide


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("flat")
    parser.add_argument("stamp")
    args = parser.parse_args()
    rc.take_build_slot(__file__)
    base = rc.child(rc.captures_root() / "Rooms", args.flat)
    scans = rc.child(rc.vault_root() / "Areas/Housing", args.flat) / "Scans"
    try:
        result = make(rc.child(base, args.stamp), scans)
        print(f"Prepared {len(result['targets'])} suggested views.")
    except (rc.CaptureError, OSError) as exc:
        parser.error(str(exc))
