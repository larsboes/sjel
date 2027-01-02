# /// script
# requires-python = ">=3.13"
# dependencies = []
# ///
"""Export reviewed page lists as working copies in a private local staging folder."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
from tempfile import TemporaryDirectory

import compare
from collection import protected
from inventory import filename_key


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def check_plan(plan):
    require(
        isinstance(plan, dict)
        and set(plan) == {"source", "sha256", "parts", "held"}
        and isinstance(plan["source"], str)
        and isinstance(plan["sha256"], str)
        and re.fullmatch("[a-f0-9]{64}", plan["sha256"])
        and isinstance(plan["held"], list)
        and isinstance(plan["parts"], list)
        and plan["parts"],
        "Expected source, sha256, nonempty parts and held.",
    )
    names = set()
    pages = plan["held"].copy()
    for part in plan["parts"]:
        require(
            isinstance(part, dict)
            and set(part) == {"file", "pages"}
            and isinstance(part["file"], str)
            and isinstance(part["pages"], list)
            and part["pages"],
            "Each part needs a file and an ordered page list.",
        )
        name = filename_key(part["file"])
        require(
            name.endswith(".pdf")
            and not name.startswith(".")
            and not protected(name)
            and not re.search(r"[/\\:\x00-\x1f\x7f]", name)
            and name not in names,
            "Use unique PDF filenames without folders.",
        )
        names.add(name)
        pages.extend(part["pages"])
    require(
        all(type(page) is int and page > 0 for page in pages)
        and sorted(pages) == list(range(1, len(pages) + 1)),
        "Assign every page exactly once to a part or held.",
    )
    return len(pages)


def local(path):
    if sys.platform == "darwin" and str(path).startswith(("/tmp/", "/var/")):
        return Path("/private" + str(path))
    return path


def digest(path):
    _, info = compare.inspect(path.parent, [path.name])
    return compare.fingerprint(path, info)[0].hex()


def poppler(*args):
    result = subprocess.run(
        args,
        check=True,
        capture_output=True,
        timeout=120,
        env={**os.environ, "LC_ALL": "C"},
    )
    require(b"Syntax Error" not in result.stderr, "Poppler reported a malformed PDF.")
    return result.stdout


def page_count(path):
    info = poppler("pdfinfo", path)
    require(
        re.search(rb"^Encrypted:\s+no$", info, re.M)
        and re.search(rb"^Form:\s+none$", info, re.M),
        "Keep encrypted PDFs and forms intact.",
    )
    match = re.search(rb"^Pages:\s+(\d+)$", info, re.M)
    require(match, "Could not read the page count.")
    return int(match[1])


def render(path, number):
    page = str(number)
    pixels = poppler(
        "pdftoppm", "-singlefile", "-f", page, "-l", page, "-scale-to", "1800", path
    )
    require(pixels.startswith(b"P6\n"), "Page did not render.")
    return sha256(pixels).digest()


def reading(path, number):
    page = str(number)
    return poppler("pdftotext", "-f", page, "-l", page, "-layout", path, "-")


def assemble(source, scratch, target, pages):
    inputs = []
    for number in pages:
        page = str(number)
        poppler("pdfseparate", "-f", page, "-l", page, source, scratch / "%d.pdf")
        inputs.append(scratch / f"{number}.pdf")
    if len(inputs) == 1:
        inputs[0].rename(target)
    else:
        poppler("pdfunite", *inputs, target)


def check_identity_root(root):
    support = Path.home() / "Library/Application Support"
    info = root.lstat()
    require(
        root.is_relative_to(support)
        and root.name == "Identity"
        and "Identity" in os.listdir(root.parent)
        and stat.S_ISDIR(info.st_mode)
        and info.st_uid == os.getuid()
        and stat.S_IMODE(info.st_mode) == 0o700,
        "Use an Identity directory you own under ~/Library/Application Support. Set its permissions to 700.",
    )


def export(plan, output, *, identity_review=False):
    count = check_plan(plan)
    source = local(Path(plan["source"]))
    require(
        source.is_absolute()
        and source.suffix.lower() == ".pdf"
        and all(
            not part.startswith(".")
            and not protected(part)
            and part.casefold() != "_private"
            and (identity_review or part.casefold() != "identity")
            for part in source.parts
        ),
        "Use an admitted absolute PDF path.",
    )
    root = compare.input_root(local(output.absolute()))
    # Staging includes the complete source, even when some pages are held.
    require(
        not any(protected(part) for part in root.parts)
        and not any(
            any(
                filename_key(str(parent)) == filename_key(str(Path.home() / synced))
                for parent in (root, *root.parents)
            )
            for synced in (
                "Documents",
                "Library/Mobile Documents",
                "Library/CloudStorage",
            )
        ),
        "Use private local staging outside synced folders.",
    )
    if identity_review:
        check_identity_root(root)
    compare.input_root(source.parent)
    require(digest(source) == plan["sha256"], "Source digest mismatch.")
    key = sha256(json.dumps(plan, sort_keys=True).encode()).hexdigest()
    folder = root / key
    resumed = os.path.lexists(folder)
    if resumed:
        compare.input_root(folder)

    with TemporaryDirectory(dir=root) as tmp:
        scratch = Path(tmp)
        snapshot = scratch / "source.pdf"
        with os.fdopen(os.open(source, os.O_RDONLY | os.O_NOFOLLOW), "rb") as src:
            with snapshot.open("xb") as dst:
                shutil.copyfileobj(src, dst)
        require(digest(snapshot) == plan["sha256"], "Source changed during copy.")
        require(page_count(snapshot) == count, "Plan does not cover the source.")
        bundle = folder if resumed else scratch / "bundle"
        if not resumed:
            bundle.mkdir(mode=0o700)
        parts = []
        for part in plan["parts"]:
            target = bundle / part["file"]
            pages = part["pages"]
            if not resumed:
                assemble(snapshot, scratch, target, pages)
            before = digest(target)
            require(page_count(target) == len(pages), "Part has the wrong page count.")
            for index, number in enumerate(pages, 1):
                require(
                    render(snapshot, number) == render(target, index),
                    "Exported page differs from the original.",
                )
                require(
                    reading(snapshot, number) == reading(target, index),
                    "Export changed the page text.",
                )
            require(before == digest(target), "Part changed during verification.")
            parts.append({**part, "sha256": before})
        receipt = {"sha256": plan["sha256"], "parts": parts, "held": plan["held"]}
        data = json.dumps(receipt, sort_keys=True).encode()
        record = bundle / "receipt.json"
        require(digest(source) == plan["sha256"], "Source changed during export.")
        if resumed:
            require(
                digest(record) == sha256(data).hexdigest(),
                "Existing export differs from its receipt.",
            )
        else:
            record.write_bytes(data)
            require(not os.path.lexists(folder), "Output already exists.")
            bundle.rename(folder)
    return {**receipt, "folder": str(folder), "resumed": resumed}


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument(
        "--output", required=True, type=Path, help="Existing private staging directory"
    )
    parser.add_argument(
        "--identity-review",
        action="store_true",
        help="Allow Identity inputs for local review. Use an owner-only Identity folder under ~/Library/Application Support.",
    )
    args = parser.parse_args()
    try:
        raw = sys.stdin.buffer.read(compare.MAX_MANIFEST_BYTES + 1)
        require(len(raw) <= compare.MAX_MANIFEST_BYTES, "Plan exceeds input limit.")
        plan = json.loads(raw, object_pairs_hook=compare.unique_fields)
        print(
            json.dumps(export(plan, args.output, identity_review=args.identity_review))
        )
    except (OSError, compare.CannotCheck, subprocess.SubprocessError, RecursionError):
        parser.exit(
            1,
            "Cannot verify PDF or staging files. Check paths, permissions and Poppler.\n",
        )
    except ValueError as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
