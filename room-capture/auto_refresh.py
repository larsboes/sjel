"""Process guided walk requests. Idle checks use only the standard library."""

import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys

STAMP = re.compile(r"\d{4}-\d{2}-\d{2}_\d{4}")


def pending(vault):
    housing = vault / "Areas/Housing"
    for request in sorted(housing.glob("*/Scans/*/walk-request.json")):
        scan = request.parent
        if not STAMP.fullmatch(scan.name) or any(
            p.is_symlink() for p in (housing, *request.parents[:3], request)
        ):
            continue
        status = scan / "walk-status.json"
        if status.is_symlink():
            continue
        try:
            state = json.loads(status.read_text()) if status.is_file() else {}
        except (ValueError, OSError):
            continue
        if isinstance(state, dict) and state.get("state") not in ("synced", "review"):
            yield scan, state


def fetch(root, flat, stamp):
    import room_capture as rc

    local = rc.child(root / "Rooms", flat) / stamp
    if local.is_dir():
        return local
    with rc.exclusive(root, "pull", "Another pull is running"):
        for phone in rc.Phone.paired():
            try:
                records = rc.complete_on_phone(phone.files(rc.PHONE_ROOT, recurse=True))
                for key, size in records.items():
                    if (
                        key[0] == "Rooms"
                        and rc.nfc(key[1]) == rc.nfc(flat)
                        and key[2] == stamp
                    ):
                        rc.pull_capture(phone, root, key, size)
                        return local
            except (rc.CaptureError, OSError):
                continue
    return None


def sync(flat, stamp):
    tool = Path(__file__).resolve().parents[1] / "web/send-scans"
    subprocess.run(
        [tool, f"--flat={flat}", "--stamp", stamp, "--write"], check=True, timeout=600
    )


def process(root, scan, state):
    import guide
    import room_capture as rc

    def mark(name, **extra):
        nonlocal state
        value = {"state": name, **extra}
        if value != state:
            rc.write_json(scan / "walk-status.json", value)
            state = value

    flat = rc.safe_name(scan.parent.parent.name)
    base = rc.child(root / "Rooms", flat)
    request = rc.read_json(scan / "walk-request.json")
    if (
        request.get("format") != "sjel-walk/1"
        or not isinstance(request.get("photos"), int)
        or request["photos"] < 1
    ):
        mark("review")
        return
    if not all(
        (scan / file).is_file() and not (scan / file).is_symlink()
        for file in ("room.json", "objects.json", "labels.json")
    ):
        return
    if base.is_symlink() or (base / scan.name).is_symlink():
        return
    try:
        rc.walk_reference(scan, base)
    except rc.WalkError as error:
        mark("review")
        print(error, file=sys.stderr)
        return
    if state.get("state") == "sync":
        stamp = state["stamp"]
        if not STAMP.fullmatch(stamp):
            return
    else:
        local = fetch(root, flat, scan.name)
        if local is None:
            mark("waiting")
            return
        if rc.verify_room(local)["frame_count"] != request.get("photos"):
            mark("review")
            return
        attempts = state.get("attempts", 0)
        mark("working", attempts=attempts)
        try:
            result = rc.refresh(
                root, flat, lambda *_args, **_kwargs: None, requested=scan.name
            )
        except rc.BusyError:
            mark("waiting")
            return
        except rc.WalkError as error:
            mark("review")
            print(error, file=sys.stderr)
            return
        except rc.CaptureError as error:
            mark("retry" if attempts < 2 else "review", attempts=attempts + 1)
            print(error, file=sys.stderr)
            return
        stamp = result.get("stamp") or result["unchanged"]
    merged = base / stamp
    record = rc.read_json(merged / "merge.json")
    if (
        not record["unique_frames"].get(scan.name)
        or record["combined_inputs"][scan.name].get("walk")
        != rc.digest(scan / "walk-request.json")
        or not rc.splat_manifest(merged)
    ):
        mark("review")
        return
    mark("sync", stamp=stamp)
    try:
        guide.make(merged, scan.parent)
    except (rc.CaptureError, OSError) as error:
        print(error, file=sys.stderr)
    sync(flat, stamp)
    mark("synced", stamp=stamp)


def main():
    vault = Path(os.environ["SJEL_VAULT"]).expanduser()
    if not any(pending(vault)):
        return
    import room_capture as rc

    rc.take_build_slot(__file__)
    for number in rc.STOP_SIGNALS:
        signal.signal(number, rc.stop)
    for scan, state in pending(vault):
        try:
            process(rc.captures_root(), scan, state)
        except (
            rc.CaptureError,
            OSError,
            KeyError,
            TypeError,
            ValueError,
            subprocess.SubprocessError,
        ) as error:
            print(error, file=sys.stderr)


if __name__ == "__main__":
    main()
