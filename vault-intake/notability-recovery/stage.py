# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Stage admitted Notability PDF variants by source subject; no raw images or moves."""

import argparse
from collections import defaultdict
from dataclasses import asdict, dataclass, field
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import tempfile
import unicodedata

from recover import MIN_WORDS, WORDS, allowed, command, filename

HUB = "Notability Recovery"
STAGING = Path("Resources/Inbox/Documents") / HUB
VAULT_ROOTS = (
    "Archive",
    "Areas",
    "Atlas",
    "Erdkunde",
    "Journal",
    "Knowledge",
    "Projects",
    "Resources",
)
DATALESS = getattr(stat, "SF_DATALESS", 0)
RESTRICTED_RECORD = re.compile(
    r"personalausweis|reisepass|steueridentifikationsnummer|sozialversicherungsnummer|"
    r"nicht.?veranlagungsbescheinigung|einwilligungserkl[aä]rung|zugangsdaten|pin.?puk",
    re.I,
)
REDIRECT = re.compile(
    r"weiterleitungshinweis|die von dir besuchte seite versucht", re.I
)


@dataclass
class Candidate:
    group: str
    topic: str
    asset: str
    file_hash: str
    source: str
    label: str
    kind: str
    notes: list[str] = field(default_factory=list)
    vault_path: str | None = None
    action: str | None = None


def sha(p):
    with p.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def nfc(s):
    return unicodedata.normalize("NFC", s)


def verified_path(folder, rel):
    logical = PurePosixPath(rel)
    p = folder.joinpath(*logical.parts)
    if (
        logical.is_absolute()
        or ".." in logical.parts
        or not allowed(logical)
        or not p.is_file()
        or p.is_symlink()
        or not p.resolve().is_relative_to(folder.resolve())
    ):
        raise ValueError(f"invalid review asset: {logical}")
    return p


def title(a):
    base = a["title"].strip()
    # Keep OCR guesses in the detailed local report. The staged file needs a stable
    # description even when a page starts with a caption or an OCR fragment.
    if base and (
        not a["searchable"]
        or (
            2 <= len(WORDS.findall(base)) <= 12
            and base[0].isupper()
            and not re.search(r"[\[\]{}|_]|\b\w{20,}\b", base)
        )
    ):
        if name := filename(nfc(base)):
            return name
    note = filename(nfc(Path(a["sources"][0]["note"]).stem)) or "Notability"
    return note + (" - Arbeitsblatt" if a["searchable"] else " - PDF Anlage")


def read_group(group, manifest):
    p = Path(manifest).expanduser().resolve(strict=True)
    if not allowed(p) or p.name != "manifest.json":
        raise ValueError("expected an admitted review manifest.json")
    data = json.loads(p.read_text(encoding="utf-8"))
    if data.get("schema") != 1:
        raise ValueError(f"{group}: unsupported review manifest")
    candidates, held = [], defaultdict(int)
    for a in data["assets"]:
        source_file = None
        original = a["original"].casefold().endswith(".pdf")
        if original:
            source_file = a["original"]
        elif a["searchable"]:
            source_file = a["searchable"]
        if not source_file:
            held["no verified PDF variant"] += 1
            continue
        if RESTRICTED_RECORD.search(a.get("title", "") + "\n" + a.get("text", "")):
            held["document-access review"] += 1
            continue
        if original and REDIRECT.search(a.get("text", "")):
            held["redirect only"] += 1
            continue
        source = verified_path(p.parent, source_file)
        with source.open("rb") as f:
            if source.suffix.casefold() != ".pdf" or b"%PDF-" not in f.read(1024):
                raise ValueError(f"{group}: staging accepts PDF documents only")
        checksum = sha(source)
        if original and checksum != a["sha256"]:
            raise ValueError(f"{group}: original PDF no longer matches its manifest")
        if not original:
            extracted = command(["pdftotext", source, "-"]).decode("utf-8", "replace")
            if len(WORDS.findall(extracted)) < MIN_WORDS:
                raise ValueError(
                    f"{group}: searchable copy no longer passes the text check"
                )
        kind = "Original PDF" if original else "Searchable copy"
        topic = a["topic"] if a["topic"] != "Needs review" else ""
        notes = sorted({nfc(Path(s["note"]).stem) for s in a["sources"]})
        candidates.append(
            Candidate(
                group, topic, a["sha256"], checksum, str(source), title(a), kind, notes
            )
        )
    covered = {n for a in candidates for n in a.notes}
    pending = sorted({nfc(Path(n["note"]).stem) for n in data["notebooks"]} - covered)
    return (
        sorted(candidates, key=lambda a: (a.topic, a.label, a.asset)),
        pending,
        dict(held),
    )


def vault_matches(vault, candidates):
    by_size = defaultdict(set)
    for a in candidates:
        by_size[Path(a.source).stat().st_size].add(a.file_hash)
    found = {}
    for name in VAULT_ROOTS:
        prefix = vault / name
        if not prefix.is_dir() or prefix.is_symlink():
            continue
        for directory, dirs, files in os.walk(prefix, followlinks=False):
            base = Path(directory)
            dirs[:] = sorted(
                x
                for x in dirs
                if not x.startswith(".")
                and allowed(Path(x))
                and not (base / x).is_symlink()
            )
            for f in sorted(files):
                target = base / f
                if target.suffix.casefold() != ".pdf" or target.is_symlink():
                    continue
                st = target.stat()
                if getattr(st, "st_flags", 0) & DATALESS or st.st_size not in by_size:
                    continue
                digest = sha(target)
                if digest in by_size[st.st_size]:
                    found.setdefault(digest, target.relative_to(vault).as_posix())
    return found


def plan(vault, candidates):
    hashes = vault_matches(vault, candidates)
    asset_paths = {}
    for a in candidates:
        if previous := hashes.get(a.file_hash) or asset_paths.get(a.asset):
            a.vault_path, a.action = previous, "link"
            asset_paths.setdefault(a.asset, previous)
            continue
        destination = STAGING / a.group
        if a.topic and (topic := filename(a.topic)):
            destination /= topic
        a.vault_path = (destination / f"{a.label} - {a.asset[:12]}.pdf").as_posix()
        a.action = "copy"
        hashes[a.file_hash] = a.vault_path
        asset_paths[a.asset] = a.vault_path


def plain(s):
    return re.sub(r"[\[\]|\r\n]", " ", s).strip()


def wikilink(path, label):
    if any(c in path for c in "\n[]|#"):
        # Names outside Obsidian wikilink syntax still remain addressable as path links.
        from urllib.parse import quote

        return f"[{plain(label)}]({quote('/' + path, safe='/')})"
    return f"[[{path}|{plain(label)}]]"


def index(parent, title, summary, lines, p):
    props = [
        "---",
        "type: moc",
        f"summary: {json.dumps(summary, ensure_ascii=False)}",
        "categories:",
        f'  - "[[{parent}]]"',
        "---",
        "",
        "# " + title,
        "",
    ]
    p.parent.mkdir(parents=True, exist_ok=True)
    with p.open("x", encoding="utf-8") as f:
        f.write("\n".join([*props, *lines, ""]))


def apply(vault, candidates, groups):
    dest = vault / STAGING
    if (
        not dest.parent.is_dir()
        or dest.exists()
        or dest.is_symlink()
        or dest.resolve() != dest
    ):
        raise ValueError(f"not a new, admitted staging folder: {dest}")
    with tempfile.TemporaryDirectory(
        dir=dest.parent, prefix=".notability-staging-"
    ) as tmp:
        folder = Path(tmp) / HUB
        folder.mkdir()
        for a in candidates:
            if a.action != "copy":
                continue
            p = folder / Path(a.vault_path).relative_to(STAGING)
            p.parent.mkdir(exist_ok=True, parents=True)
            with Path(a.source).open("rb") as src, p.open("xb") as out:
                shutil.copyfileobj(src, out)
            if sha(p) != a.file_hash:
                raise ValueError(f"staged PDF checksum failed: {p.name}")
        top = [
            "Temporary staging by the original Notability subjects. These are PDF variants for review, not final filing decisions.",
            "",
            "The full recovered media and OCR review bundles remain outside the vault. Existing PDFs are linked rather than copied.",
            "",
        ]
        for group, (notebooks, _held) in groups.items():
            tag = group.split("/")[-1]
            name = f"Notability - {tag}.md"
            top.append(
                "- "
                + wikilink((STAGING / group / name).with_suffix("").as_posix(), group)
            )
            entries = [a for a in candidates if a.group == group]
            lines = [
                "Staged by original notebook subject. OCR titles are suggestions.",
                "",
            ]
            last_topic = None
            for a in entries:
                topic = a.topic or "PDFs"
                if topic != last_topic:
                    lines.extend(["", "## " + topic, ""])
                    last_topic = topic
                source = "; ".join(plain(n) for n in a.notes[:3])
                lines.append(
                    f"- {wikilink(a.vault_path, a.label)} — {a.kind}. Source: {source}."
                )
            if not entries:
                lines.extend(
                    [
                        "No PDF variant met the staging rules. The external review bundle remains the source for this group.",
                        "",
                    ]
                )
            if notebooks:
                lines.extend(
                    [
                        "",
                        "## Notebooks without a staged PDF variant",
                        "",
                        *("- " + plain(n) for n in notebooks),
                    ]
                )
            index(
                (STAGING / HUB).as_posix(),
                tag,
                f"Temporary Notability PDF staging for {tag}.",
                lines,
                folder / group / name,
            )
        index(
            "Inbox",
            HUB,
            "Temporary subject-sorted staging for recovered Notability PDF variants.",
            top,
            folder / (HUB + ".md"),
        )
        if dest.exists() or dest.is_symlink():
            raise FileExistsError(dest)
        folder.rename(dest)


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--vault", type=Path, required=True)
    cli.add_argument(
        "--group", action="append", required=True, metavar="CATEGORY/SUBJECT=MANIFEST"
    )
    cli.add_argument("--apply", action="store_true")
    cli.add_argument("--receipt", type=Path)
    args = cli.parse_args()
    vault = args.vault.expanduser().resolve(strict=True)
    if not allowed(vault) or not (vault / "Resources/Vault-Contract.md").is_file():
        cli.error("expected the admitted vault root")
    groups, candidates = {}, []
    for item in args.group:
        group, sep, manifest = item.partition("=")
        if (
            not sep
            or group in groups
            or not re.fullmatch(r"[\w -]+/[\w -]+", group)
            or not allowed(Path(group))
        ):
            cli.error("expected a unique CATEGORY/SUBJECT=MANIFEST")
        rows, pending, held = read_group(group, manifest)
        candidates.extend(rows)
        groups[group] = pending, held
    plan(vault, candidates)
    counts = {k: sum(a.action == k for a in candidates) for k in ("copy", "link")}
    receipt = {
        "applied": args.apply,
        "counts": counts,
        "groups": groups,
        "files": [asdict(a) for a in candidates],
    }
    if args.receipt:
        rp = args.receipt.expanduser().absolute()
        if (
            not allowed(rp.resolve())
            or rp.resolve().is_relative_to(vault)
            or rp.exists()
            or not rp.parent.is_dir()
        ):
            cli.error("receipt must be a new local path outside the vault")
    if args.apply:
        apply(vault, candidates, groups)
    if args.receipt:
        with rp.open("x", encoding="utf-8") as f:
            json.dump(receipt, f, ensure_ascii=False, indent=2)
    print(
        json.dumps(
            {"applied": args.apply, "counts": counts, "groups": len(groups)},
            ensure_ascii=False,
        )
    )


if __name__ == "__main__":
    main()
