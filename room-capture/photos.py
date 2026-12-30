"""Turn ordinary photos of a scanned flat into a room capture: find the cameras with COLMAP, then place them in the scan."""

from __future__ import annotations

import json
import math
import re
import shutil
import subprocess
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

import registration
import splats as gs

WORK_SIDE = 2400
MATCH_SIDE = 1600
FEATURES = 2048
THREADS = 4
# Photos in walking order overlap with their neighbours. Every LOOP_STEP-th photo is also compared with every other
# one of these, which closes the walk without comparing all pairs.
NEIGHBOURS = 8
LOOP_STEP = 3
FILM_DIAGONAL_MM = 43.267
SRGB = "/System/Library/ColorSync/Profiles/sRGB Profile.icc"
# Longer handheld exposures indoors often introduce motion blur.
MAX_EXPOSURE_S = 1 / 30
# Below these values the position in the scan is a guess.
MIN_NEAR = 0.25
MIN_INSIDE = 0.9
MIN_WALLS = 4
MAX_RUNNER_UP = 0.8


class PhotoError(Exception):
    pass


def tool(*command: object, log: Path | None = None) -> str:
    try:
        done = subprocess.run(
            [str(c) for c in command], capture_output=True, text=True, check=False
        )
    except FileNotFoundError:
        raise PhotoError(
            f"{command[0]} is not installed. Use: brew install colmap exiftool imagemagick"
        ) from None
    if log:
        with log.open("a") as file:
            file.write(done.stdout + done.stderr)
    if done.returncode:
        last = (done.stderr or done.stdout).strip().splitlines()[-1:] or ["no message"]
        raise PhotoError(f"{command[0]} {command[1]} failed: {last[0]}")
    return done.stdout


def read_photos(paths: list[Path]) -> list[dict]:
    """Return the photos in the order of the walk, with one lens group for each camera."""
    fields = [
        "-FocalLength",
        "-FocalLengthIn35mmFormat",
        "-ImageWidth",
        "-ImageHeight",
        "-ExposureTime",
        "-ISO",
    ]
    rows = json.loads(
        tool(
            "exiftool",
            "-json",
            "-n",
            "-DateTimeOriginal",
            "-SubSecTimeOriginal",
            *fields,
            *paths,
        )
    )
    photos = []
    for row in rows:
        focal = row.get("FocalLengthIn35mmFormat")
        if not focal:
            raise PhotoError(f"{Path(row['SourceFile']).name} has no focal length")
        size = sorted((row["ImageWidth"], row["ImageHeight"]))
        exposure = row.get("ExposureTime")
        iso = row.get("ISO")
        photos.append(
            {
                "path": Path(row["SourceFile"]),
                "time": f"{row.get('DateTimeOriginal', '')}.{row.get('SubSecTimeOriginal', 0)}",
                "focal": float(focal),
                "lens": f"{row.get('FocalLength')}-{focal}-{size[1]}x{size[0]}",
                "exposure_s": float(exposure) if exposure else None,
                "iso": int(iso) if iso else None,
            }
        )
    return sorted(photos, key=lambda p: (p["time"], p["path"].name))


def filter_photos(
    photos: list[dict],
    *,
    max_exposure: float | None = None,
    single_lens: bool = False,
) -> tuple[list[dict], list[str], dict]:
    """Inspect exposure and lens mix, optionally dropping slow or secondary-lens frames."""
    lens_counts: dict[str, int] = {}
    for p in photos:
        lens_counts[p["lens"]] = lens_counts.get(p["lens"], 0) + 1
    slow_threshold = max_exposure if max_exposure is not None else MAX_EXPOSURE_S
    slow_count = sum(
        1
        for p in photos
        if p.get("exposure_s") is not None and p["exposure_s"] > slow_threshold
    )
    warnings: list[str] = []
    kept = list(photos)
    dropped_other_lens = 0
    dropped_slow = 0

    if single_lens and len(lens_counts) > 1:
        dominant = max(lens_counts, key=lambda k: lens_counts[k])
        before = len(kept)
        kept = [p for p in kept if p["lens"] == dominant]
        dropped_other_lens = before - len(kept)
    elif len(lens_counts) > 1:
        warnings.append(
            f"Mixed lenses or image sizes detected ({len(lens_counts)} groups). "
            "Use --single-lens to keep only the dominant lens."
        )

    if max_exposure is not None:
        before = len(kept)
        kept = [
            p
            for p in kept
            if p.get("exposure_s") is None or p["exposure_s"] <= max_exposure
        ]
        dropped_slow = before - len(kept)
    elif slow_count > 0:
        warnings.append(
            f"{slow_count} photos have exposure slower than 1/{round(1 / slow_threshold)}s "
            "and may add motion blur. Use --max-exposure to drop them."
        )

    if len(kept) < 3:
        raise PhotoError(
            f"Only {len(kept)} photos remain after filtering; need at least 3."
        )
    quality = {
        "total": len(photos),
        "kept": len(kept),
        "lens_groups": len(lens_counts),
        "slow_exposure": slow_count,
        "dropped_other_lens": dropped_other_lens,
        "dropped_slow": dropped_slow,
    }
    return kept, warnings, quality


def convert(photo: dict, images: Path) -> str:
    """Write an upright sRGB copy without metadata, and return its name in the COLMAP database."""
    name = f"{photo['lens']}/{photo['path'].stem}.jpg"
    target = images / name
    if not target.is_file():
        target.parent.mkdir(parents=True, exist_ok=True)
        part = target.with_suffix(".part.jpg")
        tool(
            "sips",
            "-s",
            "format",
            "jpeg",
            "-s",
            "formatOptions",
            "95",
            "-m",
            SRGB,
            "-Z",
            WORK_SIDE,
            photo["path"],
            "--out",
            part,
        )
        tool("mogrify", "-auto-orient", "-strip", "-quality", "95", part)
        part.replace(target)
    return name


def pairs(count: int) -> list[tuple[int, int]]:
    return [
        (i, j)
        for i in range(count)
        for j in range(i + 1, count)
        if j - i <= NEIGHBOURS or i % LOOP_STEP == j % LOOP_STEP == 0
    ]


def solve(
    photos: list[dict], names: list[str], work: Path, report: Callable[..., None]
) -> Path:
    """Run COLMAP and return the largest model."""
    # A solve takes minutes. Reuse it when only the placement in the scan has to run again.
    settings = [names, WORK_SIDE, MATCH_SIDE, FEATURES, NEIGHBOURS, LOOP_STEP]
    done = work / "solved.json"
    if done.is_file():
        saved = json.loads(done.read_text())
        if saved["settings"] == settings and (work / saved["model"]).is_dir():
            return work / saved["model"]
    log, database, sparse = work / "colmap.log", work / "database.db", work / "sparse"
    images = work / "images"
    database.unlink(missing_ok=True)
    shutil.rmtree(sparse, ignore_errors=True)
    sparse.mkdir()
    lenses = sorted({p["lens"] for p in photos})
    for i, lens in enumerate(lenses):
        report("features", i, len(lenses))
        group = [
            (p, n) for p, n in zip(photos, names, strict=True) if p["lens"] == lens
        ]
        listing = work / "group.txt"
        listing.write_text("".join(f"{n}\n" for _, n in group))
        width, height = map(
            int,
            tool(
                "magick", "identify", "-format", "%w %h", images / group[0][1]
            ).split(),
        )
        focal = group[0][0]["focal"] * math.hypot(width, height) / FILM_DIAGONAL_MM
        # A few photos cannot fix the many values of the larger lens model.
        model, lens_values = (
            "OPENCV",
            [focal, focal, width / 2, height / 2, 0, 0, 0, 0],
        )
        if len(group) < 20:
            model, lens_values = "SIMPLE_RADIAL", [focal, width / 2, height / 2, 0]
        tool(
            "colmap",
            "feature_extractor",
            "--database_path",
            database,
            "--image_path",
            images,
            "--image_list_path",
            listing,
            "--ImageReader.single_camera",
            1,
            "--ImageReader.camera_model",
            model,
            "--ImageReader.camera_params",
            ",".join(map(str, lens_values)),
            "--FeatureExtraction.type",
            "ALIKED_N16ROT",
            "--FeatureExtraction.use_gpu",
            0,
            "--FeatureExtraction.max_image_size",
            MATCH_SIDE,
            "--FeatureExtraction.num_threads",
            THREADS,
            "--AlikedExtraction.max_num_features",
            FEATURES,
            log=log,
        )
    listing = work / "pairs.txt"
    listing.write_text(
        "".join(f"{names[i]} {names[j]}\n" for i, j in pairs(len(names)))
    )
    report("match", 0, 1)
    tool(
        "colmap",
        "matches_importer",
        "--database_path",
        database,
        "--match_list_path",
        listing,
        "--match_type",
        "pairs",
        "--FeatureMatching.type",
        "ALIKED_LIGHTGLUE",
        "--FeatureMatching.use_gpu",
        0,
        "--FeatureMatching.num_threads",
        THREADS,
        log=log,
    )
    report("cameras", 0, 1)
    tool(
        "colmap",
        "mapper",
        "--database_path",
        database,
        "--image_path",
        images,
        "--output_path",
        sparse,
        "--Mapper.num_threads",
        THREADS,
        log=log,
    )
    models = []
    for path in sorted(sparse.iterdir()):
        text = path.with_name(f"{path.name}-text")
        text.mkdir()
        tool(
            "colmap",
            "model_converter",
            "--input_path",
            path,
            "--output_path",
            text,
            "--output_type",
            "TXT",
            log=log,
        )
        models.append((len(read_cameras(text)), path))
    if not models:
        raise PhotoError("COLMAP could not connect the photos")
    best = max(models)[1]
    done.write_text(
        json.dumps({"settings": settings, "model": str(best.relative_to(work))})
    )
    return best


def rows(path: Path) -> list[str]:
    return [line for line in path.read_text().splitlines() if not line.startswith("#")]


def read_cameras(model: Path) -> list[tuple[str, int, np.ndarray]]:
    """Return name, camera and camera-to-world matrix (x right, y up, z back) of each photo, sorted by file name."""
    result = []
    for line in rows(model / "images.txt")[::2]:
        part = line.split(maxsplit=9)
        turn = gs.matrices_from_quats(np.array([part[1:5]], dtype=np.float64))[0]
        pose = np.eye(4)
        pose[:3, :3] = turn.T @ np.diag([1, -1, -1])
        pose[:3, 3] = -turn.T @ np.array(part[5:8], dtype=np.float64)
        result.append((part[9], int(part[8]), pose))
    return sorted(result, key=lambda r: r[0].rsplit("/", 1)[-1])


def tracked_points(model: Path):
    for line in rows(model / "points3D.txt"):
        part = line.split()
        if len(part) >= 8 + 2 * 3 and float(part[7]) < 2:
            yield part


def point_tracks(model: Path) -> list[list[int]]:
    by_name = sorted(
        rows(model / "images.txt")[::2], key=lambda l: Path(l.split(maxsplit=9)[9]).name
    )
    indices = {line.split()[0]: i for i, line in enumerate(by_name)}
    return [sorted({indices[k] for k in part[8::2]}) for part in tracked_points(model)]


def read_points(model: Path) -> tuple[np.ndarray, np.ndarray]:
    """Return points seen in three or more photos with a small error."""
    xyz, rgb = [], []
    for part in tracked_points(model):
        xyz.append(part[1:4])
        rgb.append(part[4:7])
    return np.array(xyz, np.float64).reshape(-1, 3), np.array(rgb, np.uint8).reshape(
        -1, 3
    )


def build(
    model: Path,
    work: Path,
    scan: dict,
    flat: str,
    stamp: str,
    device: str,
    target: Path,
) -> dict:
    """Write the capture folder of a solved model and return how well it fits the scan."""
    text = model.with_name(f"{model.name}-text")
    cameras = read_cameras(text)
    xyz, rgb = read_points(text)
    try:
        fit = registration.register(xyz, np.stack([c[2] for c in cameras]), scan)
    except ValueError as error:
        raise PhotoError(f"The photos do not fit the scan: {error}") from None
    scale, turn, shift = gs.split_similarity(fit.matrix)
    flatwork = work / "undistorted"
    shutil.rmtree(flatwork, ignore_errors=True)
    tool(
        "colmap",
        "image_undistorter",
        "--image_path",
        work / "images",
        "--input_path",
        model,
        "--output_path",
        flatwork,
        "--output_type",
        "COLMAP",
        log=work / "colmap.log",
    )
    tool(
        "colmap",
        "model_converter",
        "--input_path",
        flatwork / "sparse",
        "--output_path",
        flatwork / "sparse",
        "--output_type",
        "TXT",
        log=work / "colmap.log",
    )
    lenses = {}
    for line in rows(flatwork / "sparse/cameras.txt"):
        part = line.split()
        if part[1] != "PINHOLE":
            raise PhotoError(f"Unexpected camera model {part[1]}")
        lenses[int(part[0])] = [float(v) for v in part[2:]]
    stage = target.with_name(f".{target.name}.part")
    shutil.rmtree(stage, ignore_errors=True)
    (stage / "images").mkdir(parents=True)
    frames = []
    for i, (name, camera, pose) in enumerate(cameras):
        file = f"images/{i:04d}-{Path(name).name}"
        shutil.copyfile(flatwork / "images" / name, stage / file)
        room = np.eye(4)
        room[:3, :3] = turn @ pose[:3, :3]
        room[:3, 3] = scale * turn @ pose[:3, 3] + shift
        w, h, fx, fy, cx, cy = lenses[camera]
        frames.append(
            {
                "file_path": file,
                "transform_matrix": room.tolist(),
                "fl_x": fx,
                "fl_y": fy,
                "cx": cx,
                "cy": cy,
                "w": int(w),
                "h": int(h),
            }
        )
    gs.write_points(
        stage / "points.ply", xyz @ fit.matrix[:3, :3].T + fit.matrix[:3, 3], rgb
    )
    (stage / "tracks.json").write_text(json.dumps({"tracks": point_tracks(text)}))
    (stage / "transforms.json").write_text(json.dumps({"frames": frames}, indent=1))
    identity = np.eye(4).ravel().tolist()
    (stage / "capture.json").write_text(
        json.dumps(
            {
                "format": "sjel-room-capture/1",
                "flat": flat,
                "stamp": stamp,
                "device": device,
                "frame_count": len(frames),
                "has_depth": False,
                "room_from_capture": identity,
            },
            indent=1,
        )
    )
    warnings = []
    if (
        fit.near < MIN_NEAR
        or fit.inside < MIN_INSIDE
        or fit.walls < MIN_WALLS
        or fit.runner_up > MAX_RUNNER_UP
    ):
        warnings.append(
            "The position in the scan is uncertain. Compare the splat with the room model in the Both view."
        )
    target.parent.mkdir(parents=True, exist_ok=True)
    stage.rename(target)
    return {
        "photos_placed": len(frames),
        "seed_points": len(xyz),
        "points_near_walls": round(fit.near, 2),
        "median_distance_m": round(fit.median_m, 3),
        "cameras_inside": round(fit.inside, 2),
        "walls_matched": fit.walls,
        "second_best_position": round(fit.runner_up, 2),
        "path": str(target),
        "warnings": warnings,
    }


def unplaced(names: list[str], model: Path) -> list[str]:
    placed = {c[0] for c in read_cameras(model.with_name(f"{model.name}-text"))}
    return [
        re.sub(r"\.jpg$", "", n.rsplit("/", 1)[-1]) for n in names if n not in placed
    ]


def import_photos(
    paths: list[Path],
    scan: Path,
    flat: str,
    stamp: str,
    target: Path,
    work: Path,
    report: Callable[..., None],
    *,
    max_exposure: float | None = None,
    single_lens: bool = False,
) -> dict:
    """Write `target`, a room capture that `check` and `train` read like one from the iPhone app."""
    if target.exists():
        raise PhotoError(f"{target} already exists. Move it away first.")
    model = next(
        (p for p in (scan / "structure.json", scan / "room.json") if p.is_file()), None
    )
    if not model:
        raise PhotoError(f"{scan} has no structure.json or room.json")
    walls = json.loads(model.read_text())
    if not walls.get("walls") or not walls.get("floors"):
        raise PhotoError(f"{model.name} has no walls or no floor")
    work.mkdir(parents=True, exist_ok=True)
    photos, quality_warnings, quality = filter_photos(
        read_photos(paths), max_exposure=max_exposure, single_lens=single_lens
    )
    with ThreadPoolExecutor(THREADS) as pool:
        names = []
        for name in pool.map(lambda p: convert(p, work / "images"), photos):
            names.append(name)
            if len(names) % 10 == 0:
                report("convert", len(names), len(photos))
    if len(set(names)) != len(names):
        raise PhotoError("Two photos have the same name")
    solved = solve(photos, names, work, report)
    report("place", 0, 1)
    result = build(solved, work, walls, flat, stamp, "photos", target)
    return result | {
        "photos_not_placed": unplaced(names, solved),
        "quality": quality,
        "warnings": [*quality_warnings, *result["warnings"]],
    }
