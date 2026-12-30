"""Build a synthetic room capture with known geometry and measure where the splats end up.

uv run --locked python synthetic.py make <root>            write one capture in the iPhone format
uv run --locked python synthetic.py bench <root>           train each trainer on it and measure
uv run --locked python synthetic.py measure <splat.ply>    compare a splat file with the true room

The room is a textured box with four coloured boxes. Its coordinates are the "saved room model".
The capture coordinates differ from them by ROOM_FROM_CAPTURE.
"""

from __future__ import annotations

import argparse
import ctypes
import json
import os
import shutil
import subprocess
import sys
import threading
import time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image

import room_capture as rc
import splats as gs

FLAT, STAMP = "Synthetic-Süd", "2026-01-02_0304"
ROOM_LOW, ROOM_HIGH = np.array([-2.0, -1.2, -2.5]), np.array([2.0, 1.3, 2.5])
BOXES = [  # low corner, high corner, colour
    ([-1.9, -1.2, -2.4], [-1.0, -0.4, -1.6], [0.85, 0.15, 0.15]),
    ([1.1, -1.2, -2.3], [1.8, 0.4, -1.8], [0.15, 0.3, 0.85]),
    ([1.0, -1.2, 1.3], [1.9, -0.7, 2.3], [0.15, 0.7, 0.25]),
    ([-1.8, -1.2, 1.5], [-1.3, 0.0, 2.2], [0.9, 0.75, 0.1]),
]
LIGHT = np.array([0.3, 1.1, -0.2])


def rotation(axis: int, degrees: float) -> np.ndarray:
    c, s = np.cos(np.radians(degrees)), np.sin(np.radians(degrees))
    i, j = (axis + 1) % 3, (axis + 2) % 3
    m = np.eye(3)
    m[i, i], m[i, j], m[j, i], m[j, j] = c, -s, s, c
    return m


def room_from_capture() -> np.ndarray:
    """A turn about all three axes. Real captures only turn about y, which would hide errors."""
    m = np.eye(4)
    m[:3, :3] = rotation(1, 37) @ rotation(0, 12) @ rotation(2, -8)
    m[:3, 3] = [1.2, 0.3, -2.1]
    return m


def texture(points: np.ndarray, base: np.ndarray, seed: np.ndarray) -> np.ndarray:
    """Smooth coloured noise at several scales, so that each surface point looks different."""
    colour = np.array(np.broadcast_to(base, points.shape))
    for k, size in enumerate((1.1, 0.45, 0.19, 0.08)):
        phase = seed[:, None] * 1.7 + np.arange(3) * 2.1 + k
        wave = np.sin(
            points @ np.roll([[1.0, 0.31, 0.77]], k).T * 2 * np.pi / size + phase
        )
        wave = wave * np.sin(
            points @ np.roll([[-0.42, 1.0, 0.63]], k).T * 2 * np.pi / size + phase
        )
        colour = colour + 0.13 * wave
    return colour


def shade(origin: np.ndarray, rays: np.ndarray) -> np.ndarray:
    """Return linear 0-1 colours for unit rays that start inside the room."""
    with np.errstate(divide="ignore", invalid="ignore"):
        walls = np.where(rays > 0, ROOM_HIGH - origin, ROOM_LOW - origin) / rays
        walls[~np.isfinite(walls)] = np.inf
        axis = walls.argmin(axis=1)
        distance = walls.min(axis=1)
        surface = axis * 2 + (np.take_along_axis(rays, axis[:, None], 1)[:, 0] > 0)
        base = np.array([0.62, 0.58, 0.5]) + 0.06 * np.array(
            [[1, 0, -1], [-1, 1, 0], [0, -1, 1], [1, 1, 1], [-1, 0, 1], [0, 1, -1]]
        )
        colour = base[surface]
        for i, (low, high, paint) in enumerate(BOXES):
            a, b = (np.array(low) - origin) / rays, (np.array(high) - origin) / rays
            near, far = np.fmin(a, b), np.fmax(a, b)
            enter, leave = near.max(axis=1), far.min(axis=1)
            hit = (enter > 0) & (enter < leave) & (enter < distance)
            distance = np.where(hit, enter, distance)
            axis = np.where(hit, near.argmax(axis=1), axis)
            surface = np.where(hit, 6 + i, surface)
            colour[hit] = paint
    points = origin + rays * distance[:, None]
    colour = texture(points, colour, surface.astype(float))
    # A highlight that moves with the camera, so that the spherical harmonics have work to do.
    normal = np.zeros_like(rays)
    np.put_along_axis(
        normal, axis[:, None], -np.sign(np.take_along_axis(rays, axis[:, None], 1)), 1
    )
    to_light = LIGHT - points
    to_light /= np.linalg.norm(to_light, axis=1, keepdims=True)
    mirrored = rays - 2 * (rays * normal).sum(1, keepdims=True) * normal
    gloss = np.clip((mirrored * to_light).sum(1), 0, 1) ** 6
    return np.clip(colour + 0.25 * gloss[:, None], 0, 1)


def camera_poses(count: int) -> np.ndarray:
    """Walk three loops through the room, phone upright, and look across, down and up."""
    poses = []
    for i in range(count):
        turn = 2 * np.pi * 3 * i / count
        pitch = np.radians([-28, 2, 22][3 * i // count] + 5 * np.sin(7 * turn))
        place = np.array(
            [0.75 * np.cos(turn), 0.25 + 0.15 * np.sin(3 * turn), 1.1 * np.sin(turn)]
        )
        yaw = turn + np.pi * (0.75 + 0.35 * np.sin(2.3 * turn))
        look = [np.cos(yaw) * np.cos(pitch), np.sin(pitch), np.sin(yaw) * np.cos(pitch)]
        back = -np.array(look)
        right = np.cross([0, 1, 0], back)
        right /= np.linalg.norm(right)
        pose = np.eye(4)
        # The sensor is landscape while the phone is upright, so the image lies on its side.
        pose[:3, :3] = np.stack(
            [right, np.cross(back, right), back], axis=1
        ) @ rotation(2, 90)
        pose[:3, 3] = place
        poses.append(pose)
    return np.stack(poses)


def render(pose: np.ndarray, path: Path, lens: dict) -> None:
    w, h, samples = lens["w"], lens["h"], 2
    u, v = np.meshgrid(
        (np.arange(w * samples) + 0.5) / samples,
        (np.arange(h * samples) + 0.5) / samples,
    )
    rays = np.stack(
        [
            (u - lens["cx"]) / lens["fl_x"],
            -(v - lens["cy"]) / lens["fl_y"],
            -np.ones_like(u),
        ],
        -1,
    ).reshape(-1, 3)
    rays = rays @ pose[:3, :3].T
    rays /= np.linalg.norm(rays, axis=1, keepdims=True)
    image = (
        shade(pose[:3, 3], rays).reshape(h, samples, w, samples, 3).mean(axis=(1, 3))
    )
    Image.fromarray(np.round(image * 255).astype(np.uint8)).save(
        path, quality=95, subsampling=0
    )


def faces() -> list[tuple[int, float, np.ndarray, np.ndarray]]:
    """Return (axis, position, low, high) for each visible face: six of the room, five per box."""
    result = []
    for low, high in [
        (ROOM_LOW, ROOM_HIGH),
        *((np.array(b[0]), np.array(b[1])) for b in BOXES),
    ]:
        for axis in range(3):
            for position in (low[axis], high[axis]):
                if low is ROOM_LOW or not (axis == 1 and position == ROOM_LOW[1]):
                    result.append((axis, float(position), low, high))
    return result


def surface_points(count: int, rng: np.random.Generator) -> np.ndarray:
    parts = faces()
    areas = np.array(
        [np.prod(np.delete(high - low, axis)) for axis, _, low, high in parts]
    )
    points = []
    for n, (axis, position, low, high) in zip(
        rng.multinomial(count, areas / areas.sum()), parts
    ):
        face = rng.uniform(low, high, size=(n, 3))
        face[:, axis] = position
        points.append(face)
    return np.concatenate(points)


def make(root: Path, frames: int = 120, width: int = 960) -> Path:
    """Write the capture. Existing files are replaced."""
    folder = root / "Rooms" / FLAT / STAMP
    (folder / "images").mkdir(parents=True, exist_ok=True)
    height = width * 3 // 4
    # The iPhone writes the lens for each frame, because autofocus changes it. The off-centre
    # principal point shows whether a trainer uses it.
    lenses = [
        {
            "fl_x": width * 0.72 * zoom,
            "fl_y": width * 0.72 * zoom,
            "cx": width * 0.512,
            "cy": height * 0.485,
            "w": width,
            "h": height,
        }
        for zoom in 1 + 0.015 * np.sin(np.arange(frames))
    ]
    poses = camera_poses(frames)
    names = [f"images/frame_{i:05d}.jpg" for i in range(frames)]
    with ProcessPoolExecutor(8) as pool:
        list(pool.map(render, poses, [folder / n for n in names], lenses))
    matrix = room_from_capture()
    capture_from_room = np.linalg.inv(matrix)
    rc.write_json(
        folder / "transforms.json",
        {
            "camera_model": "OPENCV",
            "ply_file_path": "points.ply",
            "frames": [
                {
                    "file_path": n,
                    "transform_matrix": (capture_from_room @ p).tolist(),
                    **lens,
                }
                for n, p, lens in zip(names, poses, lenses)
            ],
        },
    )
    rng = np.random.default_rng(1)
    points = surface_points(40_000, rng)
    noisy = points + rng.normal(scale=0.01, size=points.shape)
    colour = np.full((len(points), 3), 150, np.uint8)
    gs.write_points(
        folder / "points.ply",
        noisy @ capture_from_room[:3, :3].T + capture_from_room[:3, 3],
        colour,
    )
    rc.write_json(
        folder / "capture.json",
        {
            "format": rc.ROOM_FORMAT,
            "flat": FLAT,
            "stamp": STAMP,
            "device": "synthetic",
            "frame_count": frames,
            "has_depth": True,
            "room_from_capture": matrix.T.reshape(-1).tolist(),
            "alignment_error_m": 0,
        },
    )
    return folder


def measure(splats: gs.Splats) -> dict:
    """Compare opaque splats with the true surfaces, in room coordinates."""
    keep = splats.alpha > 0.5
    xyz, scale = splats.xyz[keep], np.exp(splats.log_scale[keep])
    axes = gs.matrices_from_quats(splats.quat[keep])
    distances, offsets, normals = [], [], []
    for axis, position, low, high in faces():
        gap = np.maximum(np.maximum(low - xyz, xyz - high), 0)
        gap[:, axis] = np.abs(xyz[:, axis] - position)
        distances.append(np.linalg.norm(gap, axis=1))
        offsets.append(xyz[:, axis] - position)
        normals.append(axis)
    distances, offsets = np.stack(distances), np.stack(offsets)
    nearest = distances.argmin(axis=0)
    distance = distances.min(axis=0)
    signed = offsets[nearest, np.arange(len(xyz))]
    close = distance < 0.15

    def face_offsets(indices: range) -> list[float]:
        picks = [close & (nearest == i) for i in indices]
        return [
            round(float(np.median(signed[p])) * 100, 2) for p in picks if p.sum() >= 20
        ]

    # The thinnest axis of a flat splat should point along the surface normal.
    ordered = np.sort(scale, axis=1)
    flat = close & (ordered[:, 0] < 0.3 * ordered[:, 1])
    thin = axes[np.arange(len(xyz)), :, scale.argmin(axis=1)]
    along = np.abs(thin[np.arange(len(xyz)), np.array(normals)[nearest]])
    walls, boxes = face_offsets(range(6)), face_offsets(range(6, len(normals)))
    return {
        "opaque_splats": int(keep.sum()),
        "distance_median_cm": round(float(np.median(distance)) * 100, 2),
        "distance_p90_cm": round(float(np.percentile(distance, 90)) * 100, 2),
        "within_5_cm": round(float((distance < 0.05).mean()), 3),
        "wall_offsets_cm": walls,
        "box_face_offsets_cm": boxes,
        "largest_offset_cm": max(map(abs, walls + boxes), default=None),
        "flat_splat_tilt_median_deg": (
            round(
                float(np.degrees(np.arccos(np.clip(np.median(along[flat]), 0, 1)))), 1
            )
            if flat.any()
            else None
        ),
    }


def true_depth(origin: np.ndarray, rays: np.ndarray) -> np.ndarray:
    depth = np.full(len(rays), np.inf)
    for axis, position, low, high in faces():
        with np.errstate(divide="ignore", invalid="ignore"):
            t = (position - origin[axis]) / rays[:, axis]
        hits = origin + rays * t[:, None]
        hits[:, axis] = position
        on_face = ((hits >= low - 1e-9) & (hits <= high + 1e-9)).all(axis=1) & (
            t > 1e-6
        )
        depth = np.where(on_face & (t < depth), t, depth)
    return depth


def drawn_surface(splats: gs.Splats, rays_per_view: int = 40) -> dict:
    """Follow rays through the splats to the depth where half the light is absorbed.

    Splats hidden behind a wall do not count here, unlike in `measure`.
    """
    rng = np.random.default_rng(2)
    axes = gs.matrices_from_quats(splats.quat)
    # Columns are the axes divided by the scale: this maps an offset to standard deviations.
    whiten = axes.transpose(0, 2, 1) / np.exp(splats.log_scale)[:, :, None]
    alpha, errors, left = splats.alpha, [], []
    for pose in camera_poses(120)[:: rc.TEST_EVERY]:
        origin = pose[:3, 3]
        aim = np.stack(
            [*rng.uniform(-0.6, 0.6, (2, rays_per_view)), -np.ones(rays_per_view)], 1
        )
        rays = aim @ pose[:3, :3].T
        rays /= np.linalg.norm(rays, axis=1, keepdims=True)
        start = np.einsum("nij,nj->ni", whiten, origin - splats.xyz)
        for ray, truth in zip(rays, true_depth(origin, rays)):
            step = whiten @ ray
            length = (step * step).sum(1)
            depth = -(start * step).sum(1) / length
            miss = (start * start).sum(1) - depth * depth * length
            hit = np.flatnonzero((depth > 0.05) & (miss < 9))
            hit = hit[np.argsort(depth[hit])]
            light = np.cumprod(1 - alpha[hit] * np.exp(-miss[hit] / 2))
            left.append(light[-1] if len(light) else 1.0)
            if left[-1] < 0.5:
                errors.append(depth[hit[np.argmax(light < 0.5)]] - truth)
    error = np.array(errors) * 100
    return {
        "drawn_depth_error_median_cm": round(float(np.median(np.abs(error))), 2),
        "drawn_depth_error_p90_cm": round(float(np.percentile(np.abs(error), 90)), 2),
        "drawn_depth_bias_cm": round(float(np.median(error)), 2),
        "see_through": round(float(np.mean(left)), 3),
    }


def redraw_psnr(folder: Path, work: Path) -> float:
    """Draw the finished splat.ply from the held-out cameras, all in room coordinates.

    Brush draws both trainers' files here, so this checks positions, rotations, scales, harmonics
    and the file layout with one independent renderer. One step with zero learning rates and no
    noise leaves the splats as they are.
    """
    dataset = work / "dataset"
    frames = rc.prepare_dataset(folder, dataset, rc.MAX_SIDE, lambda *a, **k: None)
    matrix = rc.room_from_capture(rc.room_manifest(folder))
    data = json.loads((dataset / "transforms.json").read_text())
    for entry, frame in zip(data["frames"], frames):
        entry["transform_matrix"] = (matrix @ frame.pose).tolist()
    data["ply_file_path"] = "init.ply"
    rc.write_json(dataset / "transforms.json", data)
    (dataset / "points.ply").unlink()
    (dataset / "init.ply").write_bytes((folder / "splat.ply").read_bytes())
    still = ["--mean-noise-weight", "0"]
    for name in (
        "mean",
        "mean-end",
        "coeffs-dc",
        "opac",
        "scale",
        "scale-end",
        "rotation",
    ):
        still += [f"--lr-{name}", "1e-30"]
    command = rc.brush_command(dataset, work, 1) + still
    rc.BRUSH_CACHE.mkdir(parents=True, exist_ok=True)
    rc.run_trainer(
        command, work / "redraw.log", lambda line: None, None, folder=rc.BRUSH_CACHE
    )
    return rc.held_out_psnr(dataset, work / "eval_1")


# struct rusage_info_v4 is a 16-byte UUID, then 64-bit fields. This one is
# ri_lifetime_max_phys_footprint.
RUSAGE_MAX_FOOTPRINT = 2 + 28


def peak_memory(process: subprocess.Popen) -> dict[str, float]:
    """Watch a process tree and return the largest physical footprint in GB, GPU buffers included."""
    peak = {"gb": 0.0}
    libproc = ctypes.CDLL("/usr/lib/libproc.dylib")

    def tree(pid: int) -> list[int]:
        found = subprocess.run(
            ["pgrep", "-P", str(pid)], capture_output=True, text=True
        ).stdout
        return [pid] + [p for c in found.split() for p in tree(int(c))]

    def watch() -> None:
        while process.poll() is None:
            for pid in tree(process.pid):
                info = (ctypes.c_uint64 * 40)()
                if libproc.proc_pid_rusage(pid, 4, ctypes.byref(info)) == 0:
                    peak["gb"] = max(peak["gb"], info[RUSAGE_MAX_FOOTPRINT] / 1e9)
            time.sleep(0.5)

    threading.Thread(target=watch, daemon=True).start()
    return peak


def bench(root: Path, trainers: list[str], extra: list[str]) -> None:
    folder = root / "Rooms" / FLAT / STAMP
    script = Path(__file__).resolve().with_name("room_capture.py")
    for trainer in trainers:
        command = [sys.executable, str(script), "train", FLAT, STAMP, "--json"]
        start = time.monotonic()
        process = subprocess.Popen(
            [*command, "--trainer", trainer, *extra],
            env=os.environ | {"SJEL_CAPTURES": str(root)},
            stdout=subprocess.PIPE,
            text=True,
        )
        peak = peak_memory(process)
        *events, last = [
            json.loads(line) for line in process.communicate()[0].splitlines()
        ]
        seconds = time.monotonic() - start
        if process.returncode:
            raise SystemExit(f"{trainer}: {last}")
        splats = gs.read_splats(folder / "splat.ply")
        work = root / f"redraw-{trainer}"
        shutil.rmtree(work, ignore_errors=True)
        back = gs.transform_splats(splats, np.linalg.inv(room_from_capture()))
        result = {
            "trainer": last["trainer"],
            "iterations": last["iterations"],
            "wall_s": round(seconds, 1),
            "peak_gb": round(peak["gb"], 2),
            "splats": last["splat_count"],
            "held_out_psnr": last["held_out_psnr"],
            "redraw_psnr": round(redraw_psnr(folder, work), 2),
            **drawn_surface(splats),
            **measure(splats),
            "without_room_from_capture_median_cm": measure(back)["distance_median_cm"],
        }
        print(json.dumps(result, indent=1), flush=True)


def main() -> None:
    top = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawTextHelpFormatter
    )
    commands = top.add_subparsers(dest="command", required=True)
    p = commands.add_parser("make")
    p.add_argument("root", type=Path)
    p.add_argument("--frames", type=int, default=120)
    p.add_argument("--width", type=int, default=960)
    p = commands.add_parser("bench")
    p.add_argument("root", type=Path)
    p.add_argument("--trainer", action="append", choices=rc.TRAINERS)
    p.add_argument("--iterations")
    p.add_argument("--preview", action="store_true")
    p = commands.add_parser("measure")
    p.add_argument("splat", type=Path)
    args = top.parse_args()
    rc.take_build_slot(__file__)
    if "root" in args:
        args.root = args.root.resolve()
    if args.command == "make":
        print(make(args.root, args.frames, args.width))
    elif args.command == "measure":
        splats = gs.read_splats(args.splat)
        print(json.dumps(drawn_surface(splats) | measure(splats), indent=1))
    else:
        extra = ["--iterations", args.iterations] if args.iterations else []
        extra += ["--preview"] if args.preview else []
        bench(args.root, args.trainer or list(rc.TRAINERS), extra)


if __name__ == "__main__":
    main()
