"""Resolve live HomeKit names to the model IDs used by Control Home.

The Home app's keyed plist layout is undocumented. Prior art:
https://docs.rs/cider-cli/latest/src/cider/sources/home.rs.html
Read the cache as data, never unarchive app classes or modify the cache.
"""

import json
from pathlib import Path
import plistlib
import subprocess
import sys
from uuid import UUID


CACHE = (
    Path.home()
    / "Library/Containers/com.apple.Home/Data/Library/Caches"
    / "com.apple.HomeKit/com.apple.Home/com.apple.HomeKit.configurations"
)


def unpack(data):
    archive = plistlib.loads(data)
    objects = archive["$objects"]

    def resolve(value):
        if isinstance(value, plistlib.UID):
            value = objects[value.data]
        if isinstance(value, dict):
            if "NS.keys" in value:
                keys = list(map(resolve, value["NS.keys"]))
                values = value["NS.objects"]
                if len(keys) != len(values):
                    raise ValueError("Invalid keyed dictionary")
                return dict(zip(keys, values))
            if "NS.objects" in value:
                return value["NS.objects"]
            if "NS.uuidbytes" in value:
                return UUID(bytes=value["NS.uuidbytes"])
            if "NS.string" in value:
                return resolve(value["NS.string"])
        return value

    return resolve, resolve(archive["$top"]["root"])


def exactly_one(rows, message):
    rows = list(rows)
    if len(rows) != 1:
        raise ValueError(message)
    return rows[0]


def model_ids(data, home_name, scene_name):
    outer, root = unpack(data)
    resolve, home_refs = unpack(outer(root["kHomeDataKey"]))
    home = exactly_one(
        (
            row
            for row in map(resolve, home_refs)
            if resolve(row.get("homeName")) == home_name
        ),
        "No unique matching Home in the Home app cache",
    )
    scenes = [
        row
        for key in ("actionSets", "builtinActionSets")
        for row in map(resolve, resolve(home.get(key, [])))
        if resolve(row.get("actionSetName")) == scene_name
    ]
    scene = exactly_one(scenes, "No unique matching scene in the Home app cache")
    return UUID(str(resolve(home["homeUUID"]))), UUID(
        str(resolve(scene["actionSetUUID"]))
    )


def live(*args):
    tool = Path(__file__).with_name("home")
    proc = subprocess.run([tool, *args], capture_output=True, check=False, timeout=25)
    if proc.returncode:
        raise ValueError("HomeKit could not resolve the requested Home and scene")
    return json.loads(proc.stdout)["result"]


def main():
    home_arg, scene_arg = (str(UUID(value)) for value in sys.argv[1:])
    home = exactly_one(
        (row for row in live("homes") if row["id"].lower() == home_arg),
        "No matching Home in HomeKit",
    )
    scene = live("scene", home_arg, scene_arg)
    cache = max(CACHE.glob("homeData.*.config"), key=lambda p: p.stat().st_mtime)
    ids = model_ids(cache.read_bytes(), home["name"], scene["name"])
    print(*(str(value).upper() for value in ids))


if __name__ == "__main__":
    try:
        main()
    except (
        ValueError,
        KeyError,
        IndexError,
        TypeError,
        OSError,
        subprocess.SubprocessError,
    ) as error:
        # Avoid dumping archive data or paths from the Home app's cache.
        print(
            f"Could not resolve Shortcuts scene IDs ({type(error).__name__}). "
            "Open Apple Home to refresh its cache and check the scene UUIDs.",
            file=sys.stderr,
        )
        sys.exit(1)
