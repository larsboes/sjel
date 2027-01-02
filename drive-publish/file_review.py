"""Copy reviewed documents without moving sources. Optionally compare synced files on Drive."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

from drive_publish import PublishError, config_folder_id
from move_documents import DOCUMENTS, digest, drive_url, nfc

# Review must cover the contents. A filename can only veto an item.
IDENTITY = re.compile(
    r"identity|identität|personalausweis|reisepass|führerschein|passport|birth.certificate|"
    r"geburtsurkunde|führungszeugnis",
    re.I,
)
RESTRICTED = re.compile(
    r"credential|confidential|secret|password|passwort|passwörter|"
    r"kennwort|pinbrief|zugangscode|freischaltcode|aktivierungscode|sicherheitscode|"
    r"zugangsdaten|keychain|bitwarden|vaultwarden|_private|"
    r"(?:^|[\W_])(?:people|login|pin|puk|otp|token|tan|2fa|mfa|passcode|codes?|"
    r"private.keys?|api.keys?|access.tokens?|auth.tokens?|passphrases?|"
    r"access.codes?|recovery.codes?)(?:$|[\W_])|"
    r"\.(?:pem|p12|pfx|kdbx?|env|asc|gpg)$",
    re.I,
)
FOLDER = "application/vnd.google-apps.folder"


@dataclass(frozen=True)
class Copy:
    source: Path
    target: Path
    sha256: str


def check_path(path: Path) -> None:
    if ".." in path.parts or path.resolve() != path:
        raise PublishError("Use direct paths without symlinks or traversal.")


def ready(path: Path, expected: str) -> bool:
    check_path(path)
    try:
        mode = path.lstat().st_mode
    except FileNotFoundError:
        return False
    if not stat.S_ISREG(mode) or digest(path) != expected:
        raise PublishError("File type or SHA-256 mismatch.")
    return True


def private_path(path: Path, documents: Path) -> None:
    check_path(path.absolute())
    for folder in (
        documents,
        DOCUMENTS,
        Path.home() / "Library/Mobile Documents",
        Path.home() / "Library/CloudStorage",
    ):
        if (
            nfc(str(path.absolute()))
            .casefold()
            .startswith(nfc(str(folder)).casefold() + "/")
        ):
            raise PublishError("Keep the plan and link report outside synced folders.")


def restricted(name: str, *, approved_identity: bool = False) -> bool:
    value = nfc(name)
    return bool(
        RESTRICTED.search(value) or (not approved_identity and IDENTITY.search(value))
    )


def unique_fields(pairs: list[tuple[str, object]]) -> dict[str, object]:
    entry = dict(pairs)
    if len(entry) != len(pairs):
        raise PublishError("Remove duplicate fields from the plan.")
    return entry


def review(
    plan: Path, documents: Path, *, approved_identity: bool = False
) -> list[Copy]:
    check_path(documents)
    if not documents.is_dir() or restricted(str(documents)):
        raise PublishError("Choose an existing Documents folder.")
    private_path(plan, documents)
    info = plan.stat()
    parent = plan.parent.stat()
    if (
        not stat.S_ISREG(info.st_mode)
        or info.st_uid != os.getuid()
        or info.st_nlink != 1
        or info.st_mode & 0o077
        and (parent.st_uid != os.getuid() or parent.st_mode & 0o077)
    ):
        raise PublishError("Use a private plan. Set its permissions to 600.")
    rows = json.loads(plan.read_text(encoding="utf-8"), object_pairs_hook=unique_fields)
    if not isinstance(rows, list) or not rows:
        raise PublishError("Expected a nonempty JSON list.")
    copies = []
    targets = set()
    for index, row in enumerate(rows, 1):
        try:
            if not isinstance(row, dict) or row.get("reviewed") is not True:
                raise PublishError(
                    "Review the file for secrets and approve its destination first."
                )
            source, target, sha = row["source"], row["target"], row["sha256"]
            if not all(isinstance(s, str) and s for s in (source, target, sha)):
                raise PublishError("Expected a source, target and SHA-256.")
            if not re.fullmatch("[0-9a-f]{64}", sha):
                raise PublishError("Invalid SHA-256.")
            src, rel = Path(source), Path(target)
            if not src.is_absolute() or rel.is_absolute() or len(rel.parts) < 2:
                raise PublishError(
                    "Use an absolute source and a target relative to Documents under an area."
                )
            if approved_identity:
                if row.get("identity_approved") is not True:
                    raise PublishError("Record owner approval for each identity paper.")
                if (
                    rel.parts[0] != "Identity"
                    or src.suffix.lower() != ".pdf"
                    or rel.suffix.lower() != ".pdf"
                ):
                    raise PublishError("Use PDF files with targets under Identity/.")
            elif "identity_approved" in row:
                raise PublishError("Use a separate plan with --approved-identity.")
            for name in (source, target):
                if (
                    "\\" in name
                    or not name.isprintable()
                    or restricted(name, approved_identity=approved_identity)
                ):
                    raise PublishError("Restricted path.")
                if any(part.startswith(".") for part in name.split("/")):
                    raise PublishError("Hidden or relative path component.")
            dest = documents / rel
            key = nfc(str(rel)).casefold()
            if key in targets:
                raise PublishError("Duplicate target.")
            targets.add(key)
            if not ready(src, sha):
                raise PublishError("Missing source.")
            if approved_identity:
                with src.open("rb") as stream:
                    if stream.read(5) != b"%PDF-":
                        raise PublishError("Expected a PDF header.")
            ready(dest, sha)
            copies.append(Copy(src, rel, sha))
        except (OSError, KeyError, RuntimeError) as error:
            reason = (
                str(error)
                if isinstance(error, PublishError)
                else "Check paths and fields."
            )
            raise PublishError(f"Entry {index}: {reason}") from None
    if any(nfc(str(p)).casefold() in targets for c in copies for p in c.target.parents):
        raise PublishError("A target is also a parent folder.")
    return copies


def copy_file(item: Copy, documents: Path) -> None:
    target = documents / item.target
    if ready(target, item.sha256):
        return
    # Stage outside the synced tree. A hard link publishes the checked bytes without replacing a file.
    with tempfile.NamedTemporaryFile(dir=documents.parent) as staged:
        check_path(item.source)
        with item.source.open("rb") as source:
            shutil.copyfileobj(source, staged)
        staged.flush()
        os.fsync(staged.fileno())
        staged.seek(0)
        if hashlib.file_digest(staged, "sha256").hexdigest() != item.sha256:
            raise PublishError("Source changed during copy.")
        target.parent.mkdir(parents=True, exist_ok=True)
        check_path(target)
        os.link(staged.name, target)
    if not ready(target, item.sha256):
        raise PublishError("Missing copy.")


def children(parent: str) -> dict[str, dict]:
    if not re.fullmatch(r"[a-zA-Z0-9_-]+", parent):
        raise PublishError("Invalid Drive folder ID.")
    command = [
        "gwscli",
        "drive",
        "search_files",
        "--excludeContentSnippets",
        "--query",
        f"parentId = '{parent}' and trashed = false",
    ]
    files = {}
    tokens = set()
    token = ""
    while True:
        args = command + (["--pageToken", token] if token else [])
        result = subprocess.run(args, capture_output=True, timeout=60, check=True)
        page = json.loads(result.stdout)
        for file in page.get("files", []):
            if file.get("trashed") or file.get("parentId", parent) != parent:
                continue
            files[file["id"]] = file
        token = page.get("nextPageToken")
        if not token:
            return files
        if token in tokens:
            raise PublishError("Drive repeated a page token.")
        tokens.add(token)


def verify(
    copies: list[Copy], documents: Path, report: Path, verify_bytes: bool
) -> None:
    private_path(report, documents)
    if report.exists():
        raise PublishError("Choose a new private report outside Documents.")
    root = config_folder_id("documents_folder_id")
    folders = {}
    links = {}
    for item in copies:
        target = documents / item.target
        if not ready(target, item.sha256):
            raise PublishError("Missing local copy.")
        parent = root
        for index, name in enumerate(item.target.parts, 1):
            if parent not in folders:
                folders[parent] = children(parent)
            matches = [
                file
                for file in folders[parent].values()
                if nfc(file["title"]) == nfc(name)
            ]
            if len(matches) != 1:
                raise PublishError(
                    "Missing or ambiguous Drive path. Check sync and retry."
                )
            entry = matches[0]
            parent = entry["id"]
            folder = index < len(item.target.parts)
            if (
                (entry["mimeType"] == FOLDER) != folder
                or entry.get("shortcutDetails")
                or (
                    not folder
                    and entry["mimeType"].startswith("application/vnd.google-apps.")
                )
                or not re.fullmatch(r"[a-zA-Z0-9_-]+", parent)
            ):
                raise PublishError("Unexpected Drive entry.")
        if int(entry["fileSize"]) != target.stat().st_size:
            raise PublishError("Drive size mismatch. Check sync and retry.")
        if verify_bytes:
            with tempfile.TemporaryDirectory() as tmp:
                download = Path(tmp).resolve() / "copy"
                subprocess.run(
                    [
                        "gwscli",
                        "drive",
                        "download_file_content",
                        "--fileId",
                        parent,
                        "--destinationPath",
                        str(download),
                    ],
                    capture_output=True,
                    timeout=180,
                    check=True,
                )
                if not ready(download, item.sha256):
                    raise PublishError("Drive download missing.")
        links[str(item.target)] = {
            "id": parent,
            "url": drive_url(parent),
            "local_sha256": item.sha256,
            "verified": "path and SHA-256" if verify_bytes else "path and size",
        }
    with os.fdopen(
        os.open(report, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w"
    ) as stream:
        json.dump(links, stream, indent=2, ensure_ascii=False)
        stream.write("\n")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument(
        "plan",
        type=Path,
        help="Private JSON list with source, target, sha256 and reviewed=true",
    )
    parser.add_argument("--documents", type=Path, default=DOCUMENTS)
    parser.add_argument(
        "--approved-identity",
        action="store_true",
        help="Use a separate plan of owner-approved PDFs under Identity/. Each entry also requires identity_approved=true.",
    )
    parser.add_argument(
        "--write",
        action="store_true",
        help="Copy missing files after checking all entries",
    )
    parser.add_argument(
        "--verify-drive",
        type=Path,
        metavar="REPORT",
        help="Check Drive paths and sizes. Write a new private JSON link map.",
    )
    parser.add_argument(
        "--verify-bytes",
        action="store_true",
        help="Download each Drive file temporarily to verify SHA-256. Requires --verify-drive.",
    )
    args = parser.parse_args(argv)
    if args.verify_bytes and not args.verify_drive:
        parser.error("--verify-bytes requires --verify-drive REPORT")
    try:
        copies = review(
            args.plan, args.documents, approved_identity=args.approved_identity
        )
        missing = [
            item for item in copies if not (args.documents / item.target).exists()
        ]
        if args.write:
            for item in missing:
                copy_file(item, args.documents)
        print(
            f"{len(copies)} reviewed, {len(missing)} {'copied' if args.write else 'to copy'}"
        )
        if args.verify_drive:
            verify(copies, args.documents, args.verify_drive, args.verify_bytes)
            result = (
                "SHA-256 matched."
                if args.verify_bytes
                else "sizes matched. Remote bytes unchecked."
            )
            print(f"{len(copies)} Drive paths and {result}")
        return 0
    except PublishError as error:
        print(error, file=sys.stderr)
    except subprocess.SubprocessError:
        print(
            "Drive check failed. Check gwscli auth status and retry.", file=sys.stderr
        )
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RuntimeError):
        print("Check local paths, plan format and Drive metadata.", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
