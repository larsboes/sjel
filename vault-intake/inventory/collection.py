# /// script
# requires-python = ">=3.13"
# dependencies = []
# ///
"""Inventory local documents across named roots without opening excluded files."""

import argparse
from collections import Counter
import fcntl
from fnmatch import fnmatchcase
import json
import os
from pathlib import Path
import re
import stat

import compare
from inventory import (
    filename_key,
    is_dataless,
    output_path,
    skip_reason,
)

FORMATS = frozenset(
    """pdf epub djvu doc docx docm odt rtf pages xls xlsx xlsm ods numbers ppt pptx
    pptm odp key one note goodnotes jpg jpeg png heic heif tiff tif bmp webp
    txt csv tsv json xml ofx qif mt940 eml msg pkpass ics""".split()
)
PRIVATE = re.compile(
    r"credential|confidential|password|passwort|passwörter|secret|vaultwarden|keychain"
    r"|(?:^|[\W_])(?:people|pin|puk|tan|login|access.codes?|recovery.codes?|"
    r"private.keys?|api.keys?|access.tokens?|auth.tokens?|passphrases?)(?:[\W_]|$)"
)
STATE = ("dev", "ino", "bytes", "mtime_ns", "ctime_ns")
VERSION = "collection-v1"


def protected(name):
    key = filename_key(name)
    return PRIVATE.search(key) or key == ".env" or key.startswith(".env.")


def named_roots(values):
    roots = {}
    for value in values:
        label, _, raw = value.partition("=")
        if not re.fullmatch(r"[a-zA-Z0-9_-]+", label) or not raw:
            raise ValueError("use --root NAME=PATH with a simple name")
        if filename_key(label) in {filename_key(name) for name in roots}:
            raise ValueError("duplicate root name")
        path = Path(raw).expanduser().absolute()
        if any(protected(part) for part in path.parts) or skip_reason(path.name):
            raise ValueError(f"protected root {label}")
        try:
            path = compare.input_root(path)
        except (compare.CannotCheck, OSError) as exc:
            raise ValueError(f"unavailable or blocked root {label}") from exc
        for other in roots.values():
            if any(parent.samefile(other) for parent in (path, *path.parents)) or any(
                parent.samefile(path) for parent in other.parents
            ):
                raise ValueError("source roots must not overlap")
        roots[label] = path
    return roots


def matches(patterns, label, relative):
    full = filename_key(f"{label}/{relative}")
    name = filename_key(relative.name)
    return any(
        fnmatchcase(full, pattern) or fnmatchcase(name, pattern) for pattern in patterns
    )


def scan(label, root, excluded, held, cache, counts):
    def visit(relative):
        path = root / relative
        row = dict(version=VERSION, root=label, path=str(relative), bytes=0, sha256="")
        name = relative.name
        if protected(name):
            # Do not log even the name of a possible secret.
            counts["protected"] += 1
            return
        reason = skip_reason(name)
        if reason or name.startswith(".") or matches(excluded, label, relative):
            yield dict(row, status="skipped", reason=reason or "excluded")
            return
        if matches(held, label, relative):
            yield dict(row, status="held", reason="hold rule")
            return
        try:
            info = path.lstat()
            if is_dataless(info):
                yield dict(row, status="skipped", reason="dataless")
            elif stat.S_ISLNK(info.st_mode):
                yield dict(row, status="skipped", reason="symlink")
            elif stat.S_ISDIR(info.st_mode):
                for child in sorted(os.listdir(path)):
                    yield from visit(relative / child)
            elif not stat.S_ISREG(info.st_mode):
                yield dict(row, status="skipped", reason="not a regular file")
            elif path.suffix.casefold()[1:] in FORMATS:
                key = compare.state(info)
                row.update(zip(STATE, key, strict=True))
                digest = cache.get(key)
                if digest is None:
                    digest = compare.fingerprint(path, info)[0].hex()
                    counts["hashed"] += 1
                else:
                    counts["reused"] += 1
                if compare.state(path.lstat()) != key:
                    raise compare.CannotCheck("unavailable", "input-changed")
                cache[key] = digest
                yield dict(row, status="ready", reason="", sha256=digest)
        except compare.CannotCheck:
            yield dict(row, status="error", reason="input changed")
        except OSError as exc:
            yield dict(row, status="error", reason=f"OS error {exc.errno}")

    for child in sorted(os.listdir(root)):
        yield from visit(Path(child))


def load_cache(path, cache, *, partial=False):
    if not path.exists():
        return
    info = path.lstat()
    if info.st_mode & 0o077 or info.st_nlink != 1 or info.st_uid != os.getuid():
        raise ValueError("expected a private manifest without hard links")
    if is_dataless(info):
        raise ValueError("manifest is unavailable locally")
    with path.open("rb") as source:
        for index, line in enumerate(source):
            if partial and not line.endswith(b"\n"):
                if index == 0 and not line.startswith(
                    f'{{"version": "{VERSION}"'.encode()
                ):
                    raise ValueError("unrecognized checkpoint")
                break
            row = json.loads(line)
            if not isinstance(row, dict) or row.get("version") != VERSION:
                raise ValueError("unrecognized manifest")
            if row.get("status") == "ready":
                key = tuple(row.get(field) for field in STATE)
                digest = row.get("sha256")
                if (
                    not all(type(v) is int for v in key)
                    or not isinstance(digest, str)
                    or not re.fullmatch("[0-9a-f]{64}", digest)
                ):
                    raise ValueError("invalid manifest fingerprint")
                cache[key] = digest


def collect(roots, destination, excluded, held):
    output = output_path("manifest", destination, roots.values())
    if any(protected(part) for part in output.parts):
        raise ValueError("protected output path")
    partial = output_path(
        "checkpoint", output.with_name(output.name + ".partial"), roots.values()
    )
    cache, counts = {}, Counter()
    load_cache(output, cache)
    load_cache(partial, cache, partial=True)
    with os.fdopen(
        os.open(
            partial, os.O_CREAT | os.O_WRONLY | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600
        ),
        "w",
    ) as log:
        fcntl.flock(log, fcntl.LOCK_EX | fcntl.LOCK_NB)
        info = os.fstat(log.fileno())
        if info.st_nlink != 1 or not os.path.samestat(info, partial.lstat()):
            raise ValueError("checkpoint changed")
        # A fresh walk drops old paths and rechecks holds after interruptions.
        log.truncate(0)
        for label, root in roots.items():
            for row in scan(label, root, excluded, held, cache, counts):
                counts[row["status"]] += 1
                print(json.dumps(row), file=log, flush=True)
        partial.replace(output)
    return counts


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", action="append", required=True, metavar="NAME=PATH")
    parser.add_argument(
        "--output",
        type=Path,
        required=True,
        help="private JSONL outside all roots, also used to resume",
    )
    for option in ("--exclude", "--hold"):
        parser.add_argument(
            option,
            action="append",
            default=[],
            type=filename_key,
            metavar="GLOB",
            help="skip before descent, matching basename or NAME/path case-insensitively",
        )
    args = parser.parse_args(argv)
    try:
        counts = collect(named_roots(args.root), args.output, args.exclude, args.hold)
    except (ValueError, OSError) as exc:
        parser.error(str(exc))
    print(json.dumps(counts, sort_keys=True))
    return int(bool(counts["error"]))


if __name__ == "__main__":
    raise SystemExit(main())
