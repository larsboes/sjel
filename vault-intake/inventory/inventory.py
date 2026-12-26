# /// script
# requires-python = ">=3.13"
# dependencies = []
# ///
"""Compare an admitted source with the vault without filing or changing either."""

import argparse
from collections import Counter, defaultdict
from contextlib import contextmanager
import csv
from dataclasses import dataclass
from difflib import SequenceMatcher
from functools import lru_cache, partial
from hashlib import sha256
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import sys
import tarfile
from tempfile import NamedTemporaryFile
from typing import BinaryIO, Callable
from unicodedata import normalize

DEFAULT_VAULT = (
    Path.home() / "Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault"
)
DEFAULT_CACHE_DIR = Path.home() / "Library/Caches/Sjel/vault-inventory"
CACHE_VERSION = 1  # Includes the Markdown normalization rules.
CHUNK_SIZE = 1024 * 1024
NEAR_THRESHOLD = 0.90
DATALESS = getattr(stat, "SF_DATALESS", 0x4000_0000 if sys.platform == "darwin" else 0)
DISPOSITIONS = ("exact", "same-text", "contained", "near", "missing", "skipped")
COLUMNS = ("sha256", "bytes", "relative path", "disposition", "vault match", "evidence")
CREDENTIALS = {"credentials", "_credentials"}
SKIP_COMPONENTS = {
    **dict.fromkeys(CREDENTIALS, "credentials path"),
    **dict.fromkeys(
        ("cache", "caches", ".cache", "__pycache__", ".pytest_cache", ".smart-env"),
        "cache",
    ),
    **dict.fromkeys((".trash", ".trashes"), "trash"),
    **dict.fromkeys(
        (".ds_store", ".fseventsd", ".spotlight-v100", ".documentrevisions-v100"),
        "system metadata",
    ),
    **dict.fromkeys(("backup", "backups", "backups.backupdb"), "backup folder"),
    ".git": "Git metadata",
    ".obsidian": "Obsidian metadata",
    "node_modules": "dependency folder",
}
APP_LIBRARIES = {".photoslibrary", ".photolibrary", ".musiclibrary"}
FRONTMATTER = re.compile(
    r"\A---[^\S\n]*\n.*?^(?:---|\.\.\.)[^\S\n]*(?:\n|\Z)", re.S | re.M
)
WIKILINK = re.compile(r"\[\[([^\[\]|\n]+)(?:\|([^\[\]\n]+))?\]\]")


@dataclass(frozen=True)
class Entry:
    name: PurePosixPath
    size: int
    reason: str = ""
    open_bytes: Callable[[], BinaryIO] | None = None
    mtime_ns: int = 0


def skip_reason(name):
    folded = name.casefold()
    if folded.endswith(".icloud"):
        return "iCloud placeholder"
    if PurePosixPath(folded).suffix in APP_LIBRARIES:
        return "app library"
    return SKIP_COMPONENTS.get(folded, "")


def is_dataless(info):
    return bool(getattr(info, "st_flags", 0) & DATALESS)


def directory_entries(root, *, include_skipped):
    def walk(folder, relative):
        with os.scandir(folder) as scan:
            children = sorted(scan, key=lambda child: child.name)
        for child in children:
            name = relative / child.name
            if reason := skip_reason(child.name):
                # Record the boundary itself, never stat or enumerate what is behind it.
                if include_skipped:
                    yield Entry(name, 0, reason)
                continue
            info = child.stat(follow_symlinks=False)
            if is_dataless(info):
                reason = "iCloud placeholder (dataless)"
            elif stat.S_ISDIR(info.st_mode):
                yield from walk(child.path, name)
                continue
            elif not stat.S_ISREG(info.st_mode):
                reason = (
                    "symlink" if stat.S_ISLNK(info.st_mode) else "not a regular file"
                )
            if reason:
                if include_skipped:
                    yield Entry(name, info.st_size, reason)
            else:
                yield Entry(
                    name,
                    info.st_size,
                    open_bytes=partial(open, child.path, "rb"),
                    mtime_ns=info.st_mtime_ns,
                )

    yield from walk(root, PurePosixPath())


def archive_entries(path):
    with tarfile.open(path, "r|gz", stream=True) as archive:
        for member in archive:
            if member.isdir():
                continue
            name = PurePosixPath(member.name)
            if (
                not name.parts
                or name.is_absolute()
                or ".." in name.parts
                or "\\" in member.name
            ):
                reason = "unsafe archive path"
            else:
                reason = next(filter(None, map(skip_reason, name.parts)), "")
            if reason or not member.isfile():
                yield Entry(name, member.size, reason or "not a regular archive member")
            else:
                yield Entry(
                    name, member.size, open_bytes=partial(archive.extractfile, member)
                )


def is_markdown(name):
    return name.suffix.casefold() == ".md"


def normalized_body(raw):
    try:
        text = raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        return ""  # Invalid UTF-8 can still qualify by bytes, not by text.
    text = FRONTMATTER.sub("", text.replace("\r\n", "\n").replace("\r", "\n"), count=1)

    def label(match):
        note, anchor = match[1].split("#", 1) if "#" in match[1] else (match[1], "")
        return match[2] or PurePosixPath(note).name or anchor

    return " ".join(WIKILINK.sub(label, text).split())


def fingerprint(entry):
    digest = sha256()
    markdown = bytearray() if is_markdown(entry.name) else None
    size = 0
    with entry.open_bytes() as file:
        while chunk := file.read(CHUNK_SIZE):
            digest.update(chunk)
            size += len(chunk)
            if markdown is not None:
                markdown.extend(chunk)
    if size != entry.size:
        raise ValueError(f"file size changed while reading: {entry.name}")
    return digest.hexdigest(), normalized_body(markdown) if markdown is not None else ""


def body_digest(body):
    return sha256(body.encode("utf-8")).hexdigest()


def filename_key(name):
    return normalize("NFC", name).casefold()


@contextmanager
def private_output(path):
    # The old file stays intact on failure. Replacing it never writes through a hard link.
    temporary = NamedTemporaryFile(
        mode="w",
        encoding="utf-8",
        errors="backslashreplace",
        newline="",
        dir=path.parent,
        prefix=".inventory-",
        delete=False,
    )
    try:
        with temporary:
            yield temporary
        Path(temporary.name).replace(path)
    finally:
        Path(temporary.name).unlink(missing_ok=True)


class VaultIndex:
    def __init__(self, root, cache_path):
        self.by_sha = {}
        self.by_body = {}
        self.by_name = defaultdict(list)
        self.hashed = self.reused = 0
        identity = {"version": CACHE_VERSION, "root": str(root)}
        old = (
            json.loads(cache_path.read_text(encoding="utf-8"))
            if cache_path.exists()
            else {}
        )
        previous = (
            old.get("files", {})
            if all(old.get(k) == v for k, v in identity.items())
            else {}
        )
        files = {}
        for entry in directory_entries(root, include_skipped=False):
            path = entry.name.as_posix()
            key = [entry.size, entry.mtime_ns]
            record = previous.get(path)
            if record is not None and record[:2] == key:
                _, _, digest, text_digest = record
                self.reused += 1
            else:
                digest, body = fingerprint(entry)
                text_digest = body_digest(body) if body else ""
                self.hashed += 1
            files[path] = [*key, digest, text_digest]
            self.by_sha.setdefault(digest, path)
            if text_digest:
                self.by_body.setdefault(text_digest, path)
                self.by_name[filename_key(entry.name.name)].append(entry)
        new = {**identity, "files": files}
        if new != old:
            cache_path.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
            with private_output(cache_path) as file:
                json.dump(new, file)

    @staticmethod
    @lru_cache(maxsize=32)
    def candidate_body(entry):
        with entry.open_bytes() as file:
            return normalized_body(file.read())

    def match(self, name, digest, body):
        if digest in self.by_sha:
            return "exact", self.by_sha[digest], "SHA-256 match"
        if body:
            if target := self.by_body.get(body_digest(body)):
                return "same-text", target, "normalized Markdown match"
            best = (0, 0.0)
            for entry in self.by_name.get(filename_key(name.name), ()):
                candidate = self.candidate_body(entry)
                if body in candidate:
                    rank = (2, 2 * len(body) / (len(body) + len(candidate)))
                elif best[0] < 2:
                    comparison = SequenceMatcher(None, body, candidate, autojunk=False)
                    if (
                        comparison.quick_ratio() < NEAR_THRESHOLD
                        or (ratio := comparison.ratio()) < NEAR_THRESHOLD
                    ):
                        continue
                    rank = (1, ratio)
                else:
                    continue
                if rank > best:
                    best, target = rank, entry.name.as_posix()
            if best[0]:
                return (
                    ("contained" if best[0] == 2 else "near"),
                    target,
                    f"ratio={best[1]:.4f}",
                )
        return "missing", "", "no vault match"


def protected(path):
    return any(component.casefold() in CREDENTIALS for component in path.parts)


def input_path(path):
    path = path.expanduser().absolute()
    if protected(path):
        raise ValueError(f"protected input path: {path}")
    resolved = path.resolve(strict=True)
    if protected(resolved) or skip_reason(resolved.name) == "iCloud placeholder":
        raise ValueError(f"protected input path: {path}")
    if is_dataless(resolved.stat()):
        raise ValueError(f"input is an iCloud placeholder: {path}")
    return resolved


def output_path(label, path, roots):
    path = path.expanduser().absolute()
    resolved = path.resolve()
    if path.is_symlink() or (resolved.exists() and not resolved.is_file()):
        raise ValueError(f"{label} must be a regular, non-symlink file: {path}")
    for candidate in (path, resolved):
        if protected(candidate):
            raise ValueError(f"{label} must be outside credentials paths: {path}")
        # samefile also catches aliases on case-insensitive or Unicode-normalizing volumes.
        for parent in (candidate, *candidate.parents):
            if any(
                parent == root or (parent.exists() and parent.samefile(root))
                for root in roots
            ):
                raise ValueError(
                    f"{label} must be outside the source and vault: {path}"
                )
    return resolved


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--source", required=True, type=Path, help="source directory or .tar.gz"
    )
    parser.add_argument(
        "--vault",
        type=Path,
        default=Path(os.environ.get("SJEL_VAULT") or DEFAULT_VAULT),
    )
    parser.add_argument(
        "--output", required=True, type=Path, help="private TSV outside both inputs"
    )
    parser.add_argument(
        "--cache", type=Path, help="override the per-vault hash cache path"
    )
    args = parser.parse_args(argv)
    try:
        source, vault = input_path(args.source), input_path(args.vault)
        folder = source.is_dir()
        if not folder and not (
            source.is_file() and source.name.casefold().endswith(".tar.gz")
        ):
            raise ValueError("source must be a directory or a .tar.gz file")
        if not vault.is_dir():
            raise ValueError("vault must be a directory")
        roots = (source, vault)
        output = output_path("output", args.output, roots)
        if not output.parent.is_dir():
            raise ValueError("output parent must exist")
        default_cache = (
            DEFAULT_CACHE_DIR / f"{sha256(os.fsencode(vault)).hexdigest()}.json"
        )
        cache = output_path("cache", args.cache or default_cache, roots)
        if filename_key(str(output)) == filename_key(str(cache)) or (
            cache.exists() and output.exists() and cache.samefile(output)
        ):
            raise ValueError("cache and output must be different files")
        index = VaultIndex(vault, cache)
        entries = (
            directory_entries(source, include_skipped=True)
            if folder
            else archive_entries(source)
        )
        counts, missing = Counter(), Counter()
        with private_output(output) as file:
            writer = csv.writer(file, delimiter="\t", lineterminator="\r\n")
            writer.writerow(COLUMNS)
            for entry in entries:
                if entry.reason:
                    digest, disposition, target, evidence = (
                        "",
                        "skipped",
                        "",
                        entry.reason,
                    )
                else:
                    digest, body = fingerprint(entry)
                    disposition, target, evidence = index.match(
                        entry.name, digest, body
                    )
                writer.writerow(
                    (
                        digest,
                        entry.size,
                        entry.name.as_posix(),
                        disposition,
                        target,
                        evidence,
                    )
                )
                counts[disposition] += 1
                if disposition == "missing":
                    top = entry.name.parts[0] if len(entry.name.parts) > 1 else "(root)"
                    missing[top, entry.name.suffix.casefold() or "(no extension)"] += (
                        entry.size
                    )
    except (OSError, ValueError, tarfile.TarError) as error:
        parser.error(str(error))

    print("Vault cache:", f"{index.hashed} hashed, {index.reused} reused")
    print("Files:", ", ".join(f"{name}={counts[name]}" for name in DISPOSITIONS))
    print(f"Missing bytes: {sum(missing.values())} (by top-level folder and extension)")
    for (top, extension), size in sorted(missing.items()):
        print(f"  {top!r} {extension!r}: {size}")


if __name__ == "__main__":
    main()
