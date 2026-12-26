# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Reconstruct explicitly scoped Notability notebooks for local review, not vault filing."""

import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from html import escape
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory
import unicodedata
from urllib.parse import quote
from zipfile import BadZipFile, ZipFile

from recover import (
    ASSET_LIMIT,
    SESSION_LIMIT,
    allowed,
    compile_path_match,
    filename,
    matches_path,
    member_path,
    paths_from_args,
)
from stage import DATALESS, sha, verified_path

VISION_DPI = 175
VISION_BATCH = 12
HTML = (
    '<!doctype html><html lang="en"><meta charset="utf-8">'
    '<meta name="viewport" content="width=device-width">'
    "<style>body{font:1rem system-ui;max-width:60rem;margin:2rem auto;padding:0 1rem}"
    "pre{white-space:pre-wrap}h2{border-top:1px solid #aaa;padding-top:1em}</style>"
)


def run(*args, timeout=360):
    return subprocess.run(
        args,
        capture_output=True,
        check=True,
        timeout=timeout,
        env={**os.environ, "LC_ALL": "C"},
    ).stdout


def available(path):
    if getattr(path.stat(), "st_flags", 0) & DATALESS:
        raise ValueError(f"file is not hydrated locally: {path.name}")
    return path


def unpack(source, bundle):
    """Stream a single session and the known renderer inputs; no general ZIP extraction."""
    with ZipFile(source) as z:
        members = [
            (info, path)
            for info in z.infolist()
            if (path := member_path(info)) is not None
        ]
        sessions = [path for _, path in members if path.name == "Session.plist"]
        if len(sessions) != 1:
            raise ValueError("expected one readable Session.plist")
        root = sessions[0].parent
        for info, path in members:
            if not path.is_relative_to(root):
                continue
            rel = path.relative_to(root)
            if not rel.parts:
                continue
            metadata = rel.as_posix() in {"Session.plist", "metadata.plist"}
            if not metadata and rel.parts[0] not in {"Assets", "Images", "PDFs"}:
                continue
            if info.file_size > (SESSION_LIMIT if metadata else ASSET_LIMIT):
                raise ValueError(f"oversized renderer input: {rel.name}")
            dest = bundle.joinpath(*rel.parts)
            dest.parent.mkdir(parents=True, exist_ok=True)
            with z.open(info) as origin, dest.open("xb") as output:
                shutil.copyfileobj(origin, output)


def select(manifest, roots, match):
    """Resolve manifest relatives from explicit roots, never from recorded absolute paths."""
    selected = {}
    for row in manifest["notebooks"]:
        label, name, digest = row["branch"], row["note"], row["sha256"]
        if not matches_path(match, name):
            continue
        rel = PurePosixPath(name)
        root = roots.get(label)
        if (
            root is None
            or rel.suffix.casefold() != ".note"
            or rel.is_absolute()
            or ".." in rel.parts
            or "\\" in name
            or not allowed(rel)
        ):
            raise ValueError(
                "a selected notebook does not match an admitted LABEL=DIR scope"
            )
        source = root.joinpath(*rel.parts)
        resolved = source.resolve()
        if not allowed(resolved) or not resolved.is_relative_to(root.resolve()):
            raise ValueError("notebook resolves outside the admitted source")
        if (
            source.is_symlink()
            or not source.is_file()
            or sha(available(source)) != digest
        ):
            raise ValueError(f"notebook is missing, linked or changed: {name}")
        selected.setdefault(digest, (row, source))
    if not selected:
        raise ValueError("no notebooks matched the manifest and selection")
    return list(selected.values())


def attachment_paths(manifest, review, keys):
    result = defaultdict(dict)
    for asset in manifest["assets"]:
        matches = [s for s in asset["sources"] if (s["branch"], s["note"]) in keys]
        if not matches:
            continue
        path = available(verified_path(review, asset["original"]))
        if sha(path) != asset["sha256"]:
            raise ValueError(f"recovered attachment hash changed: {path.name}")
        for source in matches:
            result[source["branch"], source["note"]][source["member"]] = path
    return result


def page_count(pdf):
    match = re.search(rb"^Pages:\s+(\d+)", run("pdfinfo", pdf), re.M)
    if not match:
        raise ValueError("PDF has no readable page count")
    return int(match[1])


def verify_layers(layout, ink, pages):
    n = len(pages)
    if (
        not n
        or [p["page"] for p in pages] != list(range(1, n + 1))
        or page_count(layout) != n
        or page_count(ink) != n
    ):
        raise ValueError("layout PDF, ink PDF and layer metadata disagree on pages")
    if (
        re.search(rb"^\s*\d+\s+\d+\s+image\s", run("pdfimages", "-list", ink), re.M)
        or run("pdftotext", ink, "-").strip()
    ):
        raise ValueError("ink-only PDF contains embedded images or text")


def vision_drafts(tool, ink, pages, temp):
    drafts = {}
    failed = set()
    for start in range(0, len(pages), VISION_BATCH):
        batch = pages[start : start + VISION_BATCH]
        images = []
        for page in batch:
            prefix = temp / str(page)
            run(
                "pdftoppm",
                "-r",
                str(VISION_DPI),
                "-f",
                str(page),
                "-l",
                str(page),
                "-singlefile",
                "-png",
                ink,
                prefix,
            )
            images.append(prefix.with_suffix(".png"))
        try:
            entries = [
                json.loads(line) for line in run(tool, *images, timeout=45).splitlines()
            ]
        except (subprocess.TimeoutExpired, subprocess.CalledProcessError):
            failed.update(batch)
            continue
        by_page = {int(Path(entry["image"]).stem): entry for entry in entries}
        if len(entries) != len(batch) or set(by_page) != set(batch):
            raise ValueError("recognizer output does not cover the requested pages")
        for page, entry in by_page.items():
            if entry.get("error"):
                failed.add(page)
            else:
                drafts[page] = entry["lines"]
    return drafts, failed


def link(label, target, directory, fragment=""):
    return f'<a href="{quote(os.path.relpath(target, directory))}{fragment}">{escape(label)}</a>'


def review_notebook(row, source, assets, output, renderer, vision):
    digest = row["sha256"]
    title = unicodedata.normalize("NFC", Path(row["note"]).stem)
    folder = output / f"{filename(title) or 'Notebook'} - {digest}"
    folder.mkdir()
    layout, ink = folder / "Layout.pdf", folder / "Ink.pdf"
    with TemporaryDirectory() as tmp:
        temp = Path(tmp)
        bundle = temp / "input.nbn"
        unpack(source, bundle)
        if sha(source) != digest:
            raise ValueError("source changed during extraction")
        (folder / "layout.log").write_bytes(run(renderer, bundle, layout))
        (folder / "ink.log").write_bytes(run(renderer, bundle, ink, "--ink-only"))
        pages = json.loads(ink.with_suffix(".json").read_text(encoding="utf-8"))[
            "pages"
        ]
        verify_layers(layout, ink, pages)
        ink_pages = [p["page"] for p in pages if p["strokes"]]
        drafts, failed = (
            vision_drafts(vision, ink, ink_pages, temp) if vision else ({}, set())
        )

    report = [
        f"<h1>{escape(title)}</h1>",
        link("Register", output / "Review.html", folder),
        " · ",
        link("Typed source text", folder / "Typed.md", folder),
        "<p>Reconstructed layout may differ from Notability. Handwriting OCR is an unchecked search aid.</p>",
    ]
    typed = [f"# {title}", "", "Recovered typed text by layout page.", ""]
    typed_pages = 0
    by_name = defaultdict(list)
    for member, asset in assets.items():
        by_name[PurePosixPath(member).name].append((member, asset))
    used = set()
    for p in pages:
        i = p["page"]
        fragment = f"#page={i}"
        report += [
            f'<h2 id="p{i}">Page {i}</h2><p>{link("Layout", layout, folder, fragment)}'
        ]
        if p["strokes"]:
            report += [" · ", link("Ink", ink, folder, fragment)]
        report.append("</p>")
        fields = [("Text box", box["text"]) for box in p["text_boxes"]]
        fields += [("Flow text", "\n".join(p["flow_lines"]))]
        fields += [("Caption", caption) for caption in p["captions"]]
        fields = [(name, content) for name, content in fields if content.strip()]
        if fields:
            typed_pages += 1
            typed += [f"## Page {i}", ""]
            for name, content in fields:
                typed += [f"### {name}", "", content, ""]
                report.append(f"<strong>{name}</strong><pre>{escape(content)}</pre>")
        if i in drafts and drafts[i]:
            raw = "\n".join(line["text"] for line in drafts[i])
            report.append(
                f"<details><summary>Unchecked handwriting OCR</summary><pre>{escape(raw)}</pre></details>"
            )
        elif i in failed:
            report.append("<p>OCR failed on this page; use the ink PDF.</p>")
        names = dict.fromkeys(
            p["images"] + ([p["imported_pdf"]] if p["imported_pdf"] else [])
        )
        for name in names:
            for member, path in by_name[name]:
                used.add(member)
                label = member
                if name == p["imported_pdf"] and p["imported_page"] is not None:
                    label += f" (source page {p['imported_page']})"
                report.append(f"<p>Original: {link(label, path, folder)}</p>")
    unused = assets.keys() - used
    if unused:
        report.append("<h2>Attachments without a page match</h2>")
        report.extend(
            f"<p>{link(member, assets[member], folder)}</p>"
            for member in sorted(unused)
        )
    for name, text in (
        ("Review.html", HTML + f"<title>{escape(title)}</title>" + "\n".join(report)),
        ("Typed.md", "\n".join(typed)),
        (
            "OCR-draft.jsonl",
            "".join(
                json.dumps({"page": p, "lines": lines}, ensure_ascii=False) + "\n"
                for p, lines in sorted(drafts.items())
            ),
        ),
    ):
        (folder / name).write_text(text, encoding="utf-8")
    return {
        "branch": row["branch"],
        "note": row["note"],
        "sha256": digest,
        "review": f"{folder.name}/Review.html",
        "pages": len(pages),
        "ink_pages": len(ink_pages),
        "typed_pages": typed_pages,
        "ocr_pages": sum(bool(lines) for lines in drafts.values()),
        "ocr_failed_pages": sorted(failed),
        "attachments": len(set(assets.values())),
    }


def local_output(path, sources, review):
    path = path.expanduser().resolve()
    repo = Path(__file__).resolve().parents[2]
    if (
        not allowed(path)
        or any(p.casefold() == "mobile documents" for p in path.parts)
        or any((p / ".obsidian").is_dir() for p in path.parents)
        or any(path.is_relative_to(p.resolve()) for p in (*sources, review, repo))
    ):
        raise ValueError(
            "choose an output outside the sources, review bundle, vault and repository"
        )
    return path


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--source", required=True, action="append", metavar="LABEL=DIR")
    parser.add_argument(
        "--match", help="notebook relative-path regex; omit to select the manifest"
    )
    parser.add_argument(
        "--renderer", type=Path, required=True, help="patched notability-convert"
    )
    parser.add_argument("--vision", type=Path, help="optional compiled recognize.swift")
    parser.add_argument("--jobs", type=int, default=1)
    parser.add_argument(
        "--output", type=Path, required=True, help="new private local directory"
    )
    args = parser.parse_args(argv)
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    try:
        roots = paths_from_args(args.source)
        manifest_path = args.manifest.expanduser().absolute()
        if (
            not allowed(manifest_path)
            or not allowed(manifest_path.resolve())
            or manifest_path.is_symlink()
        ):
            raise ValueError("manifest is not an admitted local file")
        review = manifest_path.parent.resolve()
        manifest_bytes = available(manifest_path).read_bytes()
        manifest = json.loads(manifest_bytes)
        selected = select(manifest, roots, compile_path_match(args.match))
        assets = attachment_paths(
            manifest, review, {(n["branch"], n["note"]) for n, _ in selected}
        )
        output = local_output(args.output, roots.values(), review)
        renderer = args.renderer.expanduser().resolve(strict=True)
        vision = args.vision.expanduser().resolve(strict=True) if args.vision else None
        programs = [
            renderer,
            "pdfinfo",
            "pdfimages",
            "pdftotext",
            *([vision, "pdftoppm"] if vision else []),
        ]
        if missing := [str(p) for p in programs if shutil.which(p) is None]:
            raise ValueError("missing executable: " + ", ".join(missing))
        provenance = {
            "manifest_sha256": sha256(manifest_bytes).hexdigest(),
            "renderer_sha256": sha(renderer),
            "vision_sha256": sha(vision) if vision else None,
        }
        output.mkdir(mode=0o700)
    except (OSError, ValueError, KeyError, re.error) as error:
        parser.error(str(error))

    def one(pair):
        row, source = pair
        try:
            key = row["branch"], row["note"]
            return review_notebook(
                row, source, assets.get(key, {}), output, renderer, vision
            )
        except (
            BadZipFile,
            OSError,
            ValueError,
            KeyError,
            RuntimeError,
            subprocess.SubprocessError,
        ) as error:
            return {
                "branch": row["branch"],
                "note": row["note"],
                "sha256": row["sha256"],
                "error": str(error),
            }

    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        rows = list(pool.map(one, selected))
    ok = [r for r in rows if "review" in r]
    failed = [r for r in rows if "error" in r]
    totals = Counter()
    for row in ok:
        totals.update(
            {k: row[k] for k in ("pages", "ink_pages", "typed_pages", "ocr_pages")}
        )
    receipt = {**provenance, "counts": dict(totals), "notebooks": ok, "failed": failed}
    (output / "layers.json").write_text(
        json.dumps(receipt, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    entries = [
        f"<li>{link(row['note'], output / row['review'], output)} — {row['pages']} pages</li>"
        for row in ok
    ]
    (output / "Review.html").write_text(
        HTML
        + "<title>Notebook layers</title><h1>Notebook layers</h1><ul>"
        + "".join(entries)
        + f"</ul><p>{len(failed)} failed notebook(s). See layers.json for provenance and failures.</p>",
        encoding="utf-8",
    )
    print(
        f"{len(ok)} notebook(s) reconstructed; {totals['pages']} pages; {len(failed)} failed. {output / 'Review.html'}"
    )
    return bool(failed)


if __name__ == "__main__":
    raise SystemExit(main())
