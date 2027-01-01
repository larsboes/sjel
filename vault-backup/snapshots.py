"""Publish vault snapshots and report local backup and restore receipts."""

import argparse
from datetime import datetime, timezone
import fcntl
import hashlib
import json
import os
from pathlib import Path
import pwd
from shlex import quote
import subprocess
import sys
import tempfile
from uuid import uuid4


def now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def receipt_path(dest, kind):
    state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
    key = hashlib.sha256(os.fsencode(dest.resolve())).hexdigest()
    return state / "sjel/vault-backup" / key / (kind + ".json")


def record(dest, kind, *, timestamp=None, **fields):
    path = receipt_path(dest, kind)
    path.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as tmp:
        json.dump(dict(time=timestamp or now(), **fields), tmp)
    os.replace(tmp.name, path)


CONFIG = Path.home() / ".config/sjel/vault-backup.json"
# Finance data that the vault does not hold. The name must match `default_ledger_dir` in finance/ledger_store.py.
FINANCE = Path.home() / "Library/Application Support/Sjel/Finance"
# Sjel's own iCloud folder, such as the gear records (item-records/README.md). It exists only after the first use.
RECORDS = Path.home() / "Library/Mobile Documents/iCloud~io~github~larsboes~sjel"
# Settings of the invitation app and the copy of its guests and answers (github.com/larsboes/cloudflare-workers).
INVITATIONS = Path.home() / "Library/Application Support/Invitations"
# The private repository. Its only remote is a homelab node, so this is its copy with older versions.
PRIVATE_REPOSITORY = Path.home() / "Developer/sjel-private"
# Full copies of retired repositories. For some of them this is the last copy.
OLD_REPOSITORIES = Path.home() / "Library/Application Support/Sjel/Backups"
# Original documents that left the vault. A file sync is no backup, because it also syncs a deletion.
DOCUMENTS = Path.home() / "Documents"
# Values that Git does not track (shell/README.md, "Private values").
PRIVATE_VALUES = CONFIG.parent
SSH_OPTIONS = ["-oBatchMode=yes", "-oStrictHostKeyChecking=yes", "-oConnectTimeout=15"]


def destination():
    """The backup disk from CONFIG. There is no default, so a missing file stops the job."""
    config = json.loads(CONFIG.read_text())
    values = [config.get(key) for key in ("host", "mount", "label", "path")]
    if not all(isinstance(v, str) and v for v in values):
        raise ValueError(f"set host, mount, label and path in {CONFIG}")
    host, mount, label, path = values
    if host.startswith("-") or Path(mount) not in Path(path).parents:
        raise ValueError(f"check host, and put path inside mount, in {CONFIG}")
    return host, mount, label, path


def repository():
    host, _, _, path = destination()
    return f"sftp:{host}:{path}"


def restic(*args):
    user = pwd.getpwuid(os.getuid()).pw_name
    command = [
        "/opt/homebrew/bin/restic",
        "-r",
        repository(),
        "-o",
        "sftp.args=" + " ".join(SSH_OPTIONS),
        "--password-command",
        f"/usr/bin/security find-generic-password -a {user} -s local.sjel.vault-backup.restic -w",
        "--json",
        *args,
    ]
    # Never send vault paths or per-file errors to the launch agent log.
    result = subprocess.run(command, capture_output=True, check=True)
    return json.loads(result.stdout.splitlines()[-1])


def homelab(source, action, as_json):
    host, mount, label, path = destination()
    repo = repository()
    key = Path.home() / ".local/state/sjel" / repo
    if action == "status":
        snapshots = restic("snapshots", "--tag", "sjel-vault")
        latest = max(snapshots, key=lambda row: row["time"], default=None)
        result = {
            "destination": repo,
            "latest": latest and latest["id"],
            "time": latest and latest["time"],
            "runs": sorted(row["time"] for row in snapshots),
        }
        print(
            json.dumps(result)
            if as_json
            else f"{repo}: {result['latest']} at {result['time']}"
        )
        return
    started = now()
    record(key, "attempt", timestamp=started, outcome="started")
    try:
        if not source.is_dir():
            raise ValueError("missing vault directory")
        if not any(FINANCE.glob("[0-9][0-9][0-9][0-9].csv")):
            raise ValueError("missing finance data")
        subprocess.run(
            [
                "/usr/bin/ssh",
                *SSH_OPTIONS,
                host,
                f"test -d {quote(path)} && "
                f'test "$(findmnt -rn -t ext4 -T {quote(mount)} -o LABEL)" = {quote(label)}',
            ],
            check=True,
        )
        summary = restic(
            "backup",
            "--quiet",
            "--tag",
            "sjel-vault",
            str(source),
            str(FINANCE),
            str(PRIVATE_VALUES),
            *(
                str(folder)
                for folder in (
                    RECORDS,
                    INVITATIONS,
                    PRIVATE_REPOSITORY,
                    OLD_REPOSITORIES,
                    DOCUMENTS,
                )
                if folder.is_dir()
            ),
        )
        if not summary.get("snapshot_id") or not summary.get("total_files_processed"):
            raise ValueError("no complete vault snapshot reported")
        record(key, "completed", snapshot=summary["snapshot_id"])
        record(key, "attempt", timestamp=started, outcome="completed")
        print(f"vault-backup: {summary['snapshot_id']}")
    except (OSError, ValueError, subprocess.CalledProcessError):
        record(key, "attempt", timestamp=started, outcome="failed")
        raise


def backup(source, dest):
    # Serialize receipts for runs targeting this destination, including offline attempts.
    lock = receipt_path(dest, "attempt").with_name("backup.lock")
    lock.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
    with lock.open("a") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        started = now()
        record(dest, "attempt", timestamp=started, outcome="started")
        if not dest.parent.is_dir():
            record(
                dest,
                "attempt",
                timestamp=started,
                outcome="destination unavailable; skipped",
            )
            print("vault-backup: destination unavailable, skipped")
            return
        try:
            if not source.is_dir():
                raise ValueError(f"missing source directory: {source}")
            source, dest = source.resolve(), dest.resolve()
            if source == dest or source in dest.parents or dest in source.parents:
                raise ValueError("source and destination must be separate trees")
            dest.mkdir(exist_ok=True)
            with (dest / ".backup.lock").open("a") as destination_lock:
                fcntl.flock(destination_lock, fcntl.LOCK_EX)
                latest = dest / "latest"
                stamp = datetime.now().strftime("%Y-%m-%d_%H%M%S") + "-" + uuid4().hex
                with tempfile.TemporaryDirectory(
                    prefix=".partial-", dir=dest
                ) as staging:
                    work = Path(staging)
                    args = ["rsync", "-a", "--checksum"]
                    if latest.is_dir():
                        args.append(f"--link-dest={latest.resolve()}")
                    subprocess.run(
                        [*args, str(source) + "/", str(work / "files") + "/"],
                        check=True,
                    )
                    (work / "files").rename(dest / stamp)
                    pointer = work / "latest"
                    pointer.symlink_to(stamp)
                    os.replace(pointer, latest)
            record(dest, "completed", snapshot=stamp)
            record(dest, "attempt", timestamp=started, outcome="completed")
        except (OSError, ValueError, subprocess.CalledProcessError):
            record(dest, "attempt", timestamp=started, outcome="failed")
            raise
        print(f"vault-backup: {dest / stamp}")


def status_data(dest):
    receipts = {}
    for kind in ("attempt", "completed", "verified"):
        try:
            receipt = json.loads(receipt_path(dest, kind).read_text())
        except FileNotFoundError:
            receipts[kind] = None
            continue
        if "snapshot" in receipt:
            receipt["present"] = (dest / receipt["snapshot"]).is_dir()
        receipts[kind] = receipt
    latest = dest / "latest"
    return {
        "destination": str(dest),
        "available": dest.parent.is_dir(),
        "latest": latest.resolve().name if latest.is_dir() else None,
        "receipts": receipts,
    }


def status(dest, as_json=False):
    data = status_data(dest)
    if as_json:
        print(json.dumps(data, indent=2))
        return
    print(f"Destination: {dest}")
    for kind, label in (
        ("attempt", "Last attempted"),
        ("completed", "Last completed"),
        ("verified", "Last verified restore"),
    ):
        receipt = data["receipts"][kind]
        if receipt is None:
            print(f"{label}: no recorded evidence")
            continue
        detail = receipt.get("outcome") or receipt["snapshot"]
        if "snapshot" in receipt:
            detail += " (present)" if receipt.get("present") else " (unavailable)"
        if "count" in receipt:
            detail += f", {receipt['count']} selected files verified"
        print(f"{label}: {receipt['time']}  {detail}")
    print(f"Latest at destination: {data['latest'] or 'unavailable'}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "action", nargs="?", choices=["backup", "status"], default="backup"
    )
    parser.add_argument("--json", action="store_true", help="Emit status as JSON")
    args = parser.parse_args()
    target = os.environ.get("DEST")
    source = Path(
        os.environ.get("SJEL_VAULT")
        or Path.home() / "Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault"
    )
    try:
        if not target:
            homelab(source, args.action, args.json)
        elif args.action == "status":
            status(Path(target).absolute(), as_json=args.json)
        else:
            backup(source, Path(target).absolute())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"vault-backup: {error}")
