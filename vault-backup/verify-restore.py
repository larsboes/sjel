#!/usr/bin/env python3
"""Restore explicitly admitted files into a new scratch folder, then compare bytes."""

import argparse
import hashlib
import shutil
import stat
import sys
from pathlib import Path

from snapshots import record

GATED = frozenset({"identity", "credentials", "_credentials", "_private"})
DATALESS = getattr(stat, "SF_DATALESS", 0x40000000 if sys.platform == "darwin" else 0)


def admitted(path: Path) -> bool:
    return not any(
        part.casefold() in GATED or part in {".", ".."} for part in path.parts
    )


def root(path: Path) -> Path:
    if not admitted(path):
        raise ValueError("Choose a root outside protected folders.")
    resolved = path.resolve(strict=True)
    if not admitted(resolved) or not resolved.is_dir():
        raise ValueError("Choose an admitted directory.")
    return resolved


def local_file(folder: Path, relative: Path) -> Path:
    path = folder
    for part in relative.parts:
        path = path / part
        info = path.lstat()
        if stat.S_ISLNK(info.st_mode) or getattr(info, "st_flags", 0) & DATALESS:
            raise ValueError("Refusing a symlink or file not available locally.")
    if not stat.S_ISREG(info.st_mode):
        raise ValueError("Choose individual regular files, not directories.")
    return path


def checksum(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify(source: Path, snapshot: Path, destination: Path, files: list[str]) -> int:
    source, snapshot = root(source), root(snapshot)
    if source.is_relative_to(snapshot) or snapshot.is_relative_to(source):
        raise ValueError("The snapshot and live source must be separate trees.")
    if destination.name in {"", ".", ".."} or not admitted(destination):
        raise ValueError("Choose a new admitted scratch folder.")
    destination = root(destination.parent) / destination.name
    if destination.is_relative_to(source) or destination.is_relative_to(snapshot):
        raise ValueError("Restore outside the live and snapshot trees.")

    plan = []
    for name in dict.fromkeys(files):
        relative = Path(name)
        if relative.is_absolute() or not relative.parts or not admitted(relative):
            raise ValueError("Use admitted paths relative to both roots.")
        live, saved = local_file(source, relative), local_file(snapshot, relative)
        expected = checksum(live)
        if checksum(saved) != expected:
            raise ValueError(f"Snapshot differs from the current source: {relative}")
        plan.append((relative, saved, expected))

    destination.mkdir(mode=0o700, exist_ok=False)
    for relative, saved, expected in plan:
        restored = destination / relative
        restored.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with saved.open("rb") as raw, restored.open("xb") as copy:
            shutil.copyfileobj(raw, copy)
        if (
            checksum(restored) != expected
            or checksum(local_file(source, relative)) != expected
        ):
            raise ValueError(
                f"Restored or source bytes changed during verification: {relative}"
            )
        print(f"verified: {relative}")
    return len(plan)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("snapshot", type=Path)
    parser.add_argument(
        "restore_to", type=Path, help="new private scratch directory; must not exist"
    )
    parser.add_argument("files", nargs="+", metavar="RELATIVE_PATH")
    args = parser.parse_args()
    try:
        snapshot = root(args.snapshot)
        count = verify(args.source, snapshot, args.restore_to, args.files)
        record(snapshot.parent, "verified", snapshot=snapshot.name, count=count)
    except (OSError, ValueError) as error:
        print(f"restore verification failed: {error}", file=sys.stderr)
        return 1
    print(f"verified {count} restored files")
    return 0


if __name__ == "__main__":
    sys.exit(main())
