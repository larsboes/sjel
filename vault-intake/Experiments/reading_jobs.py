# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Prepare, verify or review explicit local PDF selections. Never scan a folder."""

import argparse
from base64 import b64encode
from contextlib import contextmanager
import fcntl
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time
from urllib.parse import unquote, urlsplit

from check_reading import READER, local

ROOT = Path.home() / "Library/Caches/Sjel/derive/readings-v1"
SCHEMA = 1
# Leave one day for the daily sweep. A hit never changes the creation time.
LIFETIME = 29 * 86400
FILES = {
    "manifest.json",
    "reading.md",
    "reading.json",
    "proposals.json",
    "receipt.json",
}
SEARCH = "search.json"
JOB_FILES = FILES | {SEARCH}
PREVIEW = {"review.html", "expiry.json"}
MAX_PREVIEW_PAGES = 40
MAX_PREVIEW_BYTES = 64 * 1024 * 1024


class Refused(Exception):
    pass


def require(condition, reason="Invalid job. Keep the original and inspect the cache."):
    if not condition:
        raise Refused(reason)


def encode(value):
    return json.dumps(
        value,
        ensure_ascii=False,
        sort_keys=True,
        separators=(",", ":"),
        allow_nan=False,
    ).encode()


def digest(data):
    return sha256(data).hexdigest()


def private(path, directory=False):
    meta = path.lstat()
    kind = stat.S_ISDIR if directory else stat.S_ISREG
    require(
        kind(meta.st_mode) and meta.st_uid == os.getuid() and not meta.st_mode & 0o077
    )
    require(directory or meta.st_nlink == 1)
    return meta


@contextmanager
def locked(root):
    require(
        root.is_absolute() and root.resolve() == root,
        "The cache path must not use links.",
    )
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    private(root, True)
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(fd)


def entries(folder, allowed):
    private(folder, True)
    files = set(folder.iterdir())
    for item in files:
        require(item.name in allowed)
        private(item)
    return files


def discard(folder, allowed):
    for item in entries(folder, allowed):
        item.unlink()
    folder.rmdir()


def expire(root, now):
    removed = blocked = 0
    for folder in root.iterdir():
        if not re.fullmatch(
            r"(?:[a-f0-9]{64}|(?:work|view)-[a-z0-9_]{8,})", folder.name
        ):
            continue
        try:
            meta = private(folder, True)
            born = getattr(meta, "st_birthtime", meta.st_mtime)
            view = folder.name.startswith("view-")
            if now - born < LIFETIME:
                receipt_path = folder / ("expiry.json" if view else "receipt.json")
                if os.path.lexists(receipt_path):
                    private(receipt_path)
                    try:
                        born = min(
                            born,
                            float(json.loads(receipt_path.read_bytes())["created"]),
                        )
                    except (ValueError, TypeError, KeyError):
                        pass
            if folder.name.startswith("work-") or now - born >= LIFETIME:
                allowed = PREVIEW if view else JOB_FILES
                discard(
                    folder,
                    JOB_FILES | PREVIEW if folder.name.startswith("work-") else allowed,
                )
                removed += 1
        except (OSError, Refused):
            blocked += 1
    require(
        not blocked,
        f"Cleanup blocked in {blocked} folders. Check permissions, links and unexpected files.",
    )
    return removed


def publish(root, contents, key=None):
    stage = Path(tempfile.mkdtemp(prefix="work-", dir=root))
    try:
        for name, body in contents.items():
            require(name in FILES | PREVIEW)
            with open(stage / name, "xb", opener=private_open) as out:
                out.write(body)
                out.flush()
                os.fsync(out.fileno())
        target = root / (key or stage.name.replace("work-", "view-", 1))
        require(
            not os.path.lexists(target),
            "A job already exists. Verify it before retrying.",
        )
        stage.rename(target)
        return target
    except BaseException:
        discard(stage, FILES | PREVIEW)
        raise


def private_open(name, flags):
    return os.open(name, flags, 0o600)


def snapshot(path, page):
    flags = ["--page", str(page)] if page is not None else []
    info = json.loads(local([READER, "--snapshot", *flags, path]))
    url = urlsplit(info["source"])
    require(url.scheme == "file" and not url.netloc and unquote(url.path) == str(path))
    require(re.fullmatch(r"[a-f0-9]{64}", info["sha256"]))
    require(0 < info["bytes"] <= 100 * 1024 * 1024)
    require(
        1 <= page <= info["pageCount"]
        if page is not None
        else 1 <= info["pageCount"] <= 150
    )
    return info


def manifest(path, page, vision, binary):
    info = snapshot(path, page)
    return {
        "schema": SCHEMA,
        "operation": "read-pdf",
        "input": info,
        "pages": [page] if page is not None else list(range(1, info["pageCount"] + 1)),
        "selection": page,
        "engine": "vision" if vision else "automatic",
        "backend": "PDFKit+RecognizeDocuments",
        "layout": "blocks-and-cells",
        "readerSHA256": binary,
    }


def proposals(document):
    # Ask for a source check, not an amount. The row probe cannot safely decide what is due.
    pages = []
    for page in document["pages"]:
        tables = []
        for block in page["blocks"]:
            if block["kind"] != "table":
                continue
            conflicts = []
            for r, row in enumerate(block.get("cells", []), 1):
                for c, cell in enumerate(row, 1):
                    if cell["status"] == "conflict":
                        conflicts.append([r, c])
            tables.append({"rows": len(block["rows"]), "conflicts": conflicts})
        pages.append(
            {
                "page": page["number"],
                "warnings": len(page["warnings"]),
                "empty": not page["blocks"],
                "tables": tables,
                "methods": sorted({b["method"] for b in page["blocks"]}),
                "action": "compare-page",
                "decision": None,
            }
        )
    return {"schema": SCHEMA, "sourceSHA256": document["sha256"], "pages": pages}


def validate(plan, document, markdown):
    info = plan["input"]
    require(
        document["source"] == info["source"] and document["sha256"] == info["sha256"]
    )
    require([p["number"] for p in document["pages"]] == plan["pages"])
    headings = [line for line in markdown.splitlines() if line.startswith("## [Page ")]
    require(
        headings
        == [f"## [Page {n}](<{info['source']}#page={n}>)" for n in plan["pages"]]
    )


def receipt(key, parts, started, elapsed):
    return {
        "schema": SCHEMA,
        "job": key,
        "status": "complete",
        "created": started,
        "expires": started + LIFETIME,
        "elapsedMS": elapsed,
        "artifacts": {name: digest(data) for name, data in parts.items()},
    }


def verify(folder, plan):
    require({p.name for p in entries(folder, JOB_FILES)} - {SEARCH} == FILES)
    parts = {name: (folder / name).read_bytes() for name in FILES - {"receipt.json"}}
    record = json.loads((folder / "receipt.json").read_bytes())
    require(
        parts["manifest.json"] == encode(plan) and folder.name == digest(encode(plan))
    )
    require(
        record == receipt(folder.name, parts, record["created"], record["elapsedMS"])
    )
    require(
        record["created"] <= time.time() < record["expires"],
        "Job expired or clock changed. Run cleanup.",
    )
    document = json.loads(parts["reading.json"])
    validate(plan, document, parts["reading.md"].decode())
    tasks = proposals(document)
    require(parts["proposals.json"] == encode(tasks))
    return document, tasks, record["created"]


def process(root, path, page, vision, binary, create):
    started = time.time()
    plan = manifest(path, page, vision, binary)
    key = digest(encode(plan))
    folder = root / key
    hit = os.path.lexists(folder)
    if not hit:
        require(create, "No current cache entry. Run the same selection first.")
        flags = ["--page", str(page)] if page is not None else []
        if vision:
            flags.append("--vision")
        result = json.loads(local([READER, "--json", *flags, path]))
        doc = result["document"]
        validate(plan, doc, result["markdown"])
        parts = {
            "manifest.json": encode(plan),
            "reading.json": encode(doc),
            "reading.md": result["markdown"].encode(),
            "proposals.json": encode(proposals(doc)),
        }
        require(
            snapshot(path, page) == plan["input"]
            and digest(READER.read_bytes()) == binary,
            "Source or reader changed during extraction.",
        )
        parts["receipt.json"] = encode(
            receipt(key, parts, started, round(1000 * (time.time() - started)))
        )
        publish(root, parts, key)
    try:
        document, tasks, created = verify(folder, plan)
    except (Refused, OSError, ValueError, TypeError, KeyError) as error:
        raise Refused(f"Cannot verify job={key}. Inspect its cache folder.") from error
    require(
        snapshot(path, page) == plan["input"], "Source changed during verification."
    )
    return key, hit, document, tasks, created


def preview(root, batch):
    pages = []
    used = 0
    oldest = min(item[4] for item in batch)
    for index, (path, selection, _, document, _) in enumerate(batch, 1):
        info = snapshot(path, selection)
        require(info["sha256"] == document["sha256"])
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), "rb") as source:
            data = source.read(info["bytes"] + 1)
        require(digest(data) == info["sha256"])
        for page in document["pages"]:
            n = str(page["number"])
            image = local(
                [
                    "pdftoppm",
                    "-cropbox",
                    "-f",
                    n,
                    "-l",
                    n,
                    "-singlefile",
                    "-scale-to",
                    "1800",
                    "-jpeg",
                    "-",
                ],
                data,
            )
            require(image.startswith(b"\xff\xd8") and image.endswith(b"\xff\xd9"))
            pages.append(
                {
                    "file": index,
                    "title": path.name,
                    "page": page,
                    "image": b64encode(image).decode(),
                }
            )
            used += len(image) + len(encode(page))
            require(used <= MAX_PREVIEW_BYTES, "Preview too large. Select fewer pages.")
    template = Path(__file__).with_name("reading_jobs.html").read_text()
    script = template.split("<script>")[1].split("</script>")[0]
    pin = b64encode(sha256(script.encode()).digest()).decode()
    payload = encode(pages).decode().replace("<", r"\u003c")
    html = template.replace("@HASH@", pin).replace("@DATA@", payload).encode()
    for path, selection, key, doc, _ in batch:
        require(
            snapshot(path, selection)["sha256"] == doc["sha256"],
            "Source changed during preview.",
        )
        require((root / key).is_dir())
    require(time.time() < oldest + LIFETIME, "Selection expired during preview.")
    return (
        publish(root, {"review.html": html, "expiry.json": encode({"created": oldest})})
        / "review.html"
    )


def main(args=None, root=ROOT):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("action", choices=["run", "verify", "review", "expire"])
    parser.add_argument("pdf", nargs="*", type=Path, help="Whole PDFs, never folders")
    parser.add_argument(
        "--page", nargs=2, metavar=("N", "PDF"), action="append", default=[]
    )
    parser.add_argument("--vision", action="store_true")
    options = parser.parse_intermixed_args(args)
    selections = [(pdf.absolute(), None) for pdf in options.pdf]
    for n, name in options.page:
        require(
            n.isascii() and n.isdigit() and int(n) > 0,
            "Use a positive physical page number.",
        )
        selections.append((Path(name).absolute(), int(n)))
    if options.action == "expire":
        require(
            not selections and not options.vision, "Cleanup takes no PDF arguments."
        )
        if not root.exists():
            return 0
    else:
        require(
            selections and len(set(selections)) == len(selections),
            "Supply distinct PDF selections.",
        )
        whole = {path for path, page in selections if page is None}
        require(
            not any(path in whole and page is not None for path, page in selections),
            "Do not mix whole-file and single-page requests for the same path.",
        )
        require(
            not any(".." in path.parts for path, _ in selections),
            "Do not use parent paths.",
        )
    with locked(root):
        removed = expire(root, time.time())
        if options.action == "expire":
            print(f"removed={removed}")
            return 0
        binary = digest(READER.read_bytes())
        batch = []
        count = 0
        hits = failed = 0
        for index, (path, page) in enumerate(selections, 1):
            try:
                key, hit, doc, tasks, created = process(
                    root, path, page, options.vision, binary, options.action == "run"
                )
            except (
                Refused,
                OSError,
                ValueError,
                KeyError,
                TypeError,
                subprocess.SubprocessError,
            ) as error:
                failed += 1
                reason = (
                    str(error)
                    if isinstance(error, Refused)
                    else "Check source, page, reader and permissions."
                )
                print(f"input={index} failed. {reason}", file=sys.stderr)
                continue
            hits += hit
            if options.action == "review":
                count += len(doc["pages"])
                require(
                    count <= MAX_PREVIEW_PAGES,
                    "Too many pages for one preview. Select fewer pages.",
                )
                batch.append((path, page, key, doc, created))
            pages = tasks["pages"]
            print(
                f"input={index} job={key} cache={'hit' if hit else 'miss'} pages={len(pages)} "
                f"warnings={sum(p['warnings'] for p in pages)} empty={sum(p['empty'] for p in pages)}"
            )
        print(f"inputs={len(selections)} hits={hits} failed={failed}")
        if failed:
            return 1
        if batch:
            print(preview(root, batch))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Refused as error:
        sys.exit(str(error))
    except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError):
        sys.exit(
            "Job stopped. Check local tools, cache permissions and source availability."
        )
