#!/usr/bin/env python3
"""The device inventory used by deploy.sh and the Sjel Mac app."""

import json
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor


COREDEVICE_FILTER = "Fidelity = 'physical' AND (State BEGINSWITH[c] 'available' OR State BEGINSWITH[c] 'connected')"

BUNDLE_ID = "io.github.larsboes.sjel"


def has_sjel(udid):
    """True when Sjel is installed on the device. False also when the device does not answer."""
    try:
        result = subprocess.run(
            [
                "/usr/bin/xcrun",
                "devicectl",
                "device",
                "info",
                "apps",
                "--device",
                udid,
                "--bundle-id",
                BUNDLE_ID,
                "--quiet",
                "--timeout",
                "8",
                "--json-output",
                "-",
            ],
            capture_output=True,
            check=True,
            timeout=10,
        )
        return bool(json.loads(result.stdout)["result"]["apps"])
    except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError):
        return False


def choose_phone(phones):
    """The deploy target among the paired iPhones, as {"phone": …} or {"phoneProblem": text}."""
    if len(phones) < 2:
        return {"phone": phones[0]} if phones else {}
    with ThreadPoolExecutor() as pool:
        installed = list(pool.map(lambda phone: has_sjel(phone["udid"]), phones))
    matches = [phone for phone, found in zip(phones, installed) if found]
    if len(matches) == 1:
        return {"phone": matches[0]}
    listing = ", ".join(f"{phone['model']} ({phone['udid']})" for phone in phones)
    found = "More than one iPhone has Sjel" if matches else "No iPhone reported Sjel"
    return {
        "phoneProblem": f"{found}: {listing}. Unlock the right one and retry, or set IOS_UDID to it."
    }


def deploy_targets(response):
    devices = response["result"]["devices"]
    if response["info"]["outcome"] != "success" or not isinstance(devices, list):
        raise ValueError("CoreDevice did not return a device list")
    phones = []
    targets = {}
    for device in devices:
        properties = device.get("properties", {})
        hardware = properties.get("hardware") or device.get("hardwareProperties", {})
        state = properties.get("state") or device.get("deviceProperties", {})
        kind = {"iPhone": "phone", "appleWatch": "watch"}.get(
            hardware.get("deviceType")
        )
        udid = hardware.get("udid")
        if (
            kind
            and hardware.get("reality") == "physical"
            and isinstance(udid, str)
            and udid
        ):
            name = (
                state.get("name")
                or hardware.get("marketingName")
                or hardware["deviceType"]
            )
            if kind == "phone":
                model = hardware.get("marketingName") or name
                phones.append({"name": name, "udid": udid, "model": model})
            else:
                targets.setdefault(kind, {"name": name, "udid": udid})
    return choose_phone(phones) | targets


def discover():
    # Let CoreDevice decide reachability. A paired device can be available even if
    # there is no active tunnel. The process timeout also bounds stalls in xcrun.
    result = subprocess.run(
        [
            "/usr/bin/xcrun",
            "devicectl",
            "list",
            "devices",
            "--quiet",
            "--timeout",
            "8",
            "--filter",
            COREDEVICE_FILTER,
            "--json-output",
            "-",
        ],
        capture_output=True,
        check=True,
        timeout=10,
    )
    return deploy_targets(json.loads(result.stdout))


def main():
    try:
        print(json.dumps(discover()))
        return 0
    except subprocess.TimeoutExpired:
        print(
            "Device discovery timed out. Unlock your devices or connect the iPhone by cable.",
            file=sys.stderr,
        )
    except subprocess.CalledProcessError as error:
        detail = error.stderr.decode(errors="replace").strip() if error.stderr else ""
        if detail:
            print(detail, file=sys.stderr)
        print(
            "CoreDevice couldn’t list devices. Check Xcode and the device connection.",
            file=sys.stderr,
        )
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        print(
            "Couldn’t read the CoreDevice inventory. Check the selected Xcode installation.",
            file=sys.stderr,
        )
    return 1


if __name__ == "__main__":
    sys.exit(main())
