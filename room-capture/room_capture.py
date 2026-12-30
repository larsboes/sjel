"""Pull room and item captures from the iPhone and train a Gaussian splat of a room on this Mac.

The file format is `rooms/Sources/RoomsKit/CaptureFiles.swift`. See README.md.
"""

from __future__ import annotations

import argparse
import contextlib
import fcntl
import hashlib
import io
import json
import math
import os
import re
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import threading
import unicodedata
import urllib.request
from collections.abc import Callable, Iterator
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from datetime import datetime, timedelta
from pathlib import Path

import numpy as np
from PIL import Image, ImageCms

import combine
import photos
import splats as gs

BUNDLE_ID = "io.github.larsboes.sjel"
PHONE_ROOT = "Documents/Captures"
ROOM_FORMAT = "sjel-room-capture/1"
ITEM_FORMAT = "sjel-item-capture/1"
SPLAT_FORMAT = "sjel-room-splat/1"
IMAGE_TYPES = {".jpg", ".jpeg", ".png", ".heic", ".heif", ".dng"}

MSPLAT_VERSION = "1.1.4"
BRUSH_VERSION = "0.3.0"
BRUSH_URL = (
    f"https://github.com/ArthurBrussee/brush/releases/download/v{BRUSH_VERSION}/"
    "brush-app-aarch64-apple-darwin.tar.xz"
)
BRUSH_SHA256 = "65b2631398c839be3c1d4d7160fe2326389dec87830aac0710985e6690a1048c"
BRUSH_FOLDER = Path.home() / ".local/share/brush" / BRUSH_VERSION
BRUSH_LINK = Path.home() / ".local/bin/brush_app"
# Brush saves its GPU tuning in `target/` below the current folder, and reads it on the next run.
BRUSH_CACHE = Path.home() / "Library/Caches/Sjel/brush"
PHOTO_WORK = Path.home() / "Library/Caches/Sjel/room-photos"

MIN_SEED_POINTS = 100
MAX_ALIGNMENT_ERROR_M = 0.05
ITERATIONS = 7000
PREVIEW_ITERATIONS = 2000
REFRESH_LIMIT = 250_000
REFRESH_STEPS = 2400
REFINE_STEPS = 320
TEST_EVERY = 8
MIN_FRAMES = 16
FEW_FRAMES = 60
MAX_SIDE = 1600
PREVIEW_MAX_SIDE = 640
# msplat 1.1.4 keeps every image in memory, measured at 43 bytes per pixel. The GPU shares the memory
# with everything else, so the budget keeps a long walk small.
IMAGE_BYTES_PER_PIXEL = 43
IMAGE_MEMORY_BYTES = 4_000_000_000
# The rest of msplat's peak on the synthetic room: 11 GB in total with one million splats.
MSPLAT_BASE_BYTES = 8_000_000_000
# Brush's peak on the synthetic room was 2.7 GB. Real rooms can need more (estimate).
BRUSH_BYTES = 4_000_000_000
# Stop a training when less than this share of the memory is free.
MIN_FREE_PERCENT = 12
WATCH_SECONDS = 1.0
MAX_SEED_POINTS = 200_000
RANDOM_SEED_POINTS = 30_000
SPARE_DISK_BYTES = 5_000_000_000

STOP_SIGNALS = (signal.SIGINT, signal.SIGTERM)
EXIT_FAILED, EXIT_BUSY, EXIT_NO_PHONE = 1, 3, 4


class CaptureError(Exception):
    code = EXIT_FAILED


class BusyError(CaptureError):
    code = EXIT_BUSY


class WalkError(CaptureError):
    """The saved map or the new geometry failed validation. Retrying cannot fix it."""


class NoPhoneError(CaptureError):
    code = EXIT_NO_PHONE


class NoAppError(CaptureError):
    """The phone answers but has no Sjel app, so it cannot hold captures."""


# --- files and names --------------------------------------------------------


def captures_root() -> Path:
    if override := os.environ.get("SJEL_CAPTURES"):
        return Path(override).expanduser().resolve()
    return Path.home() / "Library/Application Support/Sjel/Captures"


def vault_root() -> Path:
    if override := os.environ.get("SJEL_VAULT"):
        return Path(override).expanduser()
    return Path.home() / "Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault"


def nfc(text: str) -> str:
    return unicodedata.normalize("NFC", text)


def safe_name(name: str) -> str:
    """Return a folder name in NFC. Names come from the phone, so refuse any that is a path."""
    clean = nfc(name)
    if (
        not clean.strip()
        or clean.startswith(".")
        or "/" in clean
        or any(ord(c) < 32 for c in clean)
        or len(clean.encode()) > 255
    ):
        raise CaptureError(f"Unsafe folder name {name!r}")
    return clean


def child(folder: Path, name: str) -> Path:
    """Find a subfolder whatever the Unicode form of its name on disk."""
    clean = safe_name(name)
    if folder.is_dir():
        for entry in folder.iterdir():
            if nfc(entry.name) == clean:
                return entry
    return folder / clean


def subfolders(folder: Path) -> list[Path]:
    if not folder.is_dir():
        return []
    entries = (p for p in folder.iterdir() if p.is_dir() and not p.name.startswith("."))
    return sorted(entries, key=lambda p: nfc(p.name))


def read_json(path: Path) -> dict:
    try:
        data = json.loads(path.read_text())
    except FileNotFoundError:
        raise CaptureError(f"{path.name} is missing in {path.parent}") from None
    except (OSError, ValueError) as error:
        raise CaptureError(f"Cannot read {path}: {error}") from None
    if not isinstance(data, dict):
        raise CaptureError(f"{path} is not a JSON object")
    return data


def write_json(path: Path, data: dict) -> None:
    temp = path.with_name(f".{path.name}.tmp")
    temp.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    temp.replace(path)


@contextlib.contextmanager
def exclusive(root: Path, name: str, message: str) -> Iterator[int]:
    """Hold a lock that ends with the process. A child that inherits the descriptor keeps it."""
    root.mkdir(parents=True, exist_ok=True)
    with (root / f".{name}.lock").open("w") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise BusyError(message) from None
        yield handle.fileno()


# --- captures on this Mac ---------------------------------------------------


@dataclass
class Frame:
    image: Path
    pose: np.ndarray  # camera to world, 4x4
    fx: float
    fy: float
    cx: float
    cy: float
    width: int
    height: int


def room_manifest(folder: Path) -> dict:
    data = read_json(folder / "capture.json")
    if data.get("format") != ROOM_FORMAT:
        raise CaptureError(f"Unsupported capture format {data.get('format')!r}")
    count = data.get("frame_count")
    if not isinstance(count, int) or count < 0:
        raise CaptureError("capture.json has no valid frame_count")
    return data


def item_manifest(folder: Path) -> dict:
    data = read_json(folder / "item.json")
    if data.get("format") != ITEM_FORMAT:
        raise CaptureError(f"Unsupported item format {data.get('format')!r}")
    if not isinstance(data.get("image_count"), int) or data["image_count"] < 0:
        raise CaptureError("item.json has no valid image_count")
    return data


def splat_manifest(folder: Path) -> dict | None:
    try:
        data = read_json(folder / "splat.json")
    except CaptureError:
        return None
    if data.get("format") != SPLAT_FORMAT or not (folder / "splat.ply").is_file():
        return None
    return data


def room_from_capture(manifest: dict) -> np.ndarray:
    """The contract stores the matrix column by column, unlike `transform_matrix`."""
    try:
        matrix = (
            np.array(manifest["room_from_capture"], dtype=np.float64).reshape(4, 4).T
        )
        scale = gs.split_similarity(matrix)[0]
    except (KeyError, TypeError, ValueError) as error:
        raise CaptureError(f"room_from_capture is not valid: {error}") from None
    if abs(scale - 1) > 1e-3:
        raise CaptureError(
            f"room_from_capture has scale {scale:.4f}, but it must be rigid"
        )
    return matrix


def alignment_warnings(manifest: dict) -> list[str]:
    """Return hints only. One trimmed wall raises the error even when the rooms fit."""
    error = manifest.get("alignment_error_m")
    advice = "Compare the splat with the room model in the Both view."
    if (
        not isinstance(error, int | float)
        or isinstance(error, bool)
        or not math.isfinite(error)
        or error < 0
    ):
        return [f"The alignment with the room model is unknown. {advice}"]
    if error > MAX_ALIGNMENT_ERROR_M:
        return [
            f"The worst matched element is {error * 100:.0f} cm from its place in the room model. "
            f"That can be one trimmed wall. {advice}"
        ]
    return []


def read_frames(folder: Path) -> list[Frame]:
    data = read_json(folder / "transforms.json")
    frames = []
    for i, entry in enumerate(data.get("frames") or []):
        try:
            value = {
                k: float(entry.get(k, data.get(k)))
                for k in ("fl_x", "fl_y", "cx", "cy", "w", "h")
            }
            pose = np.array(entry["transform_matrix"], dtype=np.float64)
            image = folder / entry["file_path"]
        except (KeyError, TypeError, ValueError):
            raise CaptureError(
                f"Frame {i} in transforms.json is not complete"
            ) from None
        lens = [
            entry.get(k, data.get(k)) or 0 for k in ("k1", "k2", "k3", "k4", "p1", "p2")
        ]
        if any(lens):
            raise CaptureError(
                "Lens distortion is not supported. ARKit images have none."
            )
        if not image.resolve().is_relative_to(folder.resolve()):
            raise CaptureError(f"Frame {i} points outside the capture")
        if pose.shape != (4, 4) or value["fl_x"] <= 0 or value["fl_y"] <= 0:
            raise CaptureError(f"Frame {i} has no valid camera")
        try:
            scale = gs.split_similarity(pose)[0]
        except ValueError as error:
            raise CaptureError(f"Frame {i}: {error}") from None
        if abs(scale - 1) > 1e-3:
            raise CaptureError(f"Frame {i} has a scaled camera")
        frames.append(
            Frame(
                image,
                pose,
                value["fl_x"],
                value["fl_y"],
                value["cx"],
                value["cy"],
                int(value["w"]),
                int(value["h"]),
            )
        )
    return frames


def verify_room(folder: Path) -> dict:
    """Return the manifest of a complete room capture, or raise."""
    manifest = room_manifest(folder)
    frames = read_frames(folder)
    if len(frames) != manifest["frame_count"]:
        raise CaptureError(
            f"capture.json names {manifest['frame_count']} frames, transforms.json {len(frames)}"
        )
    if missing := sum(not f.image.is_file() for f in frames):
        raise CaptureError(f"{missing} of {len(frames)} images are missing")
    return manifest


def verify_item(folder: Path) -> dict:
    manifest = item_manifest(folder)
    images = folder / "Images"
    found = (
        sum(p.suffix.lower() in IMAGE_TYPES and p.is_file() for p in images.iterdir())
        if images.is_dir()
        else 0
    )
    if found != manifest["image_count"]:
        raise CaptureError(
            f"item.json names {manifest['image_count']} images, {found} are here"
        )
    return manifest


def list_captures(root: Path) -> list[dict]:
    rows = []
    for kind, top, verify in (
        ("room", "Rooms", verify_room),
        ("item", "Items", verify_item),
    ):
        owner = "flat" if kind == "room" else "item"
        for parent in subfolders(root / top):
            for folder in subfolders(parent):
                row = {
                    "kind": kind,
                    owner: nfc(parent.name),
                    "stamp": nfc(folder.name),
                    "path": str(folder),
                }
                try:
                    manifest = verify(folder)
                except CaptureError as error:
                    rows.append(row | {"state": "incomplete", "problem": str(error)})
                    continue
                if kind == "item":
                    row |= {"state": "ready", "image_count": manifest["image_count"]}
                else:
                    splat = splat_manifest(folder)
                    row |= {
                        "state": "trained" if splat else "ready",
                        "frame_count": manifest["frame_count"],
                        "has_depth": manifest.get("has_depth"),
                        "splat": splat,
                    }
                rows.append(row)
    return rows


def find_room(root: Path, flat: str, stamp: str) -> Path:
    folder = child(child(root / "Rooms", flat), stamp)
    if not folder.is_dir():
        raise CaptureError(f"No capture {nfc(flat)} {stamp} in {root / 'Rooms'}")
    return folder


# --- iPhone -----------------------------------------------------------------


class Phone:
    """Reads the app's data container through `xcrun devicectl`. It never writes to the phone."""

    def __init__(self, identifier: str, name: str):
        self.identifier, self.name = identifier, name

    @staticmethod
    def run(*arguments: str, timeout: int = 60) -> dict:
        with tempfile.TemporaryDirectory() as temp:
            report = Path(temp) / "result.json"
            command = ["xcrun", "devicectl", *arguments]
            command += ["--timeout", str(timeout), "--json-output", str(report)]
            done = subprocess.run(command, capture_output=True, text=True)
            try:
                data = json.loads(report.read_text())
            except (OSError, ValueError):
                data = {}
        if done.returncode or data.get("info", {}).get("outcome") != "success":
            lines = [s.strip() for s in done.stderr.splitlines() if s.strip()]
            if any("locked" in s for s in lines):
                raise NoPhoneError("the iPhone is locked. Unlock it and try again.")
            if any("ContainerLookupError" in s for s in lines):
                raise NoAppError("the Sjel app is not installed")
            useful = [s for s in lines if s.startswith("ERROR") or "failed" in s]
            detail = (useful or lines or ["no error message"])[0]
            raise CaptureError(f"devicectl: {detail}")
        return data["result"]

    @classmethod
    def paired(cls) -> list[Phone]:
        return [
            cls(
                d["identifier"],
                d.get("deviceProperties", {}).get("name") or d["identifier"],
            )
            for d in cls.run("list", "devices")["devices"]
            if d.get("hardwareProperties", {}).get("deviceType") == "iPhone"
            and d["hardwareProperties"].get("reality") == "physical"
            and d.get("connectionProperties", {}).get("pairingState") == "paired"
        ]

    def container(self) -> list[str]:
        return [
            "--device",
            self.identifier,
            "--domain-type",
            "appDataContainer",
            "--domain-identifier",
            BUNDLE_ID,
        ]

    def files(self, folder: str, *, recurse: bool) -> list[tuple[str, int]]:
        """Return paths below `folder` with their size in bytes. Folders end with a slash."""
        result = self.run(
            "device",
            "info",
            "files",
            *self.container(),
            "--subdirectory",
            folder,
            "--recurse" if recurse else "--no-recurse",
        )
        return [
            (
                f["relativePath"].rstrip("/")
                + ("/" if f["resources"].get("isDirectory") else ""),
                int(f.get("metadata", {}).get("size") or 0),
            )
            for f in result["files"]
        ]

    def copy(self, folder: str, destination: Path) -> None:
        self.run(
            "device",
            "copy",
            "from",
            *self.container(),
            "--source",
            folder,
            "--destination",
            str(destination),
            timeout=1800,
        )


def complete_on_phone(files: list[tuple[str, int]]) -> dict[tuple[str, str, str], int]:
    """Return {(top, owner, stamp): bytes} for each capture whose manifest exists.

    The names keep the phone's Unicode form, which `devicectl` needs to find them again.
    """
    sizes: dict[tuple[str, ...], int] = {}
    complete = set()
    for path, size in files:
        parts = tuple(path.rstrip("/").split("/"))
        if len(parts) < 4 or path.endswith("/"):
            continue
        sizes[parts[:3]] = sizes.get(parts[:3], 0) + size
        if len(parts) == 4 and (parts[0], parts[3]) in {
            ("Rooms", "capture.json"),
            ("Items", "item.json"),
        }:
            complete.add(parts[:3])
    return {key: sizes[key] for key in sorted(complete)}


def pull_capture(phone: Phone, root: Path, key: tuple[str, str, str], size: int) -> str:
    """Copy one capture beside its final place, verify it, then rename it. Return the outcome."""
    top, owner, stamp = key
    verify = verify_room if top == "Rooms" else verify_item
    parent = child(root / top, owner)
    target = child(parent, stamp)
    if target.exists():
        try:
            verify(target)
        except CaptureError as error:
            raise CaptureError(
                f"{target} exists but is incomplete ({error}). Move it away."
            ) from None
        return "present"
    parent.mkdir(parents=True, exist_ok=True)
    if shutil.disk_usage(parent).free < size + SPARE_DISK_BYTES:
        raise CaptureError(f"Not enough disk space for {size / 1e9:.1f} GB")
    with tempfile.TemporaryDirectory(prefix=".pull-", dir=parent) as temp:
        copied = Path(temp) / "capture"
        phone.copy("/".join([PHONE_ROOT, *key]), copied)
        # devicectl copies the content of a folder. Accept the folder itself too.
        if not any((copied / m).exists() for m in ("capture.json", "item.json")):
            nested = subfolders(copied)
            if len(nested) == 1 and nfc(nested[0].name) == nfc(stamp):
                copied = nested[0]
        if any(p.is_symlink() for p in copied.rglob("*")):
            raise CaptureError("The capture contains a symbolic link")
        manifest = verify(copied)
        named = (
            manifest.get("flat" if top == "Rooms" else "item"),
            manifest.get("stamp"),
        )
        if tuple(nfc(str(n)) for n in named) != (nfc(owner), nfc(stamp)):
            raise CaptureError(
                f"The manifest names {named[0]} {named[1]}, not its folder"
            )
        copied.rename(target)
    return "pulled"


def pull(
    root: Path,
    phones: list[Phone],
    report: Callable[..., None],
    flat: str | None = None,
) -> dict:
    """Pull from each phone. A phone that does not answer is a warning if another one does.

    A phone without the app is not: a second iPhone would add that warning to every pull.
    """
    outcome: dict[str, list] = {
        "pulled": [],
        "present": [],
        "failed": [],
        "unavailable": [],
    }
    without_app = []
    with exclusive(root, "pull", "Another pull is running"):
        for stale in root.glob("*/*/.pull-*"):
            shutil.rmtree(stale)
        for phone in phones:
            try:
                has_root = any(
                    nfc(path) == "Captures/"
                    for path, _ in phone.files("Documents", recurse=False)
                )
                found = complete_on_phone(
                    phone.files(PHONE_ROOT, recurse=True) if has_root else []
                )
            except CaptureError as error:
                skipped = (
                    without_app
                    if isinstance(error, NoAppError)
                    else outcome["unavailable"]
                )
                skipped.append({"device": phone.name, "problem": str(error)})
                continue
            if flat is not None:
                found = {
                    key: size
                    for key, size in found.items()
                    if key[0] == "Rooms" and nfc(key[1]) == nfc(flat)
                }
            for i, (key, size) in enumerate(found.items()):
                row = {"device": phone.name, "path": "/".join(map(nfc, key))}
                report("pull", i, len(found))
                try:
                    outcome[pull_capture(phone, root, key, size)].append(row)
                except (CaptureError, OSError) as error:
                    outcome["failed"].append(row | {"problem": str(error)})
            report("pull", len(found), len(found))
    skipped = outcome["unavailable"] + without_app
    if len(skipped) == len(phones):
        problems = "; ".join(f"{u['device']}: {u['problem']}" for u in skipped)
        raise NoPhoneError(problems or "No iPhone is paired with this Mac")
    return outcome


# --- check ------------------------------------------------------------------


def digest(path: Path) -> str:
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def photo_fits(base, reference, plans, captures, groups, moves):
    if not captures[reference].get("has_depth"):
        return {}
    depth, _ = seed_points(base / reference.name)
    if not len(depth):
        raise CaptureError("The reference has no usable depth points.")
    depth = combine.moved(depth, room_from_capture(captures[reference]))
    fits = {}
    for source in groups:
        if captures[source].get("has_depth"):
            continue
        xyz, _ = seed_points(base / source.name)
        if len(xyz) < 500:
            raise CaptureError(f"Too few points to check the scale of {source.name}.")
        matrix = moves[source] @ room_from_capture(captures[source])
        centres = np.array(
            [s["center"] for s in plans[source].get("sections", [])]
        ).reshape(-1, 3)
        group = None
        track_file = base / source.name / "tracks.json"
        if (
            track_file.is_file()
            and len(groups[source]) == captures[source]["frame_count"]
        ):
            tracks = read_json(track_file)["tracks"]
            if len(tracks) != len(xyz):
                raise CaptureError("The feature tracks do not match the photo points.")
            group = combine.camera_group(tracks, len(groups[source]))
        fit = combine.refine_points(
            combine.moved(xyz, matrix),
            depth,
            combine.moved(centres, moves[source]),
            group,
        )
        if fit["after_m"] > 0.10:
            raise CaptureError(
                f"The photo points from {source.name} still miss the depth scan by over 10 cm at the median."
            )
        fits[source.name] = fit
    return fits


def walk_reference(scan: Path, base: Path) -> Path:
    request = read_json(scan / "walk-request.json")
    if not all(
        isinstance(request.get(k), str)
        and re.fullmatch(r"\d{4}-\d{2}-\d{2}_\d{4}", request[k])
        for k in ("source", "primary")
    ):
        raise WalkError("Invalid guided walk reference.")
    source = child(scan.parent, request["source"])
    primary = child(scan.parent, request["primary"])
    guide = read_json(source / "walk-guide.json")
    seed = base / source.name
    merge = read_json(seed / "merge.json")
    world = primary / "worldmap.arworldmap"
    if not world.is_file():
        raise CaptureError("Wait for the AR map to sync.")
    if (
        guide.get("format") != "sjel-walk/1"
        or not splat_manifest(seed)
        or merge != read_json(source / "merge.json")
        or merge.get("primary") != primary.name
        or any(p.is_symlink() for p in (source, primary, seed, base / primary.name))
        or any(
            request.get(k) != guide[k]
            for k in ("format", "source", "primary", "worldHash")
        )
        or world.is_symlink()
        or digest(world) != guide["worldHash"]
        or digest(base / primary.name / "capture.json")
        != merge["combined_inputs"][primary.name]["capture"][0]
    ):
        raise WalkError("The guided walk does not match the saved apartment.")
    return primary


def combine_rooms(
    base: Path, vault: Path, save: str | None, *, requested: str | None = None
) -> dict:
    """Align the original plans directly to one reference. Never feed an earlier output back in."""
    scans = child(vault / "Areas/Housing", base.name) / "Scans"
    plans, captures, inventory, previous = {}, {}, {}, []
    pending = set()
    incorporated = set()
    for saved in subfolders(base):
        record = saved / "merge.json"
        if record.is_file():
            incorporated.update(read_json(record).get("combined_inputs", {}))
    for source in reversed(subfolders(scans)):
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}(_\d{4})?", source.name):
            continue
        folder = base / source.name
        if (source / "walk-request.json").is_file() and source.name != requested:
            status = source / "walk-status.json"
            state = read_json(status).get("state") if status.is_file() else None
            # Another guided walk may still be on the phone or need a better wall match.
            if source.name not in incorporated and (
                state == "review" or (requested and state not in ("sync", "synced"))
            ):
                pending.add(folder)
                continue
        if (source / "merge.json").is_file() and read_json(source / "merge.json").get(
            "combined_inputs"
        ):
            previous.append(folder)
            continue
        path = next(
            (
                source / n
                for n in ("structure.json", "room.json", "draft.json")
                if (source / n).is_file()
            ),
            None,
        )
        if path is None:
            continue
        plan = read_json(path)
        if path.name == "draft.json":
            plan = combine.from_draft(plan)
        row = inventory[source.name] = {"plan": digest(path)}
        for file in ("objects.json", "labels.json"):
            if (source / file).is_file():
                row[file] = digest(source / file)
        if not plan.get("walls") and not plan.get("floors"):
            row["empty"] = True
            continue
        plans[source] = plan
        if (folder / "capture.json").is_file():
            info = verify_room(folder)
            if info.get("stamp") != folder.name or nfc(info.get("flat", "")) != nfc(
                base.name
            ):
                raise CaptureError("The capture does not match its scan.")
            row["capture"] = [
                digest(folder / file)
                for file in ("capture.json", "transforms.json", "points.ply")
                if (folder / file).is_file()
            ]
            if (folder / "tracks.json").is_file():
                row["tracks"] = digest(folder / "tracks.json")
            captures[source] = info
    missing = [
        p.name
        for p in subfolders(base)
        if (p / "capture.json").is_file()
        and p not in previous
        and p not in pending
        and scans / p.name not in captures
    ]
    if missing:
        raise CaptureError(
            f"Missing scan geometry for {', '.join(missing)}. Wait for the vault to sync."
        )
    if not captures or len(plans) < 2:
        raise CaptureError("Need two plans and at least one complete capture.")
    guided = {}
    for scan in plans:
        request = scan / "walk-request.json"
        if request.is_file():
            guided[scan] = walk_reference(scan, base)
            if scan not in captures or guided[scan] not in captures:
                raise CaptureError(
                    "Wait for the guided photos and reference on the Mac."
                )
            inventory[scan.name]["walk"] = digest(request)
    if requested and scans / requested not in guided:
        raise WalkError("The requested scan has no usable guided outline.")
    reference = next(
        (s for s in captures if s not in guided and captures[s].get("has_depth")), None
    )
    if reference is None:
        if guided:
            raise CaptureError("Missing LiDAR reference for the guided walk.")
        reference = next(iter(captures))
    moves = {reference: np.eye(4)}
    fits = {}
    for source, plan in plans.items():
        if source == reference or source in guided:
            continue
        try:
            moves[source], fit = combine.alignment(plans[reference], plan)
        except (
            ValueError,
            KeyError,
            IndexError,
            TypeError,
            np.linalg.LinAlgError,
        ) as error:
            raise CaptureError(
                f"Cannot fit walls and floors of {source.name}."
            ) from error
        if not (
            fit["within_10cm"] >= 0.80
            and fit["p90_m"] < 0.20
            and fit["margin_m"] >= 0.04
        ):
            raise CaptureError(
                f"The wall fit for {source.name} is weak or ambiguous. Nothing saved."
            )
        fits[source.name] = fit
    for source, anchor in guided.items():
        if anchor not in moves:
            raise CaptureError("The reference must be an original scan.")
        relative = room_from_capture(captures[anchor]) @ np.linalg.inv(
            room_from_capture(captures[source])
        )
        try:
            fits[source.name] = combine.check_walk(
                plans[anchor], plans[source], relative
            )
        except (ValueError, KeyError, TypeError, IndexError) as error:
            raise WalkError(
                "The guided walk does not match the floor and walls. Nothing saved."
            ) from error
        moves[source] = moves[anchor] @ relative
    seen, groups = set(), {}
    # Keep the original camera order. A repeated guided photo cannot take an older frame's place.
    for source in sorted(
        captures, key=lambda s: (s in guided, s.name if s in guided else "")
    ):
        images = []
        for frame in read_frames(base / source.name):
            key = digest(frame.image)
            images.append(key)
            if key not in seen:
                groups.setdefault(source, []).append(frame)
                seen.add(key)
        inventory[source.name]["images"] = hashlib.sha256(
            "".join(images).encode()
        ).hexdigest()
    result = dict(
        primary=reference.name,
        frames=len(seen),
        fits=fits,
        unique_frames={s.name: len(groups.get(s, [])) for s in plans},
        empty=[k for k, v in inventory.items() if v.get("empty")],
    )
    if any(not result["unique_frames"].get(s.name) for s in guided):
        raise WalkError("A guided walk has no distinct photos.")
    reuse = None
    for folder in previous:
        prior = read_json(scans / folder.name / "merge.json")
        for stamp, old in prior["combined_inputs"].items():
            current = inventory.get(stamp, {})
            if (
                not old.keys() - {"empty"} <= current.keys()
                or current.get("empty")
                and not old.get("empty")
                or len(current.get("capture", [])) < len(old.get("capture", []))
            ):
                raise CaptureError(
                    f"An earlier input for {stamp} is missing. Wait for sync or restore the capture."
                )
        if len(seen) < prior.get("frames", 0):
            raise CaptureError(
                "The merge would lose photos. Check the original captures."
            )
        if (
            not reuse
            and prior["combined_inputs"] == inventory
            and prior.get("method") == "tracks/1"
        ):
            if read_json(folder / "merge.json") != prior:
                raise CaptureError(
                    "The two merge records disagree. Check the saved scan."
                )
            verify_room(folder)
            reuse = {"unchanged": folder.name, "photo_fits": prior["photo_fits"]}
    if reuse:
        return result | reuse
    result["photo_fits"] = photo_fits(base, reference, plans, captures, groups, moves)
    if save is None:
        return result
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}_\d{4}", save):
        raise CaptureError("Use a new scan name in YYYY-MM-DD_HHMM format.")
    target, plan = base / save, scans / save
    if any(p.exists() or p.is_symlink() for p in (plan, target)):
        raise CaptureError("That scan or capture already exists.")
    required = sum(f.image.stat().st_size for batch in groups.values() for f in batch)
    if shutil.disk_usage(base).free < SPARE_DISK_BYTES + required:
        raise CaptureError("Not enough space for another capture.")
    record = {
        **result,
        "combined_inputs": inventory,
        "method": "tracks/1",
        "to_primary": {p.name: m.tolist() for p, m in moves.items()},
    }
    for folder in previous + [base / s.name for s in groups]:
        if not splat_manifest(folder):
            continue
        anchor = folder.name
        if folder in previous:
            prior = read_json(folder / "merge.json")
            anchor = prior["primary"]
            if inventory.get(anchor) != prior["combined_inputs"][anchor]:
                continue
        record["seed"] = {
            "stamp": folder.name,
            "anchor": anchor,
            "version": version_id(folder),
        }
        break
    with (
        tempfile.TemporaryDirectory(dir=target.parent, prefix=".combine-") as temp,
        tempfile.TemporaryDirectory(dir=scans, prefix=".combine-") as work,
    ):
        stage, model = Path(temp) / save, Path(work) / save
        model.mkdir()
        (stage / "images").mkdir(parents=True)
        for name in (
            "room.json",
            "room.usdz",
            "structure.json",
            "structure.usdz",
            "labels.json",
        ):
            file = reference / name
            if file.is_file() and not file.is_symlink():
                shutil.copyfile(file, model / name)
        layout = plans[reference]
        listing = read_json(reference / "objects.json")
        additions = {}
        if layout.get("objects"):
            for source, other in plans.items():
                if source == reference or not (source / "objects.json").is_file():
                    continue
                added = combine.fixtures(
                    layout,
                    listing,
                    other,
                    read_json(source / "objects.json")["objects"],
                    moves[source],
                )
                if added:
                    additions[source.name] = added
        labels = {s["label"] for s in layout.get("sections", [])}
        restored = {}
        for source, other in plans.items():
            for section in other.get("sections", []):
                if section["label"] in labels or section.get("story", 0) != layout.get(
                    "story", 0
                ):
                    continue
                centre = combine.moved(np.array(section["center"]), moves[source])
                layout.setdefault("sections", []).append(
                    section | {"center": centre.tolist()}
                )
                labels.add(section["label"])
                restored[section["label"]] = source.name
        record["sections"] = restored
        record["fixtures"] = additions
        write_json(model / "objects.json", listing)
        if additions or restored:
            write_json(
                model
                / (
                    "structure.json"
                    if (model / "structure.json").is_file()
                    else "room.json"
                ),
                layout,
            )
        frames, points, colours = [], [], []
        for source, batch in groups.items():
            folder = base / source.name
            transform = moves[source] @ room_from_capture(captures[source])
            poses = np.array([transform @ frame.pose for frame in batch])
            fit = result["photo_fits"].get(source.name)
            if fit:
                for mask, correction in combine.corrections(len(poses), fit, "cameras"):
                    poses[mask] = correction @ poses[mask]
                    poses[mask, :3, :3] /= gs.split_similarity(correction)[0]
            for frame, pose in zip(batch, poses, strict=True):
                image = f"images/frame_{len(frames):05d}{frame.image.suffix}"
                shutil.copyfile(frame.image, stage / image)
                frames.append(
                    dict(
                        file_path=image,
                        transform_matrix=pose.tolist(),
                        w=frame.width,
                        h=frame.height,
                        fl_x=frame.fx,
                        fl_y=frame.fy,
                        cx=frame.cx,
                        cy=frame.cy,
                    )
                )
            xyz, rgb = seed_points(folder)
            if len(xyz):
                placed = combine.moved(xyz, transform)
                if fit:
                    for mask, correction in combine.corrections(
                        len(placed), fit, "points"
                    ):
                        placed[mask] = combine.moved(placed[mask], correction)
                    if local := fit["local"]:
                        placed = np.delete(placed, local["shared"], axis=0)
                        rgb = np.delete(rgb, local["shared"], axis=0)
                points.append(placed)
                colours.append(rgb)
        transforms = {"frames": frames}
        if points:
            gs.write_points(stage / "points.ply", np.vstack(points), np.vstack(colours))
            transforms["ply_file_path"] = "points.ply"
        write_json(stage / "transforms.json", transforms)
        write_json(
            stage / "capture.json",
            dict(
                format=ROOM_FORMAT,
                flat=base.name,
                stamp=save,
                device="combined",
                frame_count=len(frames),
                has_depth=any(m.get("has_depth") for m in captures.values()),
                room_from_capture=np.eye(4).ravel().tolist(),
                alignment_error_m=max(
                    *(f["max_m"] for f in fits.values()),
                    *(m.get("alignment_error_m") or 0 for m in captures.values()),
                ),
            ),
        )
        verify_room(stage)
        for path in (stage, model):
            write_json(path / "merge.json", record)
        with signals_deferred():
            stage.rename(target)
            try:
                model.rename(plan)
            except OSError:
                target.rename(stage)
                raise
    return result | {"saved": save}


def wall_boxes(path: Path) -> list[tuple[np.ndarray, np.ndarray]]:
    """Return (room to wall matrix, half size) for each wall in a RoomPlan JSON file."""
    walls = []
    for wall in read_json(path).get("walls") or []:
        matrix = np.array(wall["transform"], dtype=np.float64).reshape(4, 4).T
        walls.append(
            (np.linalg.inv(matrix), np.array(wall["dimensions"], dtype=np.float64) / 2)
        )
    return walls


def wall_distances(
    xyz: np.ndarray, walls: list[tuple[np.ndarray, np.ndarray]]
) -> np.ndarray:
    nearest = np.full(len(xyz), np.inf)
    for inverse, half in walls:
        local = xyz @ inverse[:3, :3].T + inverse[:3, 3]
        outside = np.maximum(np.abs(local) - half, 0)
        nearest = np.minimum(nearest, np.linalg.norm(outside, axis=1))
    return nearest


def bounds(xyz: np.ndarray) -> dict:
    low, high = np.percentile(xyz, [1, 99], axis=0)
    return {"low_m": np.round(low, 2).tolist(), "high_m": np.round(high, 2).tolist()}


def check_room(folder: Path, vault: Path) -> dict:
    manifest = verify_room(folder)
    frames = read_frames(folder)
    if not frames:
        raise CaptureError("The capture has no frames")
    matrix = room_from_capture(manifest)
    poses = np.stack([matrix @ f.pose for f in frames])
    cameras, views = poses[:, :3, 3], -poses[:, :3, 2]
    headings = np.degrees(np.arctan2(views[:, 0], views[:, 2])) % 360
    steps = np.linalg.norm(np.diff(cameras, axis=0), axis=1)
    result: dict = {
        "frame_count": len(frames),
        "image_size": [frames[0].width, frames[0].height],
        "path_length_m": round(float(steps.sum()), 2),
        "largest_step_m": round(float(steps.max(initial=0)), 2),
        "camera_bounds": bounds(cameras),
        "headings_covered": round(len(np.unique(headings // 30)) / 12, 2),
    }
    warnings = alignment_warnings(manifest)
    if len(frames) < FEW_FRAMES:
        warnings.append(
            f"Only {len(frames)} frames. A room needs more views from more places."
        )
    if float(np.ptp(cameras, axis=0).max()) < 1:
        warnings.append(
            "The camera moved less than 1 m. The splat will have poor depth."
        )
    if result["headings_covered"] < 0.75:
        warnings.append("The camera did not look in all directions.")
    points = seed_points(folder)[0] @ matrix[:3, :3].T + matrix[:3, 3]
    result["seed_points"] = len(points)
    if len(points):
        result["seed_bounds"] = bounds(points)
    else:
        warnings.append(
            "No seed points. The splat will be worse, and training uses Brush."
        )

    housing = child(vault / "Areas/Housing", folder.parent.name)
    scan = child(housing / "Scans", folder.name)
    model = next(
        (p for p in (scan / "structure.json", scan / "room.json") if p.is_file()), None
    )
    walls = wall_boxes(model) if model else []
    if walls:
        corners = np.array([[x, y, 0] for x in (-1, 1) for y in (-1, 1)])
        outline = np.concatenate(
            [
                (corners * half) @ np.linalg.inv(inverse)[:3, :3].T
                + np.linalg.inv(inverse)[:3, 3]
                for inverse, half in walls
            ]
        )
        inside = (cameras > outline.min(axis=0) - 0.3) & (
            cameras < outline.max(axis=0) + 0.3
        )
        fit = {
            "file": model.name,
            "walls": len(walls),
            "cameras_inside": round(float(inside.all(axis=1).mean()), 2),
        }
        if fit["cameras_inside"] < 0.9:
            warnings.append(
                "Many cameras are outside the scanned walls. The transform may be wrong."
            )
        if len(points):
            distance = wall_distances(points, walls)
            fit["points_within_10_cm"] = round(float((distance < 0.1).mean()), 2)
            if fit["points_within_10_cm"] < 0.1:
                warnings.append("Few seed points lie on the scanned walls.")
        result["scan"] = fit
    else:
        result["scan"] = None
    return result | {"warnings": warnings}


# --- training ---------------------------------------------------------------


def sysctl(name: str) -> int:
    command = ["/usr/sbin/sysctl", "-n", name]
    return int(
        subprocess.run(command, capture_output=True, text=True, check=True).stdout
    )


def free_memory_percent() -> int:
    """Return the share of memory that macOS can give out, as `memory_pressure` shows it."""
    return sysctl("kern.memorystatus_level")


def free_memory() -> int:
    """Return the bytes a trainer can use before `run_trainer` stops it."""
    share = max(0, free_memory_percent() - MIN_FREE_PERCENT)
    return sysctl("hw.memsize") * share // 100


def memory_needed(trainer: str, frames: list[Frame], max_side: int) -> int:
    """Estimate the peak memory of a training."""
    if trainer == "brush":
        return BRUSH_BYTES
    pixels = sum(f.width * f.height for f in frames)
    pixels *= training_size(frames, max_side) ** 2
    # A preview makes far fewer splats (estimate).
    base = MSPLAT_BASE_BYTES // (4 if max_side <= PREVIEW_MAX_SIDE else 1)
    return int(pixels * IMAGE_BYTES_PER_PIXEL) + base


def choose_trainer(
    folder: Path, wanted: str | None, frames: list[Frame], max_side: int
) -> tuple[str, list[str]]:
    """Return a trainer that fits into the free memory, and a warning if that changed the choice."""
    free = free_memory()
    trainer = wanted or default_trainer(folder)
    needed = memory_needed(trainer, frames, max_side)
    if needed <= free:
        return trainer, []
    sizes = (
        f"needs about {needed / 1e9:.0f} GB of memory and {free / 1e9:.0f} GB are free"
    )
    if wanted is None and trainer == "msplat" and BRUSH_BYTES <= free:
        return "brush", [f"Trained with Brush, because msplat {sizes}."]
    raise CaptureError(
        f"{trainer} {sizes}. Close other apps and builds, then try again."
    )


def training_size(frames: list[Frame], max_side: int) -> float:
    """Return the image scale that keeps the longest side and the total memory in bounds."""
    pixels = sum(f.width * f.height for f in frames)
    side = max(max(f.width, f.height) for f in frames)
    memory = math.sqrt(IMAGE_MEMORY_BYTES / (IMAGE_BYTES_PER_PIXEL * pixels))
    return min(1.0, max_side / side, memory)


def load_srgb(path: Path) -> Image.Image:
    """Load the sensor pixels without EXIF rotation: the poses belong to the sensor image."""
    with Image.open(path) as image:
        image.load()
        profile = image.info.get("icc_profile")
        rgb = image.convert("RGB")
    if profile:
        with contextlib.suppress(ImageCms.PyCMSError):
            source = ImageCms.ImageCmsProfile(io.BytesIO(profile))
            rgb = ImageCms.profileToProfile(rgb, source, ImageCms.createProfile("sRGB"))
    return rgb


def seed_points(folder: Path) -> tuple[np.ndarray, np.ndarray]:
    """Return the recorded points in capture coordinates, or none if there are too few."""
    path = folder / "points.ply"
    if path.is_file():
        xyz, rgb = gs.read_points(path)
        if len(xyz) >= MIN_SEED_POINTS:
            return xyz, rgb
    return np.empty((0, 3)), np.empty((0, 3), np.uint8)


def default_trainer(folder: Path) -> str:
    """msplat needs dense seed points to find the walls. Points from photos are too sparse for it."""
    dense = room_manifest(folder).get("has_depth") and len(seed_points(folder)[0])
    return "msplat" if dense else "brush"


def random_points(frames: list[Frame], count: int) -> np.ndarray:
    """Place points 0.5 to 4 m in front of the cameras, for a capture without depth."""
    rng = np.random.default_rng(0)
    pick = rng.integers(len(frames), size=count)
    depth, u, v = (
        rng.uniform(0.5, 4, count),
        rng.uniform(size=count),
        rng.uniform(size=count),
    )
    lens = np.array([[f.width, f.height, f.fx, f.fy, f.cx, f.cy] for f in frames])[pick]
    x = (u * lens[:, 0] - lens[:, 4]) / lens[:, 2]
    y = -(v * lens[:, 1] - lens[:, 5]) / lens[:, 3]
    local = np.stack([x, y, -np.ones(count)], axis=1) * depth[:, None]
    poses = np.stack([f.pose for f in frames])[pick]
    return np.einsum("nij,nj->ni", poses[:, :3, :3], local) + poses[:, :3, 3]


def prepare_dataset(
    folder: Path,
    stage: Path,
    max_side: int,
    report: Callable[..., None],
    *,
    refine: bool = False,
) -> list[Frame]:
    """Write a small dataset that both trainers read the same way.

    Images become sRGB PNG files with sorted names, so view `i` is held out in both trainers when
    `i % TEST_EVERY == 0`.
    """
    frames = read_frames(folder)
    if len(frames) < MIN_FRAMES:
        raise CaptureError(
            f"{len(frames)} frames are too few to train. The minimum is {MIN_FRAMES}."
        )
    scale = training_size(frames, max_side)
    capture = room_manifest(folder)
    matrix = room_from_capture(capture) if refine else np.eye(4)
    (stage / "images").mkdir(parents=True)

    def convert(job: tuple[int, Frame]) -> Frame:
        i, frame = job
        image = load_srgb(frame.image)
        size = (max(1, round(frame.width * scale)), max(1, round(frame.height * scale)))
        if abs(image.width * frame.height - image.height * frame.width) > max(
            image.size
        ):
            raise CaptureError(
                f"{frame.image.name} is {image.size}, not the shape in transforms.json"
            )
        if image.size != size:
            image = image.resize(
                size, Image.Resampling.BOX if scale <= 0.5 else Image.Resampling.LANCZOS
            )
        path = stage / "images" / f"{i:05d}.png"
        image.save(path, compress_level=1)
        sx, sy = size[0] / frame.width, size[1] / frame.height
        return Frame(
            path,
            matrix @ frame.pose,
            frame.fx * sx,
            frame.fy * sy,
            frame.cx * sx,
            frame.cy * sy,
            *size,
        )

    small = []
    workers = 2 if capture.get("device") == "combined" else 4
    with ThreadPoolExecutor(1 if refine else workers) as pool:
        try:
            for i, frame in enumerate(pool.map(convert, enumerate(frames))):
                small.append(frame)
                if i % 20 == 0:
                    report("prepare", i, len(frames))
        finally:
            # After a stop request, do not convert the remaining images first.
            pool.shutdown(cancel_futures=True)
    report("prepare", len(frames), len(frames))

    if refine:
        # Keep the trained positions and harmonics in room coordinates. Move only the cameras.
        shutil.copyfile(folder / "splat.ply", stage / "init.ply")
    else:
        xyz, rgb = seed_points(folder)
        if not len(xyz):
            xyz = random_points(small, RANDOM_SEED_POINTS)
            rgb = np.full((len(xyz), 3), 128, np.uint8)
        elif len(xyz) > MAX_SEED_POINTS:
            pick = np.random.default_rng(0).choice(
                len(xyz), MAX_SEED_POINTS, replace=False
            )
            xyz, rgb = xyz[pick], rgb[pick]
        gs.write_points(stage / "points.ply", xyz, rgb)
    write_json(
        stage / "transforms.json",
        {
            "camera_model": "PINHOLE",
            "ply_file_path": "init.ply" if refine else "points.ply",
            "frames": [
                {
                    "file_path": f"images/{f.image.name}",
                    "transform_matrix": f.pose.tolist(),
                    "fl_x": f.fx,
                    "fl_y": f.fy,
                    "cx": f.cx,
                    "cy": f.cy,
                    "w": f.width,
                    "h": f.height,
                }
                for f in small
            ],
        },
    )
    return small


@contextlib.contextmanager
def stop_after() -> Iterator[None]:
    """Let a stop request wait until a new process is known, so that it cannot run on alone.

    Unlike `signals_deferred`, this blocks no signal, because a new process would inherit the block.
    """
    received: list[int] = []
    previous = {
        number: signal.signal(number, lambda got, _frame: received.append(got))
        for number in STOP_SIGNALS
    }
    try:
        yield
    finally:
        for number, handler in previous.items():
            signal.signal(number, handler)
        if received:
            signal.raise_signal(received[0])


def run_trainer(
    command: list[str],
    log: Path,
    on_line: Callable[[str], None],
    lock: int | None,
    environment: dict[str, str] | None = None,
    folder: Path | None = None,
) -> None:
    """Run a trainer, pass on each line, and stop it when this process stops or memory runs low."""
    process = None
    done, low_memory = threading.Event(), threading.Event()

    def watch() -> None:
        while not done.wait(WATCH_SECONDS):
            if free_memory_percent() < MIN_FREE_PERCENT:
                low_memory.set()
                process.kill()
                return

    watcher = threading.Thread(target=watch, daemon=True)
    try:
        with stop_after():
            process = subprocess.Popen(
                command,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                errors="replace",
                env=os.environ | (environment or {}),
                cwd=folder,
                # A trainer that outlives this process keeps the lock, so no second one starts beside it.
                pass_fds=() if lock is None else (lock,),
            )
        watcher.start()
        with log.open("w") as out:
            for line in process.stdout:
                out.write(line)
                on_line(line)
        code = process.wait()
    finally:
        done.set()
        if process:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
            process.stdout.close()
        if watcher.is_alive():
            watcher.join()
    if code and low_memory.is_set():
        raise CaptureError(
            "Stopped the training, because the Mac ran low on memory. "
            "Close other apps and builds, or use --trainer brush or --preview."
        )
    if code:
        tail = " | ".join(log.read_text().strip().splitlines()[-3:])
        raise CaptureError(f"The trainer stopped with code {code}: {tail}")


@dataclass
class Job:
    dataset: Path
    output: Path
    iterations: int
    preview: bool
    lock: int | None
    report: Callable[..., None]
    refreshing: bool = False

    @property
    def ply(self) -> Path:
        return self.output / "raw.ply"

    @property
    def renders(self) -> Path:
        return self.output / "renders"


def train_msplat(job: Job) -> None:
    def progress(line: str) -> None:
        if match := re.match(r"@(\d+) (\d+)", line):
            job.report("train", int(match[1]), job.iterations, splats=int(match[2]))

    request = {
        "dataset": str(job.dataset),
        "ply": str(job.ply),
        "renders": str(job.renders),
        "iterations": job.iterations,
        "downscales": 1 if job.preview else 0,
        "test_every": TEST_EVERY,
    }
    worker = Path(__file__).resolve().with_name("msplat_worker.py")
    command = [sys.executable, str(worker), json.dumps(request)]
    run_trainer(command, job.output / "trainer.log", progress, job.lock)


def brush_binary() -> Path:
    path = BRUSH_FOLDER / "brush_app"
    if not path.is_file():
        raise CaptureError("Brush is not installed. Run `room_capture.py setup`.")
    return path


def brush_command(dataset: Path, output: Path, iterations: int) -> list[str]:
    return [
        str(brush_binary()),
        str(dataset),
        *("--total-steps", str(iterations)),
        *("--eval-split-every", str(TEST_EVERY)),
        *("--eval-every", str(iterations)),
        "--eval-save-to-disk",
        *("--export-every", str(iterations)),
        *("--export-path", str(output)),
        *("--export-name", "raw.ply"),
    ]


def refine_options(count: int, frozen: bool) -> list[str]:
    """Disable growth, replacement and position noise. A frozen pass only measures the seed."""
    args = [
        "--max-splats",
        str(count),
        "--refine-every",
        str(REFINE_STEPS + 1),
        "--growth-stop-iter",
        "0",
        "--mean-noise-weight",
        "0",
    ]
    rates = {
        "mean": "2e-6",
        "mean-end": "2e-7",
        "coeffs-dc": "5e-4",
        "opac": "2e-3",
        "scale": "1e-3",
        "scale-end": "5e-4",
        "rotation": "2e-4",
    }
    for name, rate in rates.items():
        args.extend([f"--lr-{name}", "1e-30" if frozen else rate])
    return args


def train_brush(job: Job, *, refine_count: int = 0) -> None:
    def progress(line: str) -> None:
        if match := re.search(r"Refine iter (\d+), (\d+) splats", line):
            job.report("train", int(match[1]), job.iterations, splats=int(match[2]))

    command = brush_command(job.dataset, job.output, job.iterations)
    if refine_count:
        command.extend(refine_options(refine_count, job.iterations == 1))
    elif job.refreshing:
        command.extend(
            [
                "--max-splats",
                str(REFRESH_LIMIT),
                "--lr-mean",
                "0.000015",
                "--lr-mean-end",
                "0.000001",
                "--mean-noise-weight",
                "10",
                "--lr-scale",
                "0.004",
                "--lr-scale-end",
                "0.002",
            ]
        )
    log = job.output / "trainer.log"
    BRUSH_CACHE.mkdir(parents=True, exist_ok=True)
    verbose = {"RUST_LOG": "warn,brush_cli=info"}
    if refine_count:
        verbose.update(RAYON_NUM_THREADS="1", TOKIO_WORKER_THREADS="1")
    run_trainer(
        command,
        log,
        progress,
        job.lock,
        verbose,
        BRUSH_CACHE,
    )
    evaluated = job.output / f"eval_{job.iterations}"
    if not job.ply.is_file() or not evaluated.is_dir():
        raise CaptureError("Brush wrote no splat or no held-out views")
    job.renders.rmdir()
    evaluated.rename(job.renders)


TRAINERS = {
    "msplat": (f"msplat {MSPLAT_VERSION}", train_msplat),
    "brush": (f"brush {BRUSH_VERSION}", train_brush),
}


def held_out_psnr(dataset: Path, renders: Path) -> float:
    """Mean PSNR in dB over 8-bit sRGB values, the same for each trainer's own renders."""
    truth = sorted((dataset / "images").iterdir())[::TEST_EVERY]
    values = []
    for path in truth:
        render = renders / path.name
        if not render.is_file():
            raise CaptureError(f"The trainer did not render held-out view {path.name}")
        with Image.open(path) as a, Image.open(render) as b:
            if a.size != b.size:
                raise CaptureError(f"Held-out view {path.name} has the wrong size")
            error = np.asarray(a.convert("RGB"), np.float64) - np.asarray(
                b.convert("RGB"), np.float64
            )
        values.append(10 * math.log10(255**2 / max(float((error**2).mean()), 1e-6)))
    return float(np.mean(values))


@contextlib.contextmanager
def signals_deferred() -> Iterator[None]:
    """Let a stop request wait, so that it cannot leave a splat without its manifest."""
    previous = signal.pthread_sigmask(signal.SIG_BLOCK, STOP_SIGNALS)
    try:
        yield
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, previous)


def version_id(folder: Path) -> str:
    """Identify both files. A trainer can produce identical points with different measurements."""
    with (folder / "splat.ply").open("rb") as file:
        digest = hashlib.file_digest(file, "sha256")
    digest.update(json.dumps(read_json(folder / "splat.json"), sort_keys=True).encode())
    return digest.hexdigest()[:16]


def local_pair(folder: Path) -> bool:
    return not folder.is_symlink() and all(
        not (folder / name).is_symlink() for name in ("splat.ply", "splat.json")
    )


def versions(folder: Path) -> list[dict]:
    rows = []
    history = folder / "Splats"
    saved = [] if history.is_symlink() else subfolders(history)
    for path in [folder, *saved]:
        if not local_pair(path) or (
            path != folder and not re.fullmatch(r"[a-f0-9]{16}", path.name)
        ):
            continue
        data = splat_manifest(path)
        if data is None:
            continue
        active = path == folder
        key = version_id(path) if active else path.name
        if rows and rows[0]["id"] == key:
            continue
        rows.append({"id": key, "active": active, "splat": data})
    return rows


def keep_version(folder: Path) -> Path | None:
    """Link the previous pair into its own folder before replacing either active file."""
    files = ("splat.ply", "splat.json")
    if local_pair(folder) and not any((folder / name).exists() for name in files):
        return None
    if not local_pair(folder) or not splat_manifest(folder):
        raise CaptureError(
            "The current splat is incomplete. Check its files before replacing it."
        )
    return save_version(folder, folder)


def save_version(folder: Path, source: Path) -> Path:
    """Add a complete pair to history without changing the active view."""
    history = folder / "Splats"
    if history.is_symlink():
        raise CaptureError("The splat history must be a local folder.")
    history.mkdir(exist_ok=True)
    saved = history / version_id(source)
    if saved.exists() or saved.is_symlink():
        if (
            not local_pair(saved)
            or not splat_manifest(saved)
            or version_id(saved) != saved.name
        ):
            raise CaptureError("The saved splat changed. The current files were kept.")
        return saved
    # Training and restore always replace files, so the links keep the old bytes without copying.
    with tempfile.TemporaryDirectory(dir=history, prefix=".saving-") as stage:
        pair = Path(stage) / "pair"
        pair.mkdir()
        for name in ("splat.ply", "splat.json"):
            (pair / name).hardlink_to(source / name)
        pair.rename(saved)
    return saved


def publish(folder: Path, ply: Path, manifest: dict) -> None:
    """Put the manifest last. If either replacement fails, reinstate the previous pair."""
    with tempfile.TemporaryDirectory(dir=folder, prefix=".publish-") as temp:
        stage = Path(temp)
        write_json(stage / "splat.json", manifest)
        saved = keep_version(folder)
        with signals_deferred():
            if saved:
                (folder / "splat.json").replace(stage / "old.json")
            try:
                ply.replace(folder / "splat.ply")
                (stage / "splat.json").replace(folder / "splat.json")
            except OSError:
                if saved:
                    previous = stage / "old.ply"
                    previous.hardlink_to(saved / "splat.ply")
                    previous.replace(folder / "splat.ply")
                    (stage / "old.json").replace(folder / "splat.json")
                else:
                    (folder / "splat.ply").unlink(missing_ok=True)
                raise


def restore(root: Path, folder: Path, key: str) -> dict:
    """Make an earlier training active without losing the current one."""
    with exclusive(root, "train", "Another training is running"):
        history = folder / "Splats"
        saved = history / key
        if (
            not re.fullmatch(r"[a-f0-9]{16}", key)
            or history.is_symlink()
            or not local_pair(saved)
        ):
            raise CaptureError("Choose a version from this room's history.")
        active = splat_manifest(folder) if local_pair(folder) else None
        if active and version_id(folder) == key:
            return {"active": key, "splat": active}
        manifest = splat_manifest(saved)
        if not manifest or version_id(saved) != key:
            raise CaptureError("The saved splat is missing or changed.")
        if (manifest.get("flat"), manifest.get("stamp")) != (
            nfc(folder.parent.name),
            nfc(folder.name),
        ):
            raise CaptureError("The saved splat belongs to another scan.")
        source = saved / "splat.ply"
        if shutil.disk_usage(folder).free < source.stat().st_size + SPARE_DISK_BYTES:
            raise CaptureError("Not enough space to restore the splat.")
        with tempfile.TemporaryDirectory(dir=folder, prefix=".restore-") as temp:
            # A fresh modification time tells the Mac viewer to reload.
            copy = Path(temp) / "splat.ply"
            shutil.copyfile(source, copy)
            publish(folder, copy, manifest)
        return {"active": key, "splat": manifest}


def refine(root: Path, folder: Path, report: Callable[..., None]) -> dict:
    """Compare one short pass with two frozen measurements on the same frames."""
    with exclusive(root, "train", "Another training is running") as lock:
        capture = verify_room(folder)
        active = splat_manifest(folder) if local_pair(folder) else None
        if not active or any(
            active.get(k) != expected or capture.get(k) != expected
            for k, expected in (
                ("flat", nfc(folder.parent.name)),
                ("stamp", nfc(folder.name)),
            )
        ):
            raise CaptureError(
                "Refinement needs a complete active splat for this capture."
            )
        count = active.get("splat_count")
        if not isinstance(count, int) or not 0 < count <= REFRESH_LIMIT:
            raise CaptureError(f"Refinement needs 1 to {REFRESH_LIMIT} splats.")
        brush_binary()
        choose_trainer(folder, "brush", read_frames(folder), MAX_SIDE)
        if shutil.disk_usage(root).free < SPARE_DISK_BYTES:
            raise CaptureError("Less than 5 GB of disk space is free")
        source = version_id(folder)
        with tempfile.TemporaryDirectory(prefix=".train-", dir=root) as temp:
            dataset = Path(temp) / "dataset"
            frames = prepare_dataset(folder, dataset, MAX_SIDE, report, refine=True)
            if len(gs.read_splats(dataset / "init.ply")) != count:
                raise CaptureError("The active splat count differs from its manifest.")
            expected = {f.image.name for f in frames[::TEST_EVERY]}
            scores = []
            for index, steps in enumerate((1, 1, REFINE_STEPS)):
                phase = "refine" if index == 2 else "baseline"
                job = Job(dataset, Path(temp) / str(index), steps, False, lock, report)
                job.renders.mkdir(parents=True)
                report(phase, 0, steps)
                train_brush(job, refine_count=count)
                actual = {f.name for f in job.renders.glob("*.png")}
                if actual != expected:
                    raise CaptureError("Brush used a different evaluation split.")
                score = held_out_psnr(dataset, job.renders)
                scores.append(score)
                report(phase, steps, steps, psnr=round(score, 4))
                if steps == 1:
                    shutil.rmtree(job.output)
            if len(gs.read_splats(job.ply)) != count:
                raise CaptureError(
                    "Brush changed the splat count. No version was saved."
                )
            if version_id(folder) != source:
                raise CaptureError("The active splat changed. Try again.")
            first, second, candidate = scores
            gain = candidate - max(first, second)
            result = {
                "source_version": source,
                "comparison_views": len(expected),
                "baseline_psnr": [round(first, 4), round(second, 4)],
                "refine_psnr": round(candidate, 4),
                "gain_db": round(gain, 4),
            }
            if gain <= max(0.01, abs(first - second)):
                return result | {
                    "saved_version": None,
                    "warnings": ["No clear improvement. No version was saved."],
                }
            manifest = {
                "format": SPLAT_FORMAT,
                "flat": capture["flat"],
                "stamp": capture["stamp"],
                "trainer": TRAINERS["brush"][0],
                "iterations": REFINE_STEPS,
                "splat_count": count,
                **result,
            }
            job.ply.rename(job.output / "splat.ply")
            write_json(job.output / "splat.json", manifest)
            saved = save_version(folder, job.output)
            return result | {"saved_version": saved.name}


def refresh(
    root: Path,
    flat: str | None,
    report: Callable[..., None],
    *,
    requested: str | None = None,
) -> dict:
    """One bounded Brush pass for new inputs. A retry reuses the saved alignment."""
    with exclusive(root, "combine", "Another merge is running"):
        if not flat:
            choices = subfolders(root / "Rooms")
            if len(choices) != 1:
                raise CaptureError(
                    "Name the flat to update. Use list to see the choices."
                )
            flat = choices[0].name
        base = child(root / "Rooms", flat)
        report("align", 0, 1)
        scans = child(vault_root() / "Areas/Housing", base.name) / "Scans"
        now = datetime.now()
        for minute in range(60):
            stamp = (now + timedelta(minutes=minute)).strftime("%Y-%m-%d_%H%M")
            if not (base / stamp).exists() and not (scans / stamp).exists():
                break
        result = combine_rooms(base, vault_root(), stamp, requested=requested)
        report("align", 1, 1)
    folder = base / (result.get("saved") or result["unchanged"])
    if splat_manifest(folder):
        return {"unchanged": folder.name, "trained": False}
    if not read_json(folder / "merge.json").get("seed"):
        raise CaptureError(
            f"No earlier trained view. Train {folder.name} once before refreshing."
        )
    return train(root, folder, "brush", REFRESH_STEPS, False, report, refreshing=True)


def warm_start(folder: Path, stage: Path) -> dict:
    metadata = read_json(folder / "merge.json")
    seed = metadata["seed"]
    source = child(folder.parent, seed["stamp"])
    if not splat_manifest(source) or version_id(source) != seed["version"]:
        raise CaptureError(
            "The source view has changed. Check its saved versions before continuing."
        )
    old = gs.read_splats(source / "splat.ply")
    if not len(old) or len(old) > REFRESH_LIMIT:
        raise CaptureError("The source view is empty or exceeds the refresh budget.")
    matrix = np.array(metadata["to_primary"][seed["anchor"]])
    placed = gs.transform_splats(old, matrix)
    if fit := metadata["photo_fits"].get(seed["anchor"]):
        if local := fit["local"]:
            from scipy.spatial import cKDTree

            xyz, _ = seed_points(source)
            nearest = cKDTree(xyz).query(old.xyz, workers=1)[1]
            # A trained splat has no feature IDs. Transfer membership from the nearest sparse seed.
            members = np.flatnonzero(np.isin(nearest, local["points"]))
            fit = fit | {"local": local | {"points": members}}
        for mask, correction in combine.corrections(len(placed), fit, "points"):
            fields = vars(placed)
            part = gs.Splats(**{k: v[mask] for k, v in fields.items()})
            for k, v in vars(gs.transform_splats(part, correction)).items():
                fields[k][mask] = v
    xyz, rgb = gs.read_points(stage / "points.ply")
    initial = combine.add_depth(placed, xyz, rgb, 40000)
    added = len(initial) - len(placed)
    if len(initial) > REFRESH_LIMIT:
        # Keep new coverage even after several updates. Only this copy sheds faint old points.
        keep = np.argsort(placed.opacity)[len(initial) - REFRESH_LIMIT :]
        selected = np.concatenate((keep, np.arange(len(placed), len(initial))))
        initial = gs.Splats(**{k: v[selected] for k, v in vars(initial).items()})
    gs.write_splats(stage / "init.ply", initial)
    transforms = stage / "transforms.json"
    write_json(transforms, read_json(transforms) | {"ply_file_path": "init.ply"})
    (stage / "points.ply").unlink()
    return {
        "seed": seed,
        "prior_splats": len(old),
        "added_points": added,
        "retained_splats": len(initial) - added,
    }


def train(
    root: Path,
    folder: Path,
    trainer: str | None,
    iterations: int | None,
    preview: bool,
    report: Callable[..., None],
    *,
    refreshing: bool = False,
) -> dict:
    capture = verify_room(folder)
    matrix = room_from_capture(capture)
    max_side = PREVIEW_MAX_SIDE if preview else MAX_SIDE
    iterations = iterations or (PREVIEW_ITERATIONS if preview else ITERATIONS)
    with exclusive(root, "train", "Another training is running") as lock:
        if refreshing and splat_manifest(folder):
            return {"unchanged": folder.name, "trained": False}
        for stale in root.glob(".train-*/"):
            shutil.rmtree(stale)
        trainer, memory_warnings = choose_trainer(
            folder, trainer, read_frames(folder), max_side
        )
        label, run = TRAINERS[trainer]
        if trainer == "brush":
            brush_binary()
        if shutil.disk_usage(root).free < SPARE_DISK_BYTES:
            raise CaptureError("Less than 5 GB of disk space is free")
        with tempfile.TemporaryDirectory(prefix=".train-", dir=root) as temp:
            stage, output = Path(temp) / "dataset", Path(temp) / "output"
            (output / "renders").mkdir(parents=True)
            prepare_dataset(folder, stage, max_side, report)
            details = warm_start(folder, stage) if refreshing else {}
            job = Job(stage, output, iterations, preview, lock, report, refreshing)
            report("train", 0, iterations)
            run(job)
            report("train", iterations, iterations)
            report("write", 0, 1)
            psnr = held_out_psnr(stage, job.renders)
            # Both trainers export capture coordinates: msplat undoes its own centring and scaling
            # with keep_crs, and Brush does not change the scene.
            result = gs.transform_splats(gs.read_splats(job.ply), matrix)
            if not len(result):
                raise CaptureError("The trainer produced no usable splats")
            gs.write_splats(output / "splat.ply", result)
            manifest = {
                "format": SPLAT_FORMAT,
                "flat": capture["flat"],
                "stamp": capture["stamp"],
                "trainer": label,
                "iterations": iterations,
                "splat_count": len(result),
                ("refresh_psnr" if refreshing else "held_out_psnr"): round(psnr, 2),
                **details,
            }
            publish(folder, output / "splat.ply", manifest)
            report("write", 1, 1)
    return manifest | {
        "path": str(folder / "splat.ply"),
        "warnings": memory_warnings + alignment_warnings(capture),
    }


# --- setup ------------------------------------------------------------------


def install_brush(
    archive: Path | None, folder: Path, link: Path, sha256: str = BRUSH_SHA256
) -> dict:
    """Install the pinned Brush binary. Do not run it and do not change Gatekeeper."""
    binary = folder / "brush_app"
    if link.exists() and not link.is_symlink():
        raise CaptureError(f"{link} exists and is not a link. Move it away.")
    if not binary.is_file():
        folder.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix=".brush-", dir=folder.parent) as temp:
            source = archive
            if source is None:
                source = Path(temp) / "brush.tar.xz"
                with (
                    urllib.request.urlopen(BRUSH_URL, timeout=60) as reply,
                    source.open("wb") as f,
                ):
                    shutil.copyfileobj(reply, f)
            with source.open("rb") as f:
                actual = hashlib.file_digest(f, "sha256").hexdigest()
            if actual != sha256:
                raise CaptureError(
                    f"The Brush archive has SHA-256 {actual}, expected {sha256}"
                )
            new = Path(temp) / "new"
            new.mkdir()
            with tarfile.open(source) as tar:
                for member in tar:
                    name = Path(member.name).name
                    if member.isfile() and name in ("brush_app", "LICENSE"):
                        with (
                            tar.extractfile(member) as data,
                            (new / name).open("wb") as f,
                        ):
                            shutil.copyfileobj(data, f)
            if not (new / "brush_app").is_file():
                raise CaptureError("The Brush archive has no brush_app")
            (new / "brush_app").chmod(0o755)
            if folder.exists():
                raise CaptureError(f"{folder} exists without brush_app. Move it away.")
            new.rename(folder)
    link.parent.mkdir(parents=True, exist_ok=True)
    link.unlink(missing_ok=True)
    link.symlink_to(binary)
    return {"brush": BRUSH_VERSION, "path": str(binary), "link": str(link)}


# --- command line -----------------------------------------------------------


def print_json(data: dict) -> None:
    print(json.dumps(data, ensure_ascii=False), flush=True)


def reporter(as_json: bool) -> Callable[..., None]:
    def report(phase: str, done: int, total: int, **extra: int) -> None:
        if as_json:
            print_json(
                {"event": "progress", "phase": phase, "done": done, "total": total}
                | extra
            )
        else:
            tail = "".join(f" {k}={v}" for k, v in extra.items())
            print(f"progress {phase} {done}/{total}{tail}", flush=True)

    return report


def positive(text: str) -> int:
    value = int(text)
    if value < 1:
        raise argparse.ArgumentTypeError("must be 1 or more")
    return value


def parser() -> argparse.ArgumentParser:
    shared = argparse.ArgumentParser(add_help=False)
    shared.add_argument(
        "--json", action="store_true", help="print one JSON object per line"
    )
    top = argparse.ArgumentParser(description=__doc__)
    commands = top.add_subparsers(dest="command", required=True)
    commands.add_parser(
        "list", parents=[shared], help="show captures and splats on this Mac"
    )
    p = commands.add_parser(
        "pull", parents=[shared], help="copy new captures from the iPhone"
    )
    p.add_argument("--device", help="name or identifier; default: each paired iPhone")
    for name, help_text in (
        ("versions", "list the current and previous trainings"),
        ("restore", "activate a saved training"),
        (
            "refine",
            "try a short Brush pass and save a better version without activating it",
        ),
    ):
        p = commands.add_parser(name, parents=[shared], help=help_text)
        p.add_argument("flat")
        p.add_argument("stamp")
        if name == "restore":
            p.add_argument("version")
    p = commands.add_parser(
        "refresh",
        parents=[shared],
        help="combine new scans and update an existing splat with Brush",
    )
    p.add_argument("flat", nargs="?", help="optional when only one flat has captures")
    p.add_argument(
        "--pull",
        action="store_true",
        help="copy new captures from paired iPhones first, limited to the named flat when given",
    )
    p = commands.add_parser(
        "combine",
        parents=[shared],
        help="align all scans of one flat, without training",
    )
    p.add_argument("flat")
    p.add_argument(
        "--save",
        metavar="NEW_STAMP",
        help="write a new scan and capture after a reliable fit",
    )
    p = commands.add_parser("train", parents=[shared], help="train a splat of one room")
    p.add_argument("flat")
    p.add_argument("stamp")
    p.add_argument(
        "--trainer",
        choices=TRAINERS,
        help="default: msplat, or brush without LiDAR points",
    )
    p.add_argument("--iterations", type=positive)
    p.add_argument(
        "--preview", action="store_true", help="small images and few iterations"
    )
    p = commands.add_parser(
        "check", parents=[shared], help="report problems before training"
    )
    p.add_argument("flat")
    p.add_argument("stamp")
    p = commands.add_parser(
        "photos", parents=[shared], help="make a capture from photos of a scanned flat"
    )
    p.add_argument("flat")
    p.add_argument("stamp", help="the scan folder that the photos belong to")
    p.add_argument("photo", type=Path, nargs="+")
    p.add_argument(
        "--max-exposure",
        type=float,
        help="drop photos slower than this many seconds (for example 0.033)",
    )
    p.add_argument(
        "--single-lens",
        action="store_true",
        help="keep only the most common lens and image size group",
    )
    p = commands.add_parser(
        "setup", parents=[shared], help="install the pinned Brush binary"
    )
    p.add_argument("--archive", type=Path, help="use this downloaded archive")
    return top


def choose_phones(wanted: str | None) -> list[Phone]:
    phones = Phone.paired()
    if wanted:
        phones = [p for p in phones if nfc(wanted) in (p.identifier, nfc(p.name))]
        if not phones:
            raise NoPhoneError(f"No paired iPhone is called {wanted}")
    return phones


def show(command: str, result: dict) -> None:
    if command == "list":
        for row in result["captures"]:
            count = row.get("frame_count", row.get("image_count"))
            detail = row.get("problem") or f"{count} images"
            if splat := row.get("splat"):
                detail += f", {splat['splat_count']} splats ({splat['trainer']})"
            print(
                f"{row['state']:<11}{row.get('flat') or row.get('item')}  {row['stamp']}  {detail}"
            )
        if not result["captures"]:
            print("No captures")
    elif command == "versions":
        for row in result["versions"]:
            data = row["splat"]
            label = "active" if row["active"] else "saved"
            score = data.get(
                "refine_psnr", data.get("refresh_psnr", data.get("held_out_psnr", "?"))
            )
            print(
                f"{label:<8}{row['id']}  {data.get('trainer', '?')}  {data.get('iterations', '?')} steps  {data.get('splat_count', '?')} splats  {score} dB"
            )
        if not result["versions"]:
            print("No trained view")
    elif command == "pull":
        for state in ("pulled", "present", "failed", "unavailable"):
            for row in result[state]:
                name = row.get("path") or row["device"]
                problem = f": {row['problem']}" if "problem" in row else ""
                print(f"{state:<12}{name}{problem}")
    else:
        for key, value in result.items():
            if key != "warnings":
                print(f"{key}: {value}")
        for warning in result.get("warnings", []):
            print(f"warning: {warning}")


def run_command(args: argparse.Namespace) -> tuple[dict, int]:
    root, report = captures_root(), reporter(args.json)
    if args.command == "list":
        return {"root": str(root), "captures": list_captures(root)}, 0
    if args.command == "pull":
        result = pull(root, choose_phones(args.device), report)
        return result, EXIT_FAILED if result["failed"] else 0
    if args.command == "setup":
        return install_brush(args.archive, BRUSH_FOLDER, BRUSH_LINK), 0
    if args.command == "photos":
        flat, stamp = safe_name(args.flat), safe_name(args.stamp)
        scan = child(child(vault_root() / "Areas/Housing", flat) / "Scans", stamp)
        target = root / "Rooms" / flat / stamp
        os.nice(10)
        return photos.import_photos(
            args.photo,
            scan,
            flat,
            stamp,
            target,
            PHOTO_WORK / flat / stamp,
            report,
            max_exposure=args.max_exposure,
            single_lens=args.single_lens,
        ), 0
    if args.command == "refresh":
        os.nice(10)
        if args.pull:
            pulled = pull(root, choose_phones(None), report, flat=args.flat)
            if pulled["failed"]:
                raise CaptureError(
                    "Could not copy every capture. Run pull to see which failed."
                )
            return refresh(root, args.flat, report) | {"pull": pulled}, 0
        return refresh(root, args.flat, report), 0
    if args.command == "combine":
        with exclusive(root, "combine", "Another merge is running"):
            return combine_rooms(
                child(root / "Rooms", args.flat), vault_root(), args.save
            ), 0
    folder = find_room(root, args.flat, args.stamp)
    if args.command == "versions":
        return {"versions": versions(folder)}, 0
    if args.command == "restore":
        return restore(root, folder, args.version), 0
    if args.command == "check":
        return check_room(folder, vault_root()), 0
    os.nice(10)
    if args.command == "refine":
        return refine(root, folder, report), 0
    return train(root, folder, args.trainer, args.iterations, args.preview, report), 0


def stop(number: int, _frame: object) -> None:
    """Turn the first stop request into an exception, so that every cleanup block runs.

    Ignore later ones. The Mac app sends SIGINT and then SIGTERM, and `uv` can pass a signal on
    that this process already got through its group.
    """
    for each in STOP_SIGNALS:
        signal.signal(each, signal.SIG_IGN)
    sys.exit(128 + number)


def take_build_slot(script: str, argv: list[str] | None = None) -> None:
    """Let the slot forward cancellation directly. Nested commands inherit the slot."""
    if not os.environ.get("SJEL_BUILD_SLOT"):
        slot = Path(__file__).resolve().parents[1] / "shell/build-slot"
        args = sys.argv[1:] if argv is None else argv
        os.execv(slot, [str(slot), sys.executable, script, *args])


def main(argv: list[str] | None = None) -> int:
    args = parser().parse_args(argv)
    if args.command in ("photos", "combine", "train", "refresh", "refine"):
        take_build_slot(__file__, argv)
    for number in STOP_SIGNALS:
        signal.signal(number, stop)
    try:
        result, code = run_command(args)
    except (CaptureError, photos.PhotoError, gs.PlyError, OSError) as error:
        if args.json:
            print_json({"event": "error", "error": str(error)})
        else:
            print(f"error: {error}", file=sys.stderr)
        return error.code if isinstance(error, CaptureError) else EXIT_FAILED
    if args.json:
        print_json({"event": "result"} | result)
    else:
        show(args.command, result)
    return code


if __name__ == "__main__":
    sys.exit(main())
