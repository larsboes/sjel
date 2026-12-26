# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Build a self-contained, private review of the conflicting cells on one page."""

import argparse
from base64 import b64encode
from difflib import SequenceMatcher
from hashlib import sha256
from html import escape
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
from xml.etree.ElementTree import ParseError

from check_reading import local, selected_page, word_centers


def difference(left, right):
    left, right = (" ".join(t.split()) for t in (left, right))
    sides = [[], []]
    for tag, a, b, c, d in SequenceMatcher(
        None, left, right, autojunk=False
    ).get_opcodes():
        for side, part in zip(sides, (left[a:b], right[c:d]), strict=True):
            text = escape(part)
            if tag != "equal":
                text = "<mark>" + (text.replace(" ", "␣") or "∅") + "</mark>"
            side.append(text)
    return ["".join(side) for side in sides]


def conflicts(blocks, *, include_typography=False):
    tables = [block for block in blocks if block["kind"] == "table"]
    for number, table in enumerate(tables, 1):
        for row, cells in enumerate(table["cells"], 1):
            for col, cell in enumerate(cells, 1):
                if cell["status"] != "conflict" and not (
                    include_typography and cell["status"] == "typography"
                ):
                    continue
                label = (f"T{number} " if len(tables) > 1 else "") + f"R{row}C{col}"
                native = " ".join(line["text"] for line in cell["native"])
                ocr = table["rows"][row - 1][col - 1]
                yield label, cell["bounds"], native, ocr


def crop(bounds, width, height):
    (x, y), (w, h) = bounds
    if not (0 <= x < x + w <= 1.001 and 0 <= y < y + h <= 1.001):
        raise ValueError
    left = max(0, int(x * width) - 8)
    top = max(0, int((1 - y - h) * height) - 8)
    right = min(width, round((x + w) * width) + 8)
    bottom = min(height, round((1 - y) * height) + 8)
    return [
        "-x",
        str(left),
        "-y",
        str(top),
        "-W",
        str(right - left),
        "-H",
        str(bottom - top),
    ]


def added_word_spaces(native, ocr):
    """Only allow added spaces between letters, never a removed or moved boundary."""
    left, right = (" ".join(t.split()) for t in (native, ocr))
    if len(left) >= len(right):
        return False
    i = 0
    for j, char in enumerate(right):
        if i < len(left) and left[i] == char:
            i += 1
        elif not (char == " " and right[j - 1].isalpha() and right[j + 1].isalpha()):
            return False
    return i == len(left)


# Expand only presentation ligatures in Poppler's corroborating text, never digits or signs.
LIGATURES = str.maketrans({"ﬀ": "ff", "ﬁ": "fi", "ﬂ": "fl", "ﬃ": "ffi", "ﬄ": "ffl"})


def supported_spacing(bounds, ocr, words, image):
    (x, y), (w, h) = bounds
    reference = " ".join(
        text for cx, cy, text in words if x < cx < x + w and y < 1 - cy < y + h
    )
    if reference.translate(LIGATURES).split() != ocr.split():
        return False
    second = local(
        ["tesseract", "stdin", "stdout", "-l", "deu+eng", "--psm", "6"], image
    )
    return second.decode().split() == ocr.split()


def render(page, items, png, *, read_words=None):
    if not items:
        raise ValueError
    source = png([])
    width, height = struct.unpack(">II", source[16:24])
    cards = []
    words = None
    for label, bounds, native, ocr in items:
        cropped = png(crop(bounds, width, height))
        if read_words and added_word_spaces(native, ocr):
            try:
                if words is None:
                    words = read_words()
                if supported_spacing(bounds, ocr, words, cropped):
                    print(
                        f"{label}: OCR spacing supported by Poppler and Tesseract.",
                        file=sys.stderr,
                    )
                    continue
            except (
                OSError,
                ValueError,
                ParseError,
                KeyError,
                ZeroDivisionError,
                subprocess.SubprocessError,
            ):
                print(
                    f"{label}: spacing check unavailable. Review both readings.",
                    file=sys.stderr,
                )
        i = len(cards) + 1
        image = b64encode(cropped).decode()
        pdf_text, ocr_text = difference(native, ocr)
        options = "".join(
            f'<label><input type="radio" name="item{i}" value="{value}">{caption}</label>'
            for value, caption in (
                ("PDF", "PDF text"),
                ("OCR", "OCR"),
                ("neither", "Neither"),
                ("unsure", "Not sure"),
            )
        )
        cards.append(f"""<article id="cell{i}" data-label="{label}">
<h2 tabindex="-1"><span>{i:02}</span> {label}</h2>
<div class="pair">
<div><h3>Original print</h3><img src="data:image/png;base64,{image}" alt="Original cell {label} on page {page}"></div>
<div class="readings"><h3>PDF text</h3><p>{pdf_text}</p><h3>OCR</h3><p>{ocr_text}</p></div>
</div>
<fieldset><legend>Which matches the print?</legend>{options}</fieldset>
</article>""")
    if not cards:
        return None
    template = Path(__file__).with_name("review_cells.html").read_text()
    script = template.split("<script>")[1].split("</script>")[0]
    digest = b64encode(sha256(script.encode()).digest()).decode()
    return (
        template.replace("@HASH@", digest)
        .replace("@PAGE@", str(page))
        .replace("@IMAGE@", b64encode(source).decode())
        .replace("@CARDS@", "\n".join(cards))
    )


def build(pdf, page, *, show_all=False):
    selection, data, args = selected_page(pdf, page)

    def png(rect):
        return local(
            ["pdftoppm", *args, "-singlefile", "-scale-to", "3200", *rect, "-png", "-"],
            data,
        )

    items = list(conflicts(selection["blocks"], include_typography=show_all))
    if not items:
        return None
    return render(
        page,
        items,
        png,
        read_words=None if show_all else lambda: word_centers(data, args, 1, 1),
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("page", type=int)
    parser.add_argument("pdf", type=Path)
    parser.add_argument(
        "--all",
        action="store_true",
        help="Include typography and unchecked spacing for an audit.",
    )
    args = parser.parse_args()
    try:
        html = build(args.pdf.absolute(), args.page, show_all=args.all)
        if html is None:
            print("No pending table conflicts. No file created.", file=sys.stderr)
            sys.exit(0)
        folder = Path.home() / "Library/Caches/Sjel/derive"
        folder.mkdir(parents=True, exist_ok=True, mode=0o700)
        with tempfile.NamedTemporaryFile(
            "w", dir=folder, prefix="Review-", suffix=".html", delete=False
        ) as out:
            out.write(html)
        print(out.name)
    except (
        OSError,
        ValueError,
        TypeError,
        KeyError,
        IndexError,
        struct.error,
        subprocess.SubprocessError,
    ):
        sys.exit(
            "No review created. Check the selected page, available tools and conflict count."
        )
