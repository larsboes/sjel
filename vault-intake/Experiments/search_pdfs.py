# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Prepare verified whole-PDF readings for offline search. No vault writes."""

import argparse
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time
import unicodedata

import reading_jobs as jobs

DEFAULT = Path.home() / "Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault"
FILED = ("Areas", "Atlas", "Knowledge", "Projects", "Resources/Library")
DENIED = {"_private", "secret", "secrets", "vaultwarden"}
IDLE_SECONDS = 60


def admitted(relative, excluded):
    name = unicodedata.normalize("NFC", relative.as_posix()).casefold()
    return (
        "credentials" not in name
        and "\\" not in name
        and not any(p.startswith(".") or p in DENIED for p in name.split("/"))
        and not any(name == x or name.startswith(x + "/") for x in excluded)
    )


def available(path):
    info = path.lstat()
    return not (stat.S_ISLNK(info.st_mode) or getattr(info, "st_flags", 0) & 0x40000000)


def files(vault):
    jobs.require(vault.is_absolute() and vault.resolve() == vault)
    config = vault / ".obsidian"
    jobs.require(available(config) and available(config / "app.json"))
    filters = json.loads((config / "app.json").read_bytes()).get(
        "userIgnoreFilters", []
    )
    jobs.require(
        isinstance(filters, list)
        and all(isinstance(s, str) and s and not s.startswith("/") for s in filters),
        "Review unsupported exclusion rules before scanning.",
    )
    excluded = {
        "areas/identity",
        *(unicodedata.normalize("NFC", x.rstrip("/")).casefold() for x in filters),
    }
    for folder in FILED:
        root = vault / folder
        if not all(
            admitted(p.relative_to(vault), excluded)
            and os.path.lexists(p)
            and available(p)
            for p in ([root.parent, root] if "/" in folder else [root])
        ):
            continue
        for parent, subdirs, names in root.walk(on_error=raise_error):
            subdirs[:] = sorted(
                n
                for n in subdirs
                if admitted((parent / n).relative_to(vault), excluded)
                and available(parent / n)
            )
            for name in sorted(names):
                path = parent / name
                if (
                    path.suffix.casefold() == ".pdf"
                    and admitted(path.relative_to(vault), excluded)
                    and available(path)
                    and path.is_file()
                ):
                    yield path


def raise_error(error):
    raise error


def stamp(path):
    info = path.lstat()
    jobs.require(
        stat.S_ISREG(info.st_mode) and not getattr(info, "st_flags", 0) & 0x40000000
    )
    return [
        str(n) for n in (info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns)
    ]


def prepare(root, path, binary):
    before = stamp(path)
    key, hit, doc, _, created = jobs.process(root, path, None, False, binary, True)
    jobs.require(before == stamp(path))
    # Publish only a locator. The reader's existing expiry sweep owns the text.
    marker = jobs.encode(
        {
            "version": 1,
            "path": jobs.digest(unicodedata.normalize("NFC", str(path)).encode()),
            "stamp": before,
            "expires": created + jobs.LIFETIME,
            "reading": jobs.digest(jobs.encode(doc)),
        }
    )
    folder = root / key
    with tempfile.TemporaryDirectory(prefix="work-", dir=root) as tmp:
        pending = Path(tmp) / jobs.SEARCH
        with open(pending, "xb", opener=jobs.private_open) as out:
            out.write(marker)
        pending.replace(folder / jobs.SEARCH)
    return hit, len(doc["pages"])


def idle_on_power():
    power = subprocess.check_output(["/usr/bin/pmset", "-g", "batt"], timeout=5)
    if b"AC Power" not in power.splitlines()[0]:
        return False
    report = subprocess.check_output(
        ["/usr/sbin/ioreg", "-c", "IOHIDSystem", "-r", "-d", "1"], timeout=5
    )
    idle = re.search(rb'"HIDIdleTime"\s*=\s*(\d+)', report)
    return bool(idle and int(idle[1]) >= IDLE_SECONDS * 1_000_000_000)


def run(vault, root, deadline):
    binary = jobs.digest(jobs.READER.read_bytes())
    with jobs.locked(root):
        jobs.expire(root, time.time())
    hits = done = failed = pages = 0
    for path in files(vault):
        if time.monotonic() >= deadline or not idle_on_power():
            print("Paused at a file boundary. Run the same command to resume.")
            return 2
        try:
            with jobs.locked(root):
                hit, count = prepare(root, path, binary)
            hits += hit
            pages += count
        except BlockingIOError:
            raise
        except (
            jobs.Refused,
            OSError,
            ValueError,
            KeyError,
            TypeError,
            subprocess.SubprocessError,
        ):
            failed += 1
        done += 1
        if done % 10 == 0:
            print(
                f"processed={done} reused={hits} pages={pages} failed={failed}",
                flush=True,
            )
    print(f"finished={done} reused={hits} pages={pages} failed={failed}")
    return int(bool(failed))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--vault", type=Path, default=Path(os.environ.get("SJEL_VAULT") or DEFAULT)
    )
    parser.add_argument("--hours", type=float, default=6)
    parser.add_argument(
        "--run",
        action="store_true",
        help="Wait for inactivity and prepare filed PDFs. Without this flag only count eligible files.",
    )
    args = parser.parse_args()
    jobs.require(0 < args.hours <= 12)
    if not args.run:
        print(f"eligible={sum(1 for _ in files(args.vault))} extraction=off")
        return 0
    subprocess.run(
        ["/bin/launchctl", "print", f"gui/{os.getuid()}/local.sjel.reading-expiry"],
        capture_output=True,
        check=True,
        timeout=5,
    )
    deadline = time.monotonic() + args.hours * 3600
    print("Waiting for AC power and inactivity. Press Ctrl-C to cancel.", flush=True)
    while not idle_on_power():
        if time.monotonic() >= deadline:
            return 2
        time.sleep(10)
    return run(args.vault, jobs.ROOT, deadline)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit("Stopped. Completed jobs remain reusable.")
    except (
        jobs.Refused,
        OSError,
        ValueError,
        TypeError,
        KeyError,
        subprocess.SubprocessError,
    ):
        sys.exit(
            "Stopped. Check the release reader, exclusion rules, cache lock and expiry service."
        )
