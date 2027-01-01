#!/usr/bin/env python3
"""drive-publish: vault notes to Google Docs, and what agents saved in Drive to the vault inbox.

Pure Python 3 stdlib. Google access goes through the installed `gog` CLI.
Every run is a dry run until you add --write. The vault stays the source of truth:
publishing never writes to the vault, never deletes a Doc, and skips a Doc edited in Drive.
Collecting only adds notes to the inbox.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import tomllib
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Sequence

DEFAULT_VAULT_PATH = (
    Path.home()
    / "Library"
    / "Mobile Documents"
    / "iCloud~md~obsidian"
    / "Documents"
    / "Vault"
)
DEFAULT_STATE_DIR = Path.home() / ".local" / "state" / "sjel" / "drive-publish"
SCOPE_FILE = Path(__file__).resolve().parent / "scope.toml"
CONFIG = Path.home() / ".config/sjel/drive-publish.json"
# Bump when render() output changes, so every Doc is rewritten once.
RENDER_VERSION = "1"
AUTOPILOT = Path(__file__).resolve().parent.parent / "security/autopilot.py"
# Without a login or a network, each call waits for its timeout. So a run gives up early.
MAX_FAILURES_IN_A_ROW = 3

IMAGE_EXTENSIONS = {"png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "avif", "bmp"}
WIKILINK = re.compile(r"(!?)\[\[([^\]|]+?)(?:\|([^\]]+))?\]\]")
MD_IMAGE = re.compile(r"!\[[^\]]*\]\([^)]*\)")
COMMENT = re.compile(r"%%.*?%%", re.S)
CALLOUT = re.compile(r"^((?:\s*>)+\s*)\[!([\w-]+)(?:\|[^\]]*)?\][+-]?[ \t]*(.*)$", re.M)
# Obsidian's own callout types get a label; a custom type (a CSS hook) keeps only its title.
CALLOUT_LABELS = {
    "note",
    "abstract",
    "summary",
    "info",
    "todo",
    "tip",
    "hint",
    "important",
    "success",
    "check",
    "done",
    "question",
    "help",
    "faq",
    "warning",
    "caution",
    "attention",
    "failure",
    "fail",
    "missing",
    "danger",
    "error",
    "bug",
    "example",
    "quote",
    "cite",
}
# Display-only properties.
SKIP_PROPERTIES = {"cssclasses", "icon"}
FENCE = re.compile(r"^```(base|dataview|dataviewjs|tasks)\s*\n.*?^```\s*$", re.M | re.S)


class PublishError(RuntimeError):
    """User-facing CLI error."""


# ---------------------------------------------------------------------------
# Scope
# ---------------------------------------------------------------------------


@dataclass
class Scope:
    folder_id: str
    include: list[str]
    exclude_git_dir: Path
    exclude: tuple[str, ...] = ()


def config_folder_id(key: str = "folder_id") -> str:
    """A Drive folder from CONFIG. There is no default, so a missing file stops the run."""
    example = Path(__file__).resolve().parent / "config.example.json"
    try:
        folder_id = json.loads(CONFIG.read_text(encoding="utf-8")).get(key)
    except FileNotFoundError:
        raise PublishError(
            f"no Drive folder: copy {example} to {CONFIG} and set {key}"
        ) from None
    except (OSError, ValueError, AttributeError) as error:
        raise PublishError(f"cannot read {CONFIG}: {error}") from error
    if not isinstance(folder_id, str) or not folder_id:
        raise PublishError(f"set {key} in {CONFIG}")
    return folder_id


def load_scope(path: Path = SCOPE_FILE) -> Scope:
    data = tomllib.loads(path.read_text(encoding="utf-8"))
    include = [str(p) for p in data.get("include", [])]
    if not include:
        raise PublishError(f"{path}: set at least one include folder")
    exclude = [str(p) for p in data.get("exclude", [])]
    bad = [
        p
        for p in include + exclude
        if not p.endswith("/") or p.startswith("/") or ".." in p
    ]
    if bad:
        raise PublishError(
            f"{path}: entries must be vault-relative folders ending in '/': {bad}"
        )
    return Scope(
        str(data.get("folder_id") or config_folder_id()),
        include,
        Path(os.path.expanduser(str(data["exclude_git_dir"]))),
        tuple(exclude),
    )


def excluded(vault: Path, git_dir: Path, paths: Sequence[str]) -> set[str]:
    """Paths the vault history exclude list ignores. Git applies the rules, so they stay in one place."""
    if not paths:
        return set()
    if not (git_dir / "info" / "exclude").is_file():
        raise PublishError(f"exclude list not found: {git_dir}/info/exclude")
    result = subprocess.run(
        [
            "git",
            f"--git-dir={git_dir}",
            f"--work-tree={vault}",
            "check-ignore",
            "--no-index",
            "--stdin",
            "-z",
        ],
        input="\0".join(paths) + "\0",
        capture_output=True,
        text=True,
    )
    if result.returncode not in (0, 1):  # 1 means nothing is ignored
        raise PublishError(f"git check-ignore failed: {result.stderr.strip()}")
    return {p for p in result.stdout.split("\0") if p}


def scoped_notes(vault: Path, scope: Scope) -> list[str]:
    found: set[str] = set()
    for folder in scope.include:
        root = vault / folder
        if not root.is_dir():
            raise PublishError(f"include folder not in the vault: {folder}")
        found.update(
            p.relative_to(vault).as_posix()
            for p in root.rglob("*.md")
            if not any(part.startswith(".") for part in p.relative_to(vault).parts)
        )
    paths = sorted(p for p in found if not p.startswith(scope.exclude))
    skip = excluded(vault, scope.exclude_git_dir, paths)
    return [p for p in paths if p not in skip]


# ---------------------------------------------------------------------------
# Render
# ---------------------------------------------------------------------------


def split_frontmatter(text: str) -> tuple[list[str], str]:
    if not text.startswith("---\n"):
        return [], text
    end = text.find("\n---", 4)
    if end == -1:
        return [], text
    body_start = text.find("\n", end + 4)
    return text[4:end].splitlines(), text[body_start + 1 :] if body_start != -1 else ""


def _unquote(value: str) -> str:
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        return value[1:-1]
    return value


def properties(lines: list[str]) -> list[tuple[str, str]]:
    """Top-level keys with scalar, block-list or inline-list values. Nested maps are skipped."""
    props: list[tuple[str, list[str]]] = []
    for line in lines:
        if m := re.match(r"^([A-Za-z0-9_-]+):\s*(.*)$", line):
            key, value = m.group(1), m.group(2).strip()
            if value.startswith("[") and value.endswith("]"):
                items = [_unquote(v) for v in value[1:-1].split(",") if v.strip()]
            else:
                items = [_unquote(value)] if value else []
            props.append((key, items))
        elif (m := re.match(r"^\s+-\s+(.*)$", line)) and props:
            props[-1][1].append(_unquote(m.group(1)))
    return [(k, ", ".join(v)) for k, v in props if v and k not in SKIP_PROPERTIES]


def link_text(target: str, alias: str | None) -> str:
    if alias:
        return alias.strip()
    path, _, heading = target.partition("#")
    name = (
        path.rsplit("/", 1)[-1].removesuffix(".md").removesuffix(".base")
        if path
        else ""
    )
    heading = heading.lstrip("^")
    return f"{name} › {heading}" if name and heading else name or heading


def _wikilink(m: re.Match) -> str:
    embed, target, alias = m.group(1), m.group(2), m.group(3)
    if not embed:
        return link_text(target, alias)
    path = target.partition("#")[0]
    ext = path.rsplit(".", 1)[-1].lower() if "." in path.rsplit("/", 1)[-1] else ""
    if ext in IMAGE_EXTENSIONS:
        return ""
    if ext == "base":
        return f"(Obsidian view: {link_text(target, alias)})"
    if ext and ext != "md":
        return f"(attachment: {link_text(target, alias)})"
    return f"(see note: {link_text(target, alias)})"


def _callout(m: re.Match) -> str:
    prefix, kind, title = m.group(1), m.group(2).lower(), m.group(3).strip()
    if kind in CALLOUT_LABELS:
        return f"{prefix}**{kind.capitalize()}:** {title}".rstrip()
    return f"{prefix}**{title}**" if title else prefix.rstrip()


def render(rel_path: str, text: str) -> str:
    """Obsidian Markdown to plain Markdown that Drive converts cleanly."""
    front, body = split_frontmatter(text)
    body = COMMENT.sub("", body)
    body = FENCE.sub(lambda m: f"(Obsidian {m.group(1)} view, not published)\n", body)
    body = MD_IMAGE.sub("", body)
    body = WIKILINK.sub(_wikilink, body)
    body = CALLOUT.sub(_callout, body)
    body = re.sub(r"\n{3,}", "\n\n", body).strip()
    title = Path(rel_path).stem
    if not body.startswith("# "):
        body = f"# {title}\n\n{body}"
    head, _, rest = body.partition("\n")
    props = [(k, WIKILINK.sub(_wikilink, v)) for k, v in properties(front)]
    meta = [
        f"Vault note: {rel_path}. Published from Obsidian; edits here are not kept."
    ]
    if props:
        meta += ["", "Properties:", ""] + [f"- {k}: {v}" for k, v in props]
    return "\n".join([head, "", *meta, rest]).rstrip() + "\n"


def doc_titles(paths: Sequence[str]) -> dict[str, str]:
    """The note name, plus the parent folder when two notes share a name."""
    stems: dict[str, int] = {}
    for p in paths:
        stems[Path(p).stem] = stems.get(Path(p).stem, 0) + 1
    return {
        p: Path(p).stem
        if stems[Path(p).stem] == 1
        else f"{Path(p).stem} ({Path(p).parent.name})"
        for p in paths
    }


def digest(title: str, markdown: str) -> str:
    return hashlib.sha256(f"{RENDER_VERSION}\0{title}\0{markdown}".encode()).hexdigest()


# ---------------------------------------------------------------------------
# Plan
# ---------------------------------------------------------------------------


@dataclass
class Item:
    path: str
    title: str
    markdown: str
    hash: str
    action: str  # create | update | ok | stale
    doc_id: str = ""


def plan(vault: Path, scope: Scope, state: dict) -> list[Item]:
    paths = scoped_notes(vault, scope)
    titles = doc_titles(paths)
    items: list[Item] = []
    for p in paths:
        md = render(p, (vault / p).read_text(encoding="utf-8"))
        h = digest(titles[p], md)
        known = state.get(p)
        action = "create" if not known else "ok" if known["hash"] == h else "update"
        items.append(
            Item(p, titles[p], md, h, action, known["doc_id"] if known else "")
        )
    for p, known in sorted(state.items()):
        if p not in titles:
            items.append(Item(p, "", "", "", "stale", known["doc_id"]))
    return items


def notes_with_secrets(items: Sequence[Item]) -> dict[str, str]:
    """Path to rule name, for each rendered note in which gitleaks finds a key or token."""
    if not items:
        return {}
    with tempfile.TemporaryDirectory() as tmp:
        notes, report = Path(tmp) / "notes", Path(tmp) / "report.json"
        notes.mkdir()
        for number, item in enumerate(items):
            (notes / f"{number}.md").write_text(item.markdown, encoding="utf-8")
        try:
            result = subprocess.run(
                ["gitleaks", "dir", str(notes), "--no-banner", "--redact"]
                + ["--ignore-gitleaks-allow", "--exit-code", "0"]
                + ["--report-format", "json", "--report-path", str(report)],
                capture_output=True,
                text=True,
            )
        except FileNotFoundError:
            raise PublishError("gitleaks is missing: brew install gitleaks") from None
        if result.returncode != 0 or not report.is_file():
            raise PublishError(f"gitleaks failed: {result.stderr.strip()[-300:]}")
        found = json.loads(report.read_text(encoding="utf-8") or "[]")
    return {items[int(Path(f["File"]).stem)].path: f["RuleID"] for f in found}


# ---------------------------------------------------------------------------
# Drive through gog
# ---------------------------------------------------------------------------

Runner = Callable[[list[str]], dict]


def gog(args: list[str]) -> dict:
    result = subprocess.run(
        ["gog", *args, "-j", "--no-input"], capture_output=True, text=True
    )
    if result.returncode != 0:
        output = (result.stderr or result.stdout).strip()
        reason = output.partition("\n")[0] or f"exit code {result.returncode}"
        raise PublishError(f"gog {args[0]} {args[1]}: {reason}")
    return json.loads(result.stdout or "{}")


def remote_text(run: Runner, doc_id: str) -> str | None:
    """Hash of the Doc text as Drive returns it, or None when the Doc is gone or trashed.

    Content, not modifiedTime: Drive moves modifiedTime by a second or two after a create
    with no edit, which made untouched Docs look edited.
    """
    try:
        if run(["drive", "get", doc_id]).get("file", {}).get("trashed"):
            return None
        text = run(["docs", "cat", doc_id]).get("text", "")
    except PublishError:
        return None
    return hashlib.sha256(text.encode()).hexdigest()


def push(item: Item, folder_id: str, run: Runner) -> str:
    with tempfile.NamedTemporaryFile(
        "w", suffix=".md", encoding="utf-8", delete=False
    ) as tmp:
        tmp.write(item.markdown)
    try:
        if item.action == "create":
            return run(
                [
                    "docs",
                    "create",
                    item.title,
                    "--parent",
                    folder_id,
                    "--file",
                    tmp.name,
                ]
            )["file"]["id"]
        run(
            [
                "docs",
                "write",
                item.doc_id,
                "--file",
                tmp.name,
                "--markdown",
                "--replace",
                "--check-orphans",
            ]
        )
        if run(["drive", "get", item.doc_id]).get("file", {}).get("name") != item.title:
            run(["drive", "rename", item.doc_id, item.title])
        return item.doc_id
    finally:
        os.unlink(tmp.name)


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def load_state(path: Path) -> dict:
    return json.loads(path.read_text()) if path.is_file() else {}


def save_state(path: Path, state: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(state, ensure_ascii=False, indent=1, sort_keys=True))
    tmp.replace(path)


def vault_path(args: argparse.Namespace) -> Path:
    return Path(
        args.vault or os.environ.get("SJEL_VAULT") or DEFAULT_VAULT_PATH
    ).expanduser()


def state_file(args: argparse.Namespace, name: str) -> Path:
    folder = args.state_dir or os.environ.get("SJEL_DRIVE_PUBLISH_STATE_DIR")
    return Path(folder or DEFAULT_STATE_DIR) / name


def check_folder(run: Runner, folder_id: str) -> None:
    """Stop before the first file when the login is lost or the folder is in the trash.

    Drive still takes and lists files for a folder in the trash, and deletes them with it.
    """
    if run(["drive", "get", folder_id]).get("file", {}).get("trashed"):
        raise PublishError(
            f"the Drive folder {folder_id} is in the trash. Restore it, "
            "or see “A new folder” in drive-publish/README.md."
        )


def cmd_publish(
    args: argparse.Namespace,
    run: Runner = gog,
    out=None,
    problems: list[str] | None = None,
) -> int:
    out = out or sys.stdout
    problems = [] if problems is None else problems
    vault = vault_path(args)
    scope = load_scope(Path(args.scope) if args.scope else SCOPE_FILE)
    state_path = state_file(args, "docs.json")
    state = load_state(state_path)
    items = plan(vault, scope, state)
    held = notes_with_secrets([i for i in items if i.action in ("create", "update")])
    for item in items:
        if item.path in held:
            item.action = "held"

    counts: dict[str, int] = {}
    for item in items:
        counts[item.action] = counts.get(item.action, 0) + 1
        if item.action != "ok":
            print(
                f"{item.action:7} {item.path}"
                + (f"  → “{item.title}”" if item.action == "create" else "")
                + (f"  ({held[item.path]})" if item.action == "held" else ""),
                file=out,
            )
    print(
        ", ".join(f"{n} {a}" for a, n in sorted(counts.items())) or "nothing in scope",
        file=out,
    )
    if any(i.action == "stale" for i in items):
        print(
            "stale: the note left the scope or the vault. Its Doc stays in Drive; delete it there if unwanted.",
            file=out,
        )
    if held:
        print("held: gitleaks found a key or token. The note is not sent.", file=out)
    if not args.write:
        print("Dry run. Add --write to publish.", file=out)
        return 0
    check_folder(run, scope.folder_id)

    written = conflicts = failed = in_a_row = 0
    for item in items:
        if item.action not in ("create", "update"):
            continue
        if item.action == "update":
            remote = remote_text(run, item.doc_id)
            known = state[item.path]["remote"]
            if remote is None:
                item.action = "create"  # the Doc was deleted in Drive: publish it again
            elif (
                known and remote != known
            ):  # "" means a failed write: Drive state unknown, rewrite
                print(
                    f"skip    {item.path}: its Doc was edited in Drive. Copy the edit into the note, "
                    f"then remove the entry from {state_path} to republish.",
                    file=out,
                )
                conflicts += 1
                problems.append(f"{item.path}: its Doc was edited in Drive")
                continue
        try:
            doc_id = push(item, scope.folder_id, run)
        except PublishError as error:
            # A timed-out write can still land in Drive. Forget the Doc text, so the next run
            # rewrites it and does not report the partial write as an edit.
            print(f"error   {item.path}: {error}", file=out)
            problems.append(f"{item.path}: {error}")
            failed += 1
            in_a_row += 1
            if item.path in state:
                state[item.path]["remote"] = ""
                save_state(state_path, state)
            if in_a_row == MAX_FAILURES_IN_A_ROW:
                print(f"Stopped after {in_a_row} failures in a row.", file=out)
                break
            continue
        in_a_row = 0
        state[item.path] = {
            "doc_id": doc_id,
            "hash": item.hash,
            "remote": remote_text(run, doc_id) or "",
        }
        save_state(
            state_path, state
        )  # after each Doc, so an interrupted run resumes cleanly
        written += 1
    print(
        f"Published {written} Docs."
        + (f" Skipped {conflicts} edited in Drive." if conflicts else "")
        + (f" {failed} failed; run again to retry." if failed else ""),
        file=out,
    )
    return 1 if conflicts or failed else 0


def cmd_collect(
    args: argparse.Namespace,
    run: Runner = gog,
    out=None,
    problems: list[str] | None = None,
) -> int:
    from collect_notes import collect

    return collect(
        vault_path(args),
        config_folder_id("inbox_folder_id"),
        state_file(args, "collected.json"),
        args.write,
        run,
        out,
        problems,
    )


def set_notice(found: list[dict[str, str]]) -> None:
    """Replace this tool's notices in Needs You. An empty list clears them."""
    uv = shutil.which("uv") or "/opt/homebrew/bin/uv"
    subprocess.run(
        [uv, "run", "-q", str(AUTOPILOT), "notice", "--scope", "drive-publish"],
        cwd=AUTOPILOT.parent,
        input=json.dumps(found),
        text=True,
        check=True,
        timeout=300,
    )


def cmd_nightly(
    args: argparse.Namespace,
    run: Runner = gog,
    out=None,
    notify: Callable[[list[dict[str, str]]], None] = set_notice,
) -> int:
    """Collect, then publish. One part still runs when the other fails."""
    out = out or sys.stdout
    args.write = True
    found = []
    for key, title, command in (
        ("collect", "Notes from Drive did not reach the vault inbox", cmd_collect),
        ("publish", "Vault notes did not reach Google Drive", cmd_publish),
    ):
        problems: list[str] = []
        try:
            command(args, run, out, problems)
        except (PublishError, OSError, ValueError) as error:
            print(f"error   {key}: {error}", file=out)
            problems.append(str(error))
        if problems:
            more = f"\n+{len(problems) - 5} more" if len(problems) > 5 else ""
            detail = "\n".join(problems[:5]) + more
            found.append({"key": key, "title": title, "detail": detail})
    notify(found)
    return 1 if found else 0


def cmd_documents(args: argparse.Namespace) -> int:
    from move_documents import cmd_documents as run

    return run(args)


COMMANDS = {
    "publish": cmd_publish,
    "collect": cmd_collect,
    "nightly": cmd_nightly,
    "documents": cmd_documents,
}


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="drive-publish", description=__doc__.splitlines()[0]
    )
    parser.add_argument(
        "command",
        nargs="?",
        choices=COMMANDS,
        default="publish",
        help="publish notes as Docs (default), collect new files from Drive, "
        "nightly for both with --write, or documents to move the originals "
        "of one vault folder to the folder that Drive syncs",
    )
    parser.add_argument(
        "folder", nargs="?", help="documents: the vault folder, such as Areas/Travel"
    )
    parser.add_argument(
        "--skip",
        action="append",
        default=[],
        metavar="PATTERN",
        help="documents: leave files whose vault path matches, such as '*/Exports/*'",
    )
    parser.add_argument(
        "--documents", help="documents: the synced folder (default: ~/Documents)"
    )
    parser.add_argument(
        "--vault", help="Vault path (default: $SJEL_VAULT or the iCloud vault)"
    )
    parser.add_argument(
        "--state-dir",
        help="Note-to-Doc map (default: ~/.local/state/sjel/drive-publish)",
    )
    parser.add_argument(
        "--scope", help=f"Scope file (default: {SCOPE_FILE.name} next to the tool)"
    )
    parser.add_argument(
        "--write",
        action="store_true",
        help="Create and update Docs, add inbox notes or move documents (default: dry run)",
    )
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return COMMANDS[args.command](args)
    except (
        PublishError,
        OSError,
        json.JSONDecodeError,
        tomllib.TOMLDecodeError,
    ) as error:
        print(f"drive-publish: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
