"""The way back: bring what an agent saved in one Drive folder into the vault inbox, for review.

It only adds notes. It never changes a vault note, and it changes nothing in Drive.
The text comes from outside, so nothing in it may run or load when the note opens.
"""

from __future__ import annotations

import hashlib
import json
import re
import sys
import tempfile
from pathlib import Path

from drive_publish import (
    PublishError,
    Runner,
    check_folder,
    gog,
    load_state,
    save_state,
)

INBOX = "Resources/Inbox"
# The newest files first, so a full folder never hides a new one.
MAX_FILES = 100
MAX_CHARS = 1_000_000
FIELDS = (
    "files(id,name,mimeType,ownedByMe,trashed,createdTime,modifiedTime,webViewLink)"
)
DOC = "application/vnd.google-apps.document"
FOLDER = "application/vnd.google-apps.folder"
TEXT = {"text/plain", "text/markdown", "text/x-markdown"}

FENCE = re.compile(r"^((?:[ \t>]|[-*+][ \t]|\d+[.)][ \t])*)(`{3,}|~{3,})(.*)$", re.M)
# A block of any other language can belong to a plugin that runs it, such as `html-embed`.
PLAIN_LANGUAGES = set(
    "text txt md markdown python py javascript js typescript ts tsx jsx bash sh zsh shell console "
    "json yaml yml toml ini xml html css sql rust swift go java kotlin c cpp csharp r ruby php "
    "dockerfile diff csv latex tex".split()
)
HTML_TAG = re.compile(
    r"<(?=/?(?:iframe|img|image|script|embed|object|video|audio|source|track|link|style|svg|form|"
    r"input|button|base|meta|portal|frame|frameset|webview)\b)",
    re.I,
)
LOADING_TAG = re.compile(
    r"<(?=[a-z][^>]*\b(?:style|src|srcset|poster|background)\s*=)", re.I
)
INLINE_IMAGE_DATA = re.compile(r"^\[[^\]]+\]:\s*<?data:.*$\n?", re.M)
ESCAPED_LINK = re.compile(r"\\\[\\\[(.+?)\\\]\\\]")


def defuse(text: str) -> str:
    """The same text, without anything that runs a plugin or loads a remote file."""
    text = INLINE_IMAGE_DATA.sub("", text)
    # Google's export escapes a wikilink that the agent wrote as plain text.
    text = ESCAPED_LINK.sub(lambda m: f"[[{m.group(1)}]]".replace("\\", ""), text)
    text = re.sub(r"!+\[", "[", text)
    text = LOADING_TAG.sub("&lt;", HTML_TAG.sub("&lt;", text))

    def fence(m: re.Match) -> str:
        info = m.group(3).strip()
        language = info.split()[0].lower() if info else ""
        safe = not language or language in PLAIN_LANGUAGES
        return m.group(0) if safe else f"{m.group(1)}{m.group(2)}text"

    return FENCE.sub(fence, text)


def note_name(title: str, day: str) -> str:
    """A file name without the characters that break a path or a wikilink."""
    clean = re.sub(r'[\x00-\x1f\\/:*?"<>|#^\[\]]+', " ", title)
    clean = re.sub(r"\.(md|txt)$", "", " ".join(clean.split()), flags=re.I)
    clean = clean.strip(" .")[:80].strip(" .") or "Untitled"
    return clean if clean.startswith(day) else f"{day} {clean}"


def note_text(file: dict, body: str) -> str:
    def quoted(value: str) -> str:
        return json.dumps(value, ensure_ascii=False)

    return "\n".join(
        [
            "---",
            "type: note",
            "status: inbox",
            f"summary: {quoted(defuse(file['name']))}",
            f"source: {quoted(file.get('webViewLink', ''))}",
            f"captured: {file['createdTime'][:10]}",
            "---",
            "",
            "> [!warning] An agent saved this through Google Drive. Nobody checked it yet.",
            "",
            defuse(body).strip(),
            "",
        ]
    )


def add_note(folder: Path, name: str, text: str) -> str:
    """Write a new file. An existing note stays, and the same text is not saved twice."""
    for number in range(1, 100):
        path = folder / (f"{name}.md" if number == 1 else f"{name} {number}.md")
        try:
            with path.open("x", encoding="utf-8") as file:
                file.write(text)
            return path.name
        except FileExistsError:
            if path.read_text(encoding="utf-8", errors="replace") == text:
                return path.name
    raise PublishError(f"too many notes with the name {name}")


def read_file(file: dict, run: Runner) -> str:
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / "note.md"
        if file["mimeType"] == DOC:
            run(["docs", "export", file["id"], "--format", "md", "--out", str(out)])
        else:
            run(["drive", "download", file["id"], "--out", str(out)])
        try:
            return out.read_text(encoding="utf-8-sig")
        except (OSError, UnicodeDecodeError) as error:
            raise PublishError(f"cannot read the download: {error}") from error


def collect(
    vault: Path,
    folder_id: str,
    state_path: Path,
    write: bool,
    run: Runner = gog,
    out=None,
    problems: list[str] | None = None,
) -> int:
    """Bring new and changed files into the inbox. Returns 1 when a file did not get through."""
    out = out or sys.stdout
    problems = [] if problems is None else problems
    inbox = vault / INBOX
    if not inbox.is_dir():
        raise PublishError(f"no inbox in the vault: {inbox}")
    state = load_state(state_path)
    check_folder(run, folder_id)
    listing = run(
        ["drive", "ls", "--parent", folder_id, "--max", str(MAX_FILES)]
        + ["--sort", "modifiedTime", "--order", "desc", "--fields", FIELDS]
    )
    added = 0
    for file in listing.get("files") or []:
        known = state.get(file["id"], {})
        if (
            file.get("trashed")
            or file["mimeType"] == FOLDER
            or known.get("modified") == file["modifiedTime"]
        ):
            continue

        def problem(reason: str, file: dict = file) -> None:
            problems.append(f"{file['name']}: {reason}")
            print(f"error   {problems[-1]}", file=out)

        # Another person can put a file into a shared folder. Only the owner's agents may write here.
        if not file.get("ownedByMe"):
            problem("it belongs to someone else, so it stays in Drive")
            continue
        if file["mimeType"] != DOC and file["mimeType"] not in TEXT:
            problem(f"{file['mimeType']} is not text, so it stays in Drive")
            continue
        try:
            body = read_file(file, run)
        except PublishError as error:
            problem(str(error))
            continue
        if len(body) > MAX_CHARS:
            problem("it is too long for a note, so it stays in Drive")
            continue
        digest = hashlib.sha256(body.encode()).hexdigest()
        same = known.get("hash") == digest
        if not body.strip() or same:
            # Drive also moves the time without an edit. An empty file can still get its text.
            if same and write:
                state[file["id"]]["modified"] = file["modifiedTime"]
                save_state(state_path, state)
            continue
        name = note_name(file["name"], file["createdTime"][:10])
        added += 1
        if write:
            name = add_note(inbox, name, note_text(file, body)).removesuffix(".md")
            state[file["id"]] = {
                "hash": digest,
                "modified": file["modifiedTime"],
                "note": f"{INBOX}/{name}.md",
            }
            save_state(state_path, state)
        print(f"collect {file['name']}  → {INBOX}/{name}.md", file=out)
    print(
        f"{'Collected' if write else 'Would collect'} {added} notes from Drive.",
        file=out,
    )
    return 1 if problems else 0
