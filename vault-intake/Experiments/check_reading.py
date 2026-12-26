# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Cross-check one selected page against Poppler. Emit counts, never document text."""

import argparse
from collections import Counter
from hashlib import sha256
from itertools import groupby
import json
from pathlib import Path
import re
import subprocess
import sys
import unicodedata
from urllib.parse import unquote, urlsplit
import xml.etree.ElementTree as ET


READER = Path(__file__).resolve().parents[1] / ".build/release/vault-read"
DARK = bytes(int(gray < 182) for gray in range(256))


def tokens(text):
    return re.findall(r"[^\W_]+", unicodedata.normalize("NFKC", text).casefold())


def grid_edges(coverage, start, end, cells):
    # Collapse adjacent pixels of a thick rule. Do not subdivide a merged cell by guessing.
    rules = []
    for solid, band in groupby(enumerate(coverage), lambda pair: pair[1] >= 0.95):
        if solid:
            positions = [pos for pos, _ in band]
            rules.append((positions[0] + positions[-1]) / 2)
    if len(rules) < cells + 1:
        return None
    left = min(range(len(rules)), key=lambda i: abs(rules[i] - start))
    right = min(range(len(rules)), key=lambda i: abs(rules[i] - end))
    tolerance = 0.05 * (end - start)
    if (
        right - left != cells
        or abs(rules[left] - start) > tolerance
        or abs(rules[right] - end) > tolerance
    ):
        return None
    return rules[left : right + 1]


def grid(table, render):
    width, height, ink = render
    (x, y), (w, h) = table["bounds"]
    rows = table["rows"]
    left, right = max(0, round(x * width)), min(width, round((x + w) * width))
    top, bottom = (
        max(0, round((1 - y - h) * height)),
        min(height, round((1 - y) * height)),
    )
    if (
        left >= right
        or top >= bottom
        or not rows
        or not rows[0]
        or len({len(row) for row in rows}) != 1
    ):
        return None
    vertical = (
        sum(ink[top * width + i : bottom * width + i : width]) / (bottom - top)
        for i in range(width)
    )
    horizontal = (
        sum(ink[j * width + left : j * width + right]) / (right - left)
        for j in range(height)
    )
    xs = grid_edges(vertical, left, right, len(rows[0]))
    ys = grid_edges(horizontal, top, bottom, len(rows))
    return (xs, ys) if xs and ys else None


def audit(blocks, words, render):
    width, height, ink = render
    counts = dict(
        blocks=len(blocks),
        dark_pixels=sum(ink),
        native_words=len(words),
        tables=0,
        checked_grids=0,
        cells=0,
        ordered=0,
        exact=0,
        blank_agreements=0,
        unexpected_fills=0,
        overlap_blocks=0,
        repeated_blocks=0,
        linked_lines=0,
        cell_agreements=0,
        cell_typography=0,
        cell_conflicts=0,
        confirmed_conflicts=0,
    )
    seen = set()
    for table in blocks:
        if table["kind"] != "table":
            continue
        counts["tables"] += 1
        evidence = table.get("cells")
        if evidence is not None:
            if [len(row) for row in evidence] != [len(row) for row in table["rows"]]:
                raise ValueError
            for row in evidence:
                for cell in row:
                    counts["cell_agreements"] += cell["status"] == "agreement"
                    counts["cell_typography"] += cell["status"] == "typography"
                    counts["cell_conflicts"] += cell["status"] == "conflict"
                    for line in cell["native"]:
                        if line["index"] in seen:
                            raise ValueError
                        seen.add(line["index"])
                        counts["linked_lines"] += 1
        edges = grid(table, render)
        if not edges:
            continue
        xs, ys = edges
        inside = [
            (x, y, t) for x, y, t in words if xs[0] < x < xs[-1] and ys[0] < y < ys[-1]
        ]
        if not inside:
            continue
        counts["checked_grids"] += 1
        cells = []
        for r, row in enumerate(table["rows"]):
            for c, actual in enumerate(row):
                reference = " ".join(
                    t
                    for x, y, t in inside
                    if xs[c] < x < xs[c + 1] and ys[r] < y < ys[r + 1]
                )
                if evidence and evidence[r][c]["status"] == "conflict":
                    counts["confirmed_conflicts"] += reference.split() != actual.split()
                counts["cells"] += 1
                counts["exact"] += reference.split() == actual.split()
                counts["ordered"] += tokens(reference) == tokens(actual)
                counts["blank_agreements"] += (
                    not reference.strip() and not actual.strip()
                )
                counts["unexpected_fills"] += not reference.strip() and bool(
                    actual.strip()
                )
                cells.append(tokens(actual))

        for block in blocks:
            if block["method"] != "embedded":
                continue
            (x, y), (w, h) = block["bounds"]
            if not (
                xs[0] < (x + w / 2) * width < xs[-1]
                and ys[0] < (1 - y - h / 2) * height < ys[-1]
            ):
                continue
            counts["overlap_blocks"] += 1
            seq = tokens(block["text"])
            if seq and any(
                cell[i : i + len(seq)] == seq
                for cell in cells
                for i in range(len(cell))
            ):
                counts["repeated_blocks"] += 1
    return counts


def local(args, data=None):
    command = [
        "/usr/bin/sandbox-exec",
        "-p",
        "(version 1)(allow default)(deny network-outbound)(deny network-inbound)",
        *args,
    ]
    return subprocess.run(
        command, input=data, capture_output=True, check=True, timeout=100
    ).stdout


def agreement(blocks, words, second_reading):
    native = Counter(tokens(" ".join(t for _, _, t in words)))
    second = Counter(tokens(second_reading))
    reading = Counter()
    additions = Counter()
    for block in blocks:
        if block["kind"] == "table":
            for row in block["rows"]:
                reading.update(tokens(" ".join(row)))
        else:
            seq = tokens(block["text"])
            reading.update(seq)
            if block["method"] == "vision":
                additions.update(seq)
    return dict(
        reading_tokens=reading.total(),
        second_tokens=second.total(),
        shared_tokens=(reading & second).total(),
        standalone_ocr_tokens=additions.total(),
        also_native=(additions & native).total(),
    )


def selected_page(pdf, page):
    # Let the reader enforce admission before opening this path for the independent check.
    n = str(page)
    result = json.loads(local([READER, "--json", "--page", n, pdf]))
    document = result["document"]
    (selected,) = document["pages"]
    url = urlsplit(document["source"])
    if url.scheme != "file" or url.netloc or unquote(url.path) != str(pdf):
        raise ValueError
    link = f"## [Page {page}](<{document['source']}#page={page}>)"
    if selected["number"] != page or result["markdown"].splitlines().count(link) != 1:
        raise ValueError
    with pdf.open("rb") as source:
        data = source.read(100 * 1024 * 1024 + 1)
    if sha256(data).hexdigest() != document["sha256"]:
        raise ValueError
    return selected, data, ["-cropbox", "-f", n, "-l", n]


def word_centers(data, args, width, height):
    xml = local(["pdftotext", *args, "-bbox-layout", "-", "-"], data)
    (native,) = ET.fromstring(xml).findall(".//{*}page")
    sx = width / float(native.attrib["width"])
    sy = height / float(native.attrib["height"])
    words = []
    for word in native.findall(".//{*}word"):
        left, top, right, bottom = (
            float(word.attrib[k]) for k in ("xMin", "yMin", "xMax", "yMax")
        )
        words.append(
            (sx * (left + right) / 2, sy * (top + bottom) / 2, word.text or "")
        )
    return words


def check(pdf, page, *, compare_ocr=False):
    selected, data, args = selected_page(pdf, page)
    output = local(
        ["pdftoppm", *args, "-singlefile", "-scale-to", "2400", "-gray", "-"], data
    )
    code, size, depth, pixels = output.split(b"\n", 3)
    width, height = map(int, size.split())
    if code != b"P5" or depth != b"255" or len(pixels) != width * height:
        raise ValueError
    words = word_centers(data, args, width, height)
    counts = audit(selected["blocks"], words, (width, height, pixels.translate(DARK)))
    if compare_ocr:
        second = local(["tesseract", "stdin", "stdout", "-l", "deu+eng"], output)
        counts.update(agreement(selected["blocks"], words, second.decode()))
    return counts


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--compare-ocr",
        action="store_true",
        help="Compare with local Tesseract (deu+eng).",
    )
    parser.add_argument("page", type=int)
    parser.add_argument("pdf", type=Path)
    args = parser.parse_args()
    try:
        print(
            json.dumps(
                check(args.pdf.absolute(), args.page, compare_ocr=args.compare_ocr),
                sort_keys=True,
            )
        )
    except (
        OSError,
        ValueError,
        TypeError,
        KeyError,
        ArithmeticError,
        ET.ParseError,
        subprocess.SubprocessError,
    ):
        sys.exit(
            "Cannot verify page, source fingerprint, link or local extraction. No score."
        )
