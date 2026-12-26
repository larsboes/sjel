"""Copies and undo for every change that a command makes to the finance files.

`recorded` copies the files first and writes a manifest. `undo` puts the newest change back, but
only while the files still hold exactly what that change wrote.
"""

import fcntl
import hashlib
import json
import os
import shutil
from contextlib import contextmanager
from datetime import datetime
from pathlib import Path

from ledger_store import replace_files

MANIFEST = "change.json"


def backup_root():
    override = os.environ.get("SJEL_FINANCE_BACKUPS")
    if override:
        return Path(override).expanduser()
    return Path.home() / "Library/Application Support/Sjel/ledger-backups"


def _bytes(path):
    if path.is_symlink():
        raise ValueError(f"Refusing a symbolic link: {path.name}")
    return path.read_bytes() if path.exists() else None


def _digest(content):
    return None if content is None else hashlib.sha256(content).hexdigest()


@contextmanager
def _locked(root):
    root.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (root / ".lock").open("w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("Another finance change is running. Try again.") from None
        yield


def _save(folder, manifest):
    part = folder / (MANIFEST + ".part")
    part.write_text(json.dumps(manifest, ensure_ascii=False, indent=1))
    os.replace(part, folder / MANIFEST)


@contextmanager
def recorded(kind, label, files, *, root=None):
    """Copy `files` before the block runs. Yield a dict that holds the change `id`.

    `files` names every path the block can write, also one that does not exist yet. When the block
    raises, the files go back to their earlier content. When it changes nothing, `id` is None.
    """
    root = root or backup_root()
    paths = list(dict.fromkeys(Path(p).absolute() for p in files))
    with _locked(root):
        before = {path: _bytes(path) for path in paths}
        now = datetime.now().astimezone()
        folder = root / f"{now:%Y-%m-%dT%H%M%S.%f}-{kind}"
        folder.mkdir(mode=0o700)
        entries = []
        for number, path in enumerate(paths):
            copy = None
            if before[path] is not None:
                copy = f"{number:03d}-{path.name}"
                (folder / copy).write_bytes(before[path])
            entries.append(
                {"path": str(path), "copy": copy, "before": _digest(before[path])}
            )
        change = {"id": folder.name}
        try:
            yield change
            for entry, path in zip(entries, paths):
                entry["after"] = _digest(_bytes(path))
            entries = [e for e in entries if e["before"] != e["after"]]
            if not entries:
                shutil.rmtree(folder)
                change["id"] = None
                return
            _save(
                folder,
                {
                    "id": folder.name,
                    "kind": kind,
                    "label": label,
                    "at": now.isoformat(timespec="seconds"),
                    "files": entries,
                    "undone": False,
                },
            )
        except BaseException:
            _restore({path: (_bytes(path), before[path]) for path in paths})
            shutil.rmtree(folder, ignore_errors=True)
            raise


def _restore(changes):
    """Write the `after` content of each path. None removes the file."""
    changes = {p: pair for p, pair in changes.items() if pair[0] != pair[1]}
    replace_files({p: pair for p, pair in changes.items() if pair[1] is not None})
    for path, (_, after) in changes.items():
        if after is None:
            path.unlink(missing_ok=True)


def _manifests(root):
    found = []
    for path in sorted(root.glob(f"*/{MANIFEST}"), reverse=True):
        found.append((path.parent, json.loads(path.read_text())))
    return found


def history(*, root=None, limit=20):
    """Return the newest changes first. Only the newest change that still applies can be undone."""
    entries = []
    open_seen = False
    for _, manifest in _manifests(root or backup_root())[:limit]:
        entry = {key: manifest[key] for key in ("id", "kind", "label", "at", "undone")}
        entry["can_undo"] = not manifest["undone"] and not open_seen
        open_seen = open_seen or not manifest["undone"]
        entries.append(entry)
    return entries


def undo(change_id, *, root=None):
    """Put the files of the newest change back. Refuse when one has changed since."""
    root = root or backup_root()
    with _locked(root):
        current = next(((f, m) for f, m in _manifests(root) if not m["undone"]), None)
        if current is None or current[1]["id"] != change_id:
            raise ValueError("Only the newest change can be undone.")
        folder, manifest = current
        changes = {}
        for entry in manifest["files"]:
            path = Path(entry["path"])
            now = _bytes(path)
            if _digest(now) != entry["after"]:
                raise ValueError(f"{path.name} changed since then. Nothing was undone.")
            old = (folder / entry["copy"]).read_bytes() if entry["copy"] else None
            if _digest(old) != entry["before"]:
                raise ValueError(f"The copy of {path.name} is damaged.")
            changes[path] = now, old
        _restore(changes)
        manifest["undone"] = True
        _save(folder, manifest)
        return {"id": manifest["id"], "label": manifest["label"]}
