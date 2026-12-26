# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Recover Notability attachment bytes and stage local review copies; never file them."""

import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict, dataclass, field
import hashlib
from html import escape
import json
import math
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import shutil
import stat
import subprocess
import tempfile
from unicodedata import normalize
from urllib.parse import quote
from zipfile import ZipFile

BLOCKED = {"identity", "_private", "credentials", "_credentials", ".git"}
IMAGE_EXTS = {
    ".jpg",
    ".jpeg",
    ".png",
    ".tif",
    ".tiff",
    ".heic",
    ".webp",
    ".gif",
    ".bmp",
}
ASSET_LIMIT = 100 * 1024**2
SESSION_LIMIT = 48 * 1024**2
PREVIEW_SIZE = 480
OCR_SIZE = 2000
COPY_DPI = 300
MIN_WORDS = 35
ENV = {**os.environ, "OMP_THREAD_LIMIT": "1", "MAGICK_THREAD_LIMIT": "1"}
WORDS = re.compile(r"[^\W\d_]{3,}", re.UNICODE)
TASK = re.compile(
    r"\b(?:aufgabe[nr]?\s*\d|aufgabenstellung|arbeitsbl[aä]tt\w*|arbeitsauftr[aä]\w*|klausurtraining|worksheet|(?:exercise|task|question)\s*\d|assignment)\b",
    re.I,
)
MATERIAL = re.compile(r"\bM\s*(\d{1,2})(?=\s*[:.\-–])", re.I)
CAPTION = re.compile(r"^\s*(?:M\s*[\diIl]+|Abb\.?\s*\d+)\s*:", re.I)
XBERG = [
    "xberg",
    "--log-level",
    "error",
    "extract",
    "--no-config-discovery",
    "--no-cache",
    "true",
    "--ocr",
    "true",
    "--ocr-backend",
    "tesseract",
    "--force-ocr",
    "true",
    "--max-threads",
    "1",
    "--format",
    "json",
]


@dataclass
class Asset:
    sha256: str
    original: str
    sources: list[dict] = field(default_factory=list)
    preview: str | None = None
    searchable: str | None = None
    title: str = ""
    text: str = ""
    text_source: str | None = None
    topic: str = "Needs review"
    topic_evidence: dict = field(default_factory=dict)
    kind: str = "image — review"
    orientation: str = "not applicable"
    rotation: int | None = None
    warnings: list[str] = field(default_factory=list)


def allowed(path):
    return not any(p.casefold() in BLOCKED for p in path.parts)


def paths_from_args(specs):
    result = {}
    for spec in specs:
        label, sep, value = spec.partition("=")
        if (
            not sep
            or not label
            or not value
            or label in result
            or not re.fullmatch(r"[\w -]+", label)
        ):
            raise ValueError(f"expected a unique LABEL=DIR, got {spec!r}")
        p = Path(value).expanduser().absolute()
        if (
            not allowed(p)
            or not allowed(p.resolve())
            or p.is_symlink()
            or not p.is_dir()
        ):
            raise ValueError(f"not an admitted local directory: {p}")
        result[label] = p
    return result


def compile_path_match(pattern):
    return re.compile(normalize("NFC", pattern)) if pattern else None


def matches_path(match, relative):
    return match is None or match.search(normalize("NFC", str(relative))) is not None


def note_paths(root):
    for directory, dirs, files in os.walk(root, followlinks=False):
        base = Path(directory)
        dirs[:] = sorted(
            d for d in dirs if allowed(Path(d)) and not (base / d).is_symlink()
        )
        for name in sorted(files):
            p = base / name
            if (
                p.suffix.casefold() == ".note"
                and not p.is_symlink()
                and p.is_file()
                and not name.startswith("._")
            ):
                yield p


def member_path(info):
    p = PurePosixPath(info.filename)
    if p.is_absolute() or ".." in p.parts or "\\" in info.filename or not allowed(p):
        return None
    if info.is_dir() or stat.S_ISLNK(info.external_attr >> 16):
        return None
    return p


def session_metadata(data):
    """Read only placement fields from the keyed archive; never instantiate archived classes."""
    doc = plistlib.loads(data)
    objects = doc["$objects"]

    def get(x):
        return objects[x.data] if isinstance(x, plistlib.UID) else x

    def mapping(x):
        x = get(x)
        if not isinstance(x, dict):
            return {}
        if "NS.keys" in x:
            return dict(
                zip(map(get, x["NS.keys"]), x.get("NS.objects", []), strict=True)
            )
        return {
            **x,
            **{
                get(v): x[k.replace("NS.key.", "NS.object.", 1)]
                for k, v in x.items()
                if k.startswith("NS.key.")
            },
        }

    def array(x):
        x = get(x)
        if isinstance(x, dict):
            x = get(x.get("NS.objects", []))
        return x if isinstance(x, list) else []

    def image_refs(value, seen, depth=0):
        if depth > 12:
            return set()
        if isinstance(value, plistlib.UID):
            if value.data in seen:
                return set()
            seen.add(value.data)
        value = get(value)
        if isinstance(value, str) and value.startswith("Images/"):
            return {value}
        children = (
            value.values()
            if isinstance(value, dict)
            else value
            if isinstance(value, list)
            else ()
        )
        return set().union(*(image_refs(v, seen, depth + 1) for v in children))

    top = doc["$top"]
    root = mapping(top.get("root", top.get("$0")))
    rich = mapping(root.get("richText"))
    if not rich:
        raise ValueError("missing richText placement data")
    placements = defaultdict(list)
    for entry in array(rich.get("mediaObjects")):
        media = mapping(entry)
        refs = set().union(
            *(
                image_refs(media.get(key), set())
                for key in ("contentSnapshot", "figure")
            )
        )
        for ref in sorted(refs):
            placements[ref].append(
                {
                    "rotation_raw": get(media.get("rotationDegrees")),
                    "document_origin": get(media.get("documentOrigin")),
                }
            )

    paper = mapping(root.get("NBNoteTakingSessionDocumentPaperLayoutModelKey"))
    layout = array(paper.get("pageLayoutArray")) or array(rich.get("pageLayoutArray"))
    pdf_pages = defaultdict(list)
    for i, entry in enumerate(layout, 1):
        row = mapping(entry)
        name = get(row.get("kPageLayoutPDFFileNameKey"))
        if not isinstance(name, str) or name == "$null":
            name = get(mapping(row.get("kPageLayoutPDFFileKey")).get("pdfFileName"))
        page = get(row.get("kPageLayoutPDFPageNumberKey"))
        n = get(row.get("kPageLayoutDocumentPageNumberKey"))
        if isinstance(name, str) and isinstance(page, int) and 1 <= page <= 1_000_000:
            pdf_pages["PDFs/" + name].append(
                {
                    "notebook_page": n if isinstance(n, int) and n > 0 else i,
                    "attachment_page": page,
                }
            )
    return placements, pdf_pages


def angle(raw):
    if (
        not isinstance(raw, (int, float))
        or isinstance(raw, bool)
        or not math.isfinite(raw)
    ):
        return None
    # Legacy snapshots use radians for small values despite the field name.
    degrees = math.degrees(raw) if abs(raw) <= math.tau + 0.0001 else raw
    quarter = round(degrees / 90) * 90
    return quarter % 360 if abs(degrees - quarter) <= 0.25 else None


def orient(asset):
    refs = [p for s in asset.sources for p in s["media_placements"]]
    if not refs:
        return None, "no stored placement — review"
    angles = {angle(p["rotation_raw"]) for p in refs}
    if len(angles) != 1 or None in angles:
        return None, "conflicting or non-right-angle placement — review"
    (rotation,) = angles
    return rotation, "stored rotation"


def command(argv, timeout=45):
    return subprocess.run(
        argv, env=ENV, capture_output=True, timeout=timeout, check=True
    ).stdout


def pdf_image_pages(pdf, hashes, work):
    """Verify page links by exact attachment bytes; never use approximate image matching."""
    rows = command(["pdfimages", "-list", pdf]).decode().splitlines()[2:]
    pages = {
        int(items[1]): int(items[0])
        for row in rows
        if len(items := row.split()) > 2 and items[2] == "image"
    }
    found = defaultdict(set)
    if not pages:
        return found
    with tempfile.TemporaryDirectory(dir=work) as td:
        command(["pdfimages", "-all", pdf, Path(td) / "image"], timeout=120)
        for path in Path(td).iterdir():
            match = re.fullmatch(r"image-(\d+)\.[\w]+", path.name)
            if not match or (index := int(match[1])) not in pages:
                continue
            with path.open("rb") as f:
                digest = hashlib.file_digest(f, "sha256").hexdigest()
            if digest in hashes:
                found[digest].add(pages[index])
    return found


def render_for(branch, rel, renders, flat):
    candidates = []
    if branch in renders:
        candidates.append(renders[branch] / rel.with_suffix(".pdf"))
    if branch in flat:
        candidates.append(flat[branch] / rel.with_suffix(".pdf").name)
    existing = [
        p
        for p in candidates
        if p.is_file() and not p.is_symlink() and allowed(p.resolve())
    ]
    if len(existing) > 1:
        raise ValueError(f"ambiguous rendered notebook: {branch}/{rel}")
    return existing[0] if existing else None


def inventory(sources, renders, flat, match, output):
    assets, notebooks = {}, []
    for branch, root in sources.items():
        for note in note_paths(root):
            rel = note.relative_to(root)
            if not matches_path(match, rel):
                continue
            with note.open("rb") as f:
                note_hash = hashlib.file_digest(f, "sha256").hexdigest()
            record = {
                "branch": branch,
                "note": rel.as_posix(),
                "source_path": str(note),
                "sha256": note_hash,
                "rendered_pdf": None,
                "warnings": [],
            }
            notebooks.append(record)
            references = []
            with ZipFile(note) as z:
                safe = [
                    (p, i) for i in z.infolist() if (p := member_path(i)) is not None
                ]
                sessions = [(p, i) for p, i in safe if p.name == "Session.plist"]
                if len(sessions) != 1 or sessions[0][1].file_size > SESSION_LIMIT:
                    raise ValueError(
                        f"{branch}/{rel}: expected one bounded Session.plist"
                    )
                bundle, source = sessions[0]
                root_member = bundle.parent
                try:
                    img_refs, pdf_refs = session_metadata(z.read(source))
                except (
                    ValueError,
                    TypeError,
                    KeyError,
                    IndexError,
                    plistlib.InvalidFileException,
                ):
                    img_refs, pdf_refs = {}, {}
                    record["warnings"].append(
                        "Could not read placement metadata; assets were still recovered."
                    )
                for p, info in safe:
                    if not p.is_relative_to(root_member):
                        continue
                    member = p.relative_to(root_member)
                    if not member.parts or member.parts[0] not in {"Images", "PDFs"}:
                        continue
                    ext = member.suffix.casefold().replace(".jpeg", ".jpg")
                    if (member.parts[0] == "Images" and ext not in IMAGE_EXTS) or (
                        member.parts[0] == "PDFs" and ext != ".pdf"
                    ):
                        record["warnings"].append(f"Unsupported attachment: {member}")
                        continue
                    if info.file_size > ASSET_LIMIT:
                        raise ValueError(
                            f"{branch}/{rel}: {member} exceeds the attachment size limit"
                        )
                    raw = z.read(info)
                    h = hashlib.sha256(raw).hexdigest()
                    if h not in assets:
                        dst = f"originals/{h}{ext}"
                        (output / dst).write_bytes(raw)
                        assets[h] = Asset(h, dst)
                    name = member.as_posix()
                    ref = {
                        "branch": branch,
                        "note": rel.as_posix(),
                        "member": name,
                        "media_placements": img_refs.get(name, []),
                        "notability_pdf_pages": pdf_refs.get(name, []),
                        "rendered_pdf": None,
                        "exact_render_pages": [],
                    }
                    references.append((h, ref))
                    assets[h].sources.append(ref)
            rendered = render_for(branch, rel, renders, flat)
            if rendered:
                record["rendered_pdf"] = str(rendered)
                try:
                    matches = pdf_image_pages(
                        rendered, {h for h, _ in references}, output
                    )
                except (OSError, subprocess.SubprocessError, ValueError):
                    matches = {}
                    record["warnings"].append(
                        "Exact rendered-page matching failed; source assets remain available."
                    )
                for h, ref in references:
                    ref["rendered_pdf"] = str(rendered)
                    ref["exact_render_pages"] = sorted(matches.get(h, ()))
            print(
                f"Inventory: {branch}/{rel} · {len(references)} asset references",
                flush=True,
            )
    if not notebooks:
        raise ValueError("no notebooks match the selected sources")
    return assets, notebooks


def compile_topics(raw):
    if not isinstance(raw, dict) or not all(isinstance(v, list) for v in raw.values()):
        raise ValueError("topic rules must map labels to lists of regular expressions")
    return {
        label: [re.compile(p, re.I) for p in patterns]
        for label, patterns in raw.items()
    }


def propose(title, text, topics):
    evidence = {}
    scores = {}
    for label, patterns in topics.items():
        found = [m[0] for p in patterns if (m := p.search(text))]
        if not found:
            continue
        evidence[label] = found
        scores[label] = len(found) + 2 * sum(bool(p.search(title)) for p in patterns)
    ranking = sorted(scores, key=lambda k: (-scores[k], k))
    if (
        not ranking
        or scores[ranking[0]] < 2
        or (len(ranking) > 1 and scores[ranking[0]] <= scores[ranking[1]])
    ):
        return "Needs review", evidence
    return ranking[0], evidence


def suggested_title(text):
    for line in text.splitlines()[:24]:
        line = " ".join(line.strip(" –—:-|_").split())
        tokens = WORDS.findall(line)
        if (
            not CAPTION.match(line)
            and 4 <= len(line) <= 105
            and len(tokens) >= 2
            and sum(map(len, tokens)) >= len(line) * 0.54
        ):
            return line
    return ""


def filename(title):
    return re.sub(r"[^\w .-]+", "-", title, flags=re.UNICODE).strip(".- ")[:80]


def xberg_text(path, language):
    return json.loads(command([*XBERG, "--ocr-language", language, path], timeout=60))[
        "result"
    ]["content"].strip()


def build_searchable(original, rotation, temp, dest, expected_words, language="deu"):
    image = temp / "full.png"
    command(
        [
            "magick",
            f"{original}[0]",
            "-auto-orient",
            "-rotate",
            str(rotation),
            "-background",
            "white",
            "-alpha",
            "remove",
            "-alpha",
            "off",
            image,
        ]
    )
    candidate = temp / "searchable.pdf"
    command(
        [
            "ocrmypdf",
            "--image-dpi",
            str(COPY_DPI),
            "--output-type",
            "pdf",
            "--rasterizer",
            "pypdfium",
            "--optimize",
            "0",
            "--jobs",
            "1",
            "--tesseract-pagesegmode",
            "11",
            "--tesseract-timeout",
            "35",
            "-l",
            language,
            image,
            candidate,
        ],
        timeout=100,
    )
    actual = command(["pdftotext", candidate, "-"]).decode("utf-8", "replace")
    if len(WORDS.findall(actual)) < max(MIN_WORDS, expected_words // 3):
        raise ValueError("text layer did not meet the worksheet verification threshold")
    dest.parent.mkdir(exist_ok=True, parents=True)
    shutil.move(candidate, dest)


def process(asset, output, topics, searchable, language="deu"):
    original = output / asset.original
    is_pdf = original.suffix == ".pdf"
    try:
        if is_pdf:
            asset.kind = "original PDF"
            asset.text = (
                command(["pdftotext", "-layout", original, "-"])
                .decode("utf-8", "replace")
                .strip()
            )
            asset.text_source = "embedded PDF text" if asset.text else None
            if len(WORDS.findall(asset.text)) < MIN_WORDS:
                asset.warnings.append(
                    "Little embedded text; inspect the original before filing."
                )
        else:
            asset.rotation, asset.orientation = orient(asset)
            with tempfile.TemporaryDirectory(dir=output) as d:
                temp = Path(d)
                base = temp / "ocr.png"
                command(
                    [
                        "magick",
                        f"{original}[0]",
                        "-auto-orient",
                        "-rotate",
                        str(asset.rotation or 0),
                        "-resize",
                        f"{OCR_SIZE}x{OCR_SIZE}>",
                        base,
                    ]
                )
                thumb = f"previews/{asset.sha256}.jpg"
                command(
                    [
                        "magick",
                        base,
                        "-resize",
                        f"{PREVIEW_SIZE}x{PREVIEW_SIZE}>",
                        output / thumb,
                    ]
                )
                asset.preview = thumb
                asset.text = xberg_text(base, language)
                asset.text_source = f"Xberg OCR ({language})"
                total = len(WORDS.findall(asset.text))
                if total >= MIN_WORDS and (
                    TASK.search(asset.text)
                    or len(set(MATERIAL.findall(asset.text))) >= 2
                ):
                    asset.kind = "worksheet candidate"
                asset.title = suggested_title(asset.text)
                asset.topic, asset.topic_evidence = propose(
                    asset.title, asset.text, topics
                )
                if (
                    searchable
                    and asset.kind == "worksheet candidate"
                    and asset.rotation is not None
                    and asset.title
                ):
                    name = filename(asset.title) or "Worksheet"
                    folder = filename(asset.topic) or "Needs review"
                    dest = f"searchable/{folder}/{name} - {asset.sha256[:12]}.pdf"
                    build_searchable(
                        original, asset.rotation, temp, output / dest, total, language
                    )
                    asset.searchable = dest
        if not asset.title:
            asset.title = suggested_title(asset.text)
        if is_pdf:
            asset.topic, asset.topic_evidence = propose(asset.title, asset.text, topics)
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as e:
        asset.warnings.append(
            f"Preview, OCR or searchable export needs review: {type(e).__name__}"
        )
    return asset


def link(path, title):
    return (
        f'<a href="{escape(quote(path, safe=":/#="), quote=True)}">{escape(title)}</a>'
    )


def report(output, assets, notebooks):
    entries = sorted(
        assets.values(),
        key=lambda a: (a.topic == "Needs review", a.topic, a.title or "~", a.sha256),
    )
    count_pdf = sum(a.original.endswith(".pdf") for a in entries)
    candidates = sum(a.kind == "worksheet candidate" for a in entries)
    copies = sum(bool(a.searchable) for a in entries)
    html = [
        '<!doctype html><html lang="en"><meta charset="utf-8"><title>Notability attachment review</title>',
        '<meta name="viewport" content="width=device-width,initial-scale=1">',
        "<style>body{font:16px/1.5 system-ui;max-width:76rem;margin:2rem auto;padding:0 1rem}"
        "article{border-top:1px solid #aaa;padding:1rem 0;display:grid;grid-template-columns:minmax(0,16rem) 1fr;gap:1rem}"
        "img{max-width:100%;max-height:18rem}p,ul{margin:.4rem 0}h3{margin:0}summary{cursor:pointer}"
        "@media(max-width:600px){article{grid-template-columns:1fr}}</style>",
        "<h1>Notability attachment review</h1>",
        f"<p>{len(entries) - count_pdf} distinct images and {count_pdf} original PDFs from {len(notebooks)} notebook files. "
        f"{candidates} worksheet candidates; {copies} verified searchable copies.</p>",
        "<p>Titles, topics and grouping are suggestions. Copies are single assets, not reconstructed documents. "
        "Compare annotations with the notebook page before filing. OCR is not a transcription of record.</p>",
        '<p><a href="manifest.json">Provenance and OCR manifest</a></p>',
    ]
    topics = Counter(a.topic for a in entries)
    anchors = {topic: f"topic-{i}" for i, topic in enumerate(topics, 1)}
    html.append(
        '<nav aria-label="Topics">'
        + " · ".join(link("#" + anchors[k], f"{k} ({n})") for k, n in topics.items())
        + "</nav>"
    )
    if copies:
        html.append(
            f"<details><summary>Jump to searchable copies ({copies})</summary><ul>"
        )
        html.extend(
            f"<li>{link('#' + a.sha256, a.title)} · {escape(a.topic)}</li>"
            for a in entries
            if a.searchable
        )
        html.append("</ul></details>")
    for note in notebooks:
        for warning in note["warnings"]:
            html.append(
                f"<p><strong>Notebook warning:</strong> {escape(note['branch'] + '/' + note['note'] + ': ' + warning)}</p>"
            )
    current = None
    for a in entries:
        if current != a.topic:
            current = a.topic
            html.append(f'<h2 id="{anchors[current]}">{escape(current)}</h2>')
        image = (
            f'<img loading="lazy" src="{a.preview}" alt="Attachment preview">'
            if a.preview
            else ""
        )
        title = a.title or PurePosixPath(a.sources[0]["member"]).name
        html.append(
            f'<article id="{a.sha256}"><div>{image}</div><div><h3>{escape(title)}</h3>'
        )
        html.append(
            f"<p>{escape(a.kind)} · {escape(a.orientation)}"
            + (f" ({a.rotation}°)" if a.rotation else "")
            + "</p>"
        )
        html.append(
            "<p>"
            + link(a.original, "Original attachment")
            + (f" · {link(a.searchable, 'Searchable copy')}" if a.searchable else "")
            + "</p>"
        )
        for warning in a.warnings:
            html.append(f"<p><strong>Review:</strong> {escape(warning)}</p>")
        if a.topic_evidence:
            bullets = "; ".join(
                f"{k}: {', '.join(v)}" for k, v in a.topic_evidence.items()
            )
            html.append(f"<p>{escape(bullets)}</p>")
        html.append(
            f"<details><summary>Source placements ({len(a.sources)})</summary><ul>"
        )
        for ref in a.sources:
            label = escape(f"{ref['branch']}/{ref['note']} → {ref['member']}")
            page_links = []
            if ref["rendered_pdf"]:
                pdf = Path(ref["rendered_pdf"]).as_uri()
                page_links = [
                    f'<a href="{escape(pdf, quote=True)}#page={p}">Export p. {p}</a>'
                    for p in ref["exact_render_pages"]
                ]
                if not page_links:
                    page_links = [
                        f'<a href="{escape(pdf, quote=True)}">Notebook PDF (page not byte-matched)</a>'
                    ]
            pdf_pages = [
                str(row["notebook_page"]) for row in ref["notability_pdf_pages"]
            ]
            if pdf_pages:
                page_links.append("Notability layout p. " + ", ".join(pdf_pages))
            html.append(
                f"<li>{label}"
                + (" · " + " · ".join(page_links) if page_links else "")
                + "</li>"
            )
        html.append("</ul></details>")
        if a.text:
            html.append(
                f"<details><summary>{escape(a.text_source or 'Text')} — excerpt</summary><p>{escape(' '.join(a.text.split())[:450])}</p></details>"
            )
        html.append("</div></article>")
    html.append("</html>")
    (output / "Review.html").write_text("\n".join(html), encoding="utf-8")
    manifest = {
        "schema": 1,
        "notebooks": notebooks,
        "assets": [asdict(a) for a in entries],
    }
    (output / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    print(
        f"{len(entries)} unique assets · {candidates} worksheet candidates · {copies} searchable copies",
        flush=True,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", action="append", required=True, metavar="LABEL=DIR")
    parser.add_argument(
        "--rendered",
        action="append",
        default=[],
        metavar="LABEL=DIR",
        help="mirrored PDF export tree",
    )
    parser.add_argument(
        "--flat-rendered",
        action="append",
        default=[],
        metavar="LABEL=DIR",
        help="folder holding moved notebook PDFs",
    )
    parser.add_argument(
        "--match",
        help="only process relative .note paths matching this regular expression",
    )
    parser.add_argument(
        "--topics", type=Path, help="JSON map of topic labels to regex patterns"
    )
    parser.add_argument(
        "--output",
        type=Path,
        required=True,
        help="new folder for a staged review (must not exist)",
    )
    parser.add_argument(
        "--searchable",
        action="store_true",
        help="make verified searchable copies of worksheet candidates",
    )
    parser.add_argument(
        "--language", choices=("deu", "eng", "fra", "spa"), default="deu"
    )
    parser.add_argument(
        "--jobs", type=int, choices=range(1, 13), default=6, metavar="1–12"
    )
    args = parser.parse_args()
    sources, renders, flat = map(
        paths_from_args, (args.source, args.rendered, args.flat_rendered)
    )
    if not (renders.keys() | flat.keys()) <= sources.keys():
        parser.error("rendered branch labels must match a source branch")
    dest = args.output.expanduser().absolute()
    if (
        not allowed(dest)
        or not allowed(dest.resolve())
        or dest.exists()
        or dest.is_symlink()
    ):
        parser.error("output must be a new admitted path")
    if not dest.parent.is_dir() or any(
        dest.is_relative_to(p) for p in sources.values()
    ):
        parser.error("use a pre-existing review parent outside the source trees")
    required = (
        {"magick", "xberg", "pdftotext"}
        | ({"pdfimages"} if renders or flat else set())
        | ({"ocrmypdf"} if args.searchable else set())
    )
    if missing := sorted(c for c in required if not shutil.which(c)):
        parser.error("missing local CLI: " + ", ".join(missing))
    if args.topics and (
        not allowed(args.topics.absolute()) or not allowed(args.topics.resolve())
    ):
        parser.error("topic rules must be outside protected paths")
    topics = (
        compile_topics(json.loads(args.topics.read_text(encoding="utf-8")))
        if args.topics
        else {}
    )
    with tempfile.TemporaryDirectory(
        dir=dest.parent, prefix=".notability-recovery-"
    ) as tmp:
        output = Path(tmp) / "review"
        for sub in ("originals", "previews"):
            (output / sub).mkdir(parents=True, mode=0o700)
        output.chmod(0o700)
        assets, notes = inventory(
            sources, renders, flat, compile_path_match(args.match), output
        )
        with ThreadPoolExecutor(max_workers=args.jobs) as pool:
            for i, _ in enumerate(
                pool.map(
                    lambda a: process(
                        a, output, topics, args.searchable, args.language
                    ),
                    assets.values(),
                ),
                1,
            ):
                if i % 20 == 0:
                    print(f"Processed: {i}/{len(assets)} assets", flush=True)
        report(output, assets, notes)
        if dest.exists() or dest.is_symlink():
            raise FileExistsError(dest)
        output.rename(dest)
    print(dest / "Review.html")


if __name__ == "__main__":
    main()
