# /// script
# requires-python = ">=3.13"
# dependencies = []
# ///
"""Check explicit source, vault and snapshot files without scanning or filing."""

import argparse
from collections import Counter
from difflib import SequenceMatcher
from hashlib import file_digest, sha256
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys

from inventory import is_dataless, normalized_body, skip_reason

SIDES = ("source", "vault", "snapshot")
PAIR_FIELDS = {"id", *SIDES}
OPAQUE_ID = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}")
MAX_MANIFEST_BYTES = 256 * 1024
MAX_PAIRS = 100
MAX_MARKDOWN_BYTES = 256 * 1024
MAX_SIMILARITY_TOKENS = 4096
PDF_TIMEOUT = 40  # seconds per pair


class CannotCheck(Exception):
    def __init__(self, status, reason):
        self.status = status
        self.reason = reason


def excluded(part, *, root_component=False):
    folded = part.casefold()
    reason = skip_reason(part)
    # A named regular snapshot can live under Backup. Don't admit backup subtrees via manifest paths.
    if reason == "backup folder" and root_component:
        return False
    return (
        bool(reason)
        or folded in {"secret", "secrets", ".secrets", "vaultwarden", ".env"}
        or folded.startswith(".env.")
    )


def unique_fields(items):
    fields = dict(items)
    if len(fields) != len(items):
        raise ValueError("duplicate manifest field")
    return fields


def manifest(stream):
    raw = stream.read(MAX_MANIFEST_BYTES + 1)
    if len(raw) > MAX_MANIFEST_BYTES:
        raise ValueError("manifest exceeds the input limit")
    try:
        pairs = json.loads(raw, object_pairs_hook=unique_fields)
    except (ValueError, RecursionError) as error:
        raise ValueError("manifest must be a JSON array") from error
    if not isinstance(pairs, list) or not 0 < len(pairs) <= MAX_PAIRS:
        raise ValueError("manifest must contain a nonempty bounded list of pairs")
    seen = set()
    for row in pairs:
        if not isinstance(row, dict) or set(row) != PAIR_FIELDS:
            raise ValueError(
                "each row must contain only id, source, vault and snapshot"
            )
        label = row["id"]
        if (
            not isinstance(label, str)
            or not OPAQUE_ID.fullmatch(label)
            or label in seen
        ):
            raise ValueError("pair identifiers must be unique opaque labels")
        seen.add(label)
        for side in SIDES:
            value = row[side]
            if (
                not isinstance(value, str)
                or "\\" in value
                or re.search(r"[\x00-\x1f\ud800-\udfff]", value)
                or any(part in ("", ".", "..") for part in value.split("/"))
            ):
                raise ValueError(
                    f"each {side} path must be relative and contain no traversal"
                )
    return pairs


def inspect(root, parts, *, directory=False):
    # Inspect each explicit component; never resolve an alias or list a directory.
    if any(excluded(part, root_component=directory) for part in parts):
        raise CannotCheck("blocked", "excluded-path")
    path = root
    for i, part in enumerate(parts):
        path /= part
        info = path.lstat()
        if stat.S_ISLNK(info.st_mode):
            raise CannotCheck("blocked", "symlink")
        if is_dataless(info):
            raise CannotCheck("blocked", "placeholder")
        want_dir = directory or i < len(parts) - 1
        condition = stat.S_ISDIR if want_dir else stat.S_ISREG
        if not condition(info.st_mode):
            raise CannotCheck("blocked", "unexpected-file-type")
    return path, info


def input_root(path):
    path = path.expanduser().absolute()
    anchor, *parts = path.parts
    if not parts or ".." in parts:
        raise CannotCheck("blocked", "invalid-root")
    return inspect(Path(anchor), parts, directory=True)[0]


def state(info):
    return (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns)


def fingerprint(path, expected, keep_body=False):
    with os.fdopen(
        os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb"
    ) as file:
        actual = os.fstat(file.fileno())
        if (
            not stat.S_ISREG(actual.st_mode)
            or is_dataless(actual)
            or state(actual) != state(expected)
        ):
            raise CannotCheck("unavailable", "input-changed")
        body = None
        if keep_body and expected.st_size <= MAX_MARKDOWN_BYTES:
            data = file.read(MAX_MARKDOWN_BYTES + 1)
            digest, body = sha256(data).digest(), normalized_body(data)
        else:
            digest = file_digest(file, "sha256").digest()
        if state(os.fstat(file.fileno())) != state(expected):
            raise CannotCheck("unavailable", "input-changed")
        return digest, body


def markdown_evidence(source, vault):
    if not source or not vault:
        return {
            "format": "markdown",
            "relation": "unavailable",
            "reason": "empty-invalid-or-too-large",
        }
    relation = (
        "sameNormalizedBody"
        if source == vault
        else "sourceContainedInVault"
        if source in vault
        else "vaultContainedInSource"
        if vault in source
        else "differentNormalizedBody"
    )
    evidence = {"format": "markdown", "relation": relation}
    words = source.split(), vault.split()
    if max(map(len, words)) <= MAX_SIMILARITY_TOKENS:
        evidence["tokenSimilarity"] = round(
            SequenceMatcher(None, *words, autojunk=False).ratio(), 4
        )
    return evidence


def pdf_evidence(scanner, roots, row, *, source_is_blob=False):
    evidence = {"format": "pdf", "relation": "unavailable"}
    if scanner is None:
        return {**evidence, "reason": "scanner-not-supplied"}
    request = {
        "root": str(roots["source"]),
        "candidateRoot": str(roots["vault"]),
        "source": row["source"],
        "candidates": [row["vault"]],
    }
    if source_is_blob:
        request["sourceIsPDFBlob"] = True
    try:
        result = subprocess.run(
            [scanner, "--pages"],
            input=json.dumps(request),
            capture_output=True,
            text=True,
            timeout=PDF_TIMEOUT,
            check=True,
        )
        report = json.loads(result.stdout)
        if report["checked"] != 1 or report["skipped"] != 0:
            return {**evidence, "reason": "scanner-skipped-pair"}
        (document,) = report["documents"] or [None]
        relation = document["relation"] if document else "noExactPageMatch"
        if relation not in {"sameOrderedPages", "partialOverlap", "noExactPageMatch"}:
            return {**evidence, "reason": "inconsistent-scanner-result"}
        return {
            "format": "pdf",
            "relation": relation,
            "sourcePages": report["sourcePages"],
            "matchedSourcePages": sorted(
                {
                    page
                    for group in report["pages"]
                    if group["matches"]
                    for page in group["sourcePages"]
                }
            ),
            "unverifiedSourcePages": report["unverifiedSourcePages"],
            **(
                {
                    "vaultPages": document["pages"],
                    "unsharedVaultPages": document["unsharedPages"],
                }
                if document
                else {}
            ),
        }
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
        return {**evidence, "reason": "scanner-failed"}


def compare(roots, row, scanner=None):
    outcome = {"id": row["id"]}
    locations = {}
    try:
        for side in SIDES:
            locations[side] = inspect(roots[side], row[side].split("/"))
        suffixes = {
            locations[side][0].suffix.casefold() for side in ("source", "vault")
        }
        markdown = suffixes == {".md"}
        values = {}
        for side in SIDES:
            values[side] = fingerprint(
                *locations[side], keep_body=markdown and side != "snapshot"
            )
        source, vault, snapshot = (values[side][0] for side in SIDES)
        reading = None
        if source != vault:
            if markdown:
                reading = markdown_evidence(values["source"][1], values["vault"][1])
            elif locations["vault"][0].suffix.casefold() == ".pdf":
                legacy_blob = locations["source"][0].name == source.hex()
                if suffixes == {".pdf"} or legacy_blob:
                    reading = pdf_evidence(
                        scanner, roots, row, source_is_blob=legacy_blob
                    )
                else:
                    reading = {
                        "format": "pdf",
                        "relation": "unavailable",
                        "reason": "unrecognized-source-format",
                    }
        for side in SIDES:
            if state(inspect(roots[side], row[side].split("/"))[1]) != state(
                locations[side][1]
            ):
                raise CannotCheck("unavailable", "input-changed")
    except CannotCheck as error:
        return {**outcome, "status": error.status, "side": side, "reason": error.reason}
    except OSError:
        return {
            **outcome,
            "status": "unavailable",
            "side": side,
            "reason": "missing-or-unreadable",
        }
    return {
        **outcome,
        "status": "checked",
        "sourceVault": "identical" if source == vault else "different",
        "vaultSnapshot": "identical" if vault == snapshot else "different",
        **({"reading": reading} if reading else {}),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for side in SIDES:
        parser.add_argument(
            f"--{side}", required=True, type=Path, help=f"explicit real {side} root"
        )
    parser.add_argument(
        "--pdf-scan",
        type=Path,
        help="the local Sjel vault-scan executable for optional PDF page evidence",
    )
    args = parser.parse_args()
    try:
        pairs = manifest(sys.stdin.buffer)
    except ValueError as error:
        parser.error(str(error))
    roots = {}
    for side in SIDES:
        try:
            roots[side] = input_root(getattr(args, side))
        except CannotCheck as error:
            parser.error(f"{side} root refused: {error.reason}")
        except OSError:
            parser.error(f"{side} root missing or unreadable")
    snapshot = roots["snapshot"]
    if any(
        snapshot.is_relative_to(root) or root.is_relative_to(snapshot)
        for root in (roots["vault"], roots["source"])
    ):
        parser.error("the snapshot root must be separate from the source and vault")
    scanner = args.pdf_scan.expanduser().absolute() if args.pdf_scan else None
    results = [compare(roots, pair, scanner) for pair in pairs]
    counts = Counter(row["status"] for row in results)
    print(json.dumps({"counts": dict(counts), "pairs": results}, indent=2))
    return 0 if counts["checked"] == len(results) else 1


if __name__ == "__main__":
    sys.exit(main())
