# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Report substantial embedded-image overlap in explicitly admitted notebook PDFs."""

import argparse
from collections import Counter, defaultdict
from itertools import combinations
import json
from math import isclose
import os
from pathlib import Path
import re
import stat
import subprocess

from recover import allowed
from stage import DATALESS

CRITERIA = {
    "min_image_page_axis_fraction": 0.15,
    "min_image_page_area_fraction": 0.05,
    "min_intersection_page_area_fraction": 0.03,
    "min_intersection_smaller_area_fraction": 0.25,
}
EXTRA_BLOCKED = {
    "secret",
    "secrets",
    ".secrets",
    "vaultwarden",
    ".ssh",
    ".aws",
    ".gnupg",
    ".env",
}
ROW_TYPES = {"image", "stencil", "mask", "smask"}
TIMEOUT_SECONDS = 120


def admitted(path):
    return allowed(path) and not any(
        part in EXTRA_BLOCKED or part.startswith(".env.")
        for part in (p.casefold() for p in path.parts)
    )


def local_path(path, *, directory):
    if ".." in path.parts or not admitted(path):
        raise ValueError("blocked path component")
    anchor, *parts = path.parts
    current = Path(anchor)
    for i, part in enumerate(parts):
        current /= part
        info = current.lstat()
        if stat.S_ISLNK(info.st_mode):
            raise ValueError("symlink path component")
        if getattr(info, "st_flags", 0) & DATALESS:
            raise ValueError("input or output is not available locally")
        want = stat.S_ISDIR if directory or i < len(parts) - 1 else stat.S_ISREG
        if not want(info.st_mode):
            raise ValueError("unexpected path component type")
    return path.lstat() if not parts else info


def snapshot(info):
    return (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns)


def run_tool(args, fd, errors):
    name = Path(args[0]).name
    try:
        os.lseek(fd, 0, os.SEEK_SET)
        # Inherit the already checked descriptor as stdin; reopening /dev/fd/N can be denied on macOS.
        result = subprocess.run(
            args,
            stdin=fd,
            capture_output=True,
            timeout=TIMEOUT_SECONDS,
            env={**os.environ, "LC_ALL": "C"},
        )
    except (OSError, subprocess.SubprocessError) as error:
        errors.append(f"{name}: {error}")
        return None
    if result.stderr.strip():
        # Don't allow a parser recovery or read warning to look like a clean negative.
        errors.append(
            f"{name}: {result.stderr[:1000].decode('utf-8', 'replace').strip()}"
        )
    if result.returncode:
        errors.append(f"{name}: exit {result.returncode}")
        return None
    return result.stdout


def poppler_images(data, page_count):
    """Strictly account for every listing row; mask rows aren't independent placements."""
    lines = data.decode("ascii").splitlines()
    if (
        len(lines) < 2
        or lines[0].split()[:5] != ["page", "num", "type", "width", "height"]
        or not re.fullmatch(r"-+", lines[1])
    ):
        raise ValueError("unexpected pdfimages header")
    pages = defaultdict(list)
    for n, line in enumerate(lines[2:]):
        fields = line.split()
        if len(fields) < 15 or fields[2] not in ROW_TYPES:
            raise ValueError("incomplete or unknown pdfimages row")
        page, index, width, height = map(int, fields[:2] + fields[3:5])
        if not 1 <= page <= page_count or index != n or min(width, height) <= 0:
            raise ValueError("invalid pdfimages row")
        pages[page].append((fields[2], width, height))
    return pages


def area(rect):
    return (rect[2] - rect[0]) * (rect[3] - rect[1])


def candidates(images, size):
    width, height = size
    page_area = width * height
    substantial = []
    for image in images:
        rect = image.get("bounded_bbox")
        if (
            rect
            and rect[2] - rect[0] >= width * CRITERIA["min_image_page_axis_fraction"]
            and rect[3] - rect[1] >= height * CRITERIA["min_image_page_axis_fraction"]
            and area(rect) >= page_area * CRITERIA["min_image_page_area_fraction"]
        ):
            substantial.append(image)
    pairs = []
    for earlier, later in combinations(substantial, 2):
        if earlier["object"] == later["object"]:
            continue
        a, b = earlier["bounded_bbox"], later["bounded_bbox"]
        intersect = [max(a[0], b[0]), max(a[1], b[1]), min(a[2], b[2]), min(a[3], b[3])]
        if intersect[0] >= intersect[2] or intersect[1] >= intersect[3]:
            continue
        common = area(intersect)
        page_fraction = common / page_area
        fractions = [common / area(rect) for rect in (a, b)]
        if (
            page_fraction >= CRITERIA["min_intersection_page_area_fraction"]
            and max(fractions) >= CRITERIA["min_intersection_smaller_area_fraction"]
        ):
            pairs.append(
                {
                    "draws": [earlier["draw"], later["draw"]],
                    "intersection_bbox": intersect,
                    "page_fraction": page_fraction,
                    "draw_fractions": fractions,
                    "smaller_bbox_covered": isclose(max(fractions), 1.0, rel_tol=1e-9),
                }
            )
    return len(substantial), pairs


def inspect_pdf(scanner, fd):
    errors = []
    metadata = run_tool(["pdfinfo", "-"], fd, errors)
    match = re.search(rb"^Pages:\s+([1-9][0-9]*)\s*$", metadata or b"", re.M)
    count = int(match[1]) if match else None
    if count is None:
        errors.append("pdfinfo page count unavailable")
    if re.search(rb"^Encrypted:\s+yes\b", metadata or b"", re.M):
        return count, {}, None, [*errors, "encrypted PDFs are not admitted"]

    geometry = {}
    raw = run_tool([scanner], fd, errors)
    if raw is not None:
        try:
            pages = json.loads(raw)
            if (
                not isinstance(pages, list)
                or not pages
                or any(row["page"] != i for i, row in enumerate(pages, 1))
            ):
                raise ValueError(
                    "geometry pages must be contiguous and numbered from 1"
                )
            if count != len(pages):
                errors.append("geometry page count disagrees with pdfinfo")
            geometry = {row["page"]: row for row in pages}
            count = max(count or 0, len(pages))
        except (ValueError, KeyError, TypeError) as error:
            errors.append(f"geometry output: {error}")

    records = None
    if count:
        listing = run_tool(["pdfimages", "-list", "-"], fd, errors)
        if listing is not None:
            try:
                records = poppler_images(listing, count)
            except ValueError as error:
                errors.append(str(error))
    return count, geometry, records, errors


def page_result(number, geometry, records, document_errors):
    row = geometry.get(
        number,
        {
            "page": number,
            "images": [],
            "stencils": None,
            "errors": ["geometry unavailable for this page"],
        },
    )
    images = row["images"]
    if records is not None:
        observed = records.get(number, [])
        expected = Counter((w, h) for kind, w, h in observed if kind == "image")
        actual = Counter(tuple(image["pixels"]) for image in images)
        counts = dict.fromkeys(sorted(ROW_TYPES), 0)
        counts.update(Counter(kind for kind, _, _ in observed))
        if actual != expected or row["stencils"] != counts["stencil"]:
            row["errors"].append("image or stencil records disagree with pdfimages")
    else:
        counts = None
        row["errors"].append("independent image listing unavailable")
    row["poppler_counts"] = counts
    row["status"] = "incomplete" if row["errors"] or document_errors else "complete"
    row["substantial_draw_count"], row["pairs"] = (
        candidates(images, row["size"]) if "size" in row else (0, [])
    )
    return row


def audit(root, relative, scanner):
    result = {
        "input": relative,
        "status": "blocked",
        "page_count": None,
        "pages": [],
        "pair_count": 0,
        "errors": [],
    }
    rel = Path(relative)
    try:
        if rel.is_absolute() or rel.suffix.casefold() != ".pdf" or "\\" in relative:
            raise ValueError("expected a relative PDF path")
        path = root / rel
        expected = snapshot(local_path(path, directory=False))
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except (OSError, ValueError) as error:
        result["errors"].append(str(error))
        return result
    result["status"] = "incomplete"
    try:
        if snapshot(os.fstat(fd)) != expected:
            raise ValueError("input changed before inspection")
        if b"%PDF-" not in os.read(fd, 1024):
            raise ValueError("input lacks a PDF header")
        count, geometry, records, errors = inspect_pdf(scanner, fd)
        if (
            snapshot(os.fstat(fd)) != expected
            or snapshot(local_path(path, directory=False)) != expected
        ):
            raise ValueError("input changed during inspection; evidence discarded")
        rows = [
            page_result(n, geometry, records, errors)
            for n in range(1, (count or 0) + 1)
        ]
        result.update(
            page_count=count,
            pages=rows,
            errors=errors,
            pair_count=sum(len(p["pairs"]) for p in rows),
        )
        if count and not errors and all(row["status"] == "complete" for row in rows):
            result["status"] = "complete"
    except (OSError, ValueError) as error:
        result["errors"].append(str(error))
    finally:
        os.close(fd)
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        required=True,
        type=Path,
        help="explicit local batch root; never walked",
    )
    parser.add_argument(
        "--pdf", required=True, action="append", metavar="RELATIVE_PATH"
    )
    parser.add_argument(
        "--scanner",
        required=True,
        type=Path,
        help="compiled image-placements executable",
    )
    parser.add_argument(
        "--output",
        required=True,
        type=Path,
        help="a new owner-only JSON file outside the batch root",
    )
    args = parser.parse_args(argv)
    root = args.root.expanduser().absolute()
    output = args.output.expanduser().absolute()
    scanner = args.scanner.expanduser().absolute()
    try:
        local_path(root, directory=True)
        local_path(output.parent, directory=True)
        # Compare actual ancestor identities too (macOS volumes can be case-insensitive).
        if (
            not admitted(output)
            or any(p.samefile(root) for p in output.parents)
            or any(
                (p / ".obsidian").is_dir() or p.name.casefold() == "mobile documents"
                for p in output.parents
            )
        ):
            raise ValueError(
                "choose an output outside the batch root, excluded paths and vault"
            )
        fd = os.open(output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except (OSError, ValueError) as error:
        parser.error(str(error))

    with os.fdopen(fd, "w", encoding="utf-8") as file:
        rows = [audit(root, relative, scanner) for relative in args.pdf]
        totals = {
            "inputs": len(rows),
            "incomplete_inputs": sum(r["status"] != "complete" for r in rows),
            "pages": sum(len(r["pages"]) for r in rows),
            "complete_pages": sum(
                p["status"] == "complete" for r in rows for p in r["pages"]
            ),
            "pairs": sum(r["pair_count"] for r in rows),
        }
        json.dump(
            {
                "schema": 1,
                "root": str(root),
                "criteria": CRITERIA,
                "counts": totals,
                "inputs": rows,
            },
            file,
            indent=2,
            allow_nan=False,
        )
        file.write("\n")
    print(
        f"{totals['inputs']} PDFs; {totals['complete_pages']}/{totals['pages']} pages checked; "
        f"{totals['pairs']} candidate pairs; {totals['incomplete_inputs']} PDFs not fully inspected. {output}"
    )
    return int(bool(totals["incomplete_inputs"]))


if __name__ == "__main__":
    raise SystemExit(main())
