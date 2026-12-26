import contextlib
import io
import json
import subprocess
import unittest
from unittest.mock import patch

import device_discovery


def response(*devices):
    return {"info": {"outcome": "success"}, "result": {"devices": list(devices)}}


def device(kind, udid, name, reality="physical"):
    return {
        "properties": {
            "hardware": {"deviceType": kind, "udid": udid, "reality": reality},
            "state": {"name": name},
        }
    }


class DeviceDiscoveryTests(unittest.TestCase):
    def test_selects_physical_devices_using_type_not_display_name(self):
        inventory = response(
            device("iPhone", "sim", "iPhone 18 Pro", "simulated"),
            device("iPad", "tablet", "Not an iPhone"),
            device("iPhone", None, "No UDID"),
            device("iPhone", "phone", "Example phone"),
            device("appleWatch", "watch", "Wrist"),
        )
        self.assertEqual(
            device_discovery.deploy_targets(inventory),
            {
                "phone": {
                    "udid": "phone",
                    "name": "Example phone",
                    "model": "Example phone",
                },
                "watch": {"udid": "watch", "name": "Wrist"},
            },
        )

    def test_older_xcode_and_missing_watch(self):
        phone = {
            "hardwareProperties": {
                "deviceType": "iPhone",
                "reality": "physical",
                "udid": "phone",
            },
            "deviceProperties": {"name": "Phone"},
        }
        self.assertEqual(
            device_discovery.deploy_targets(response(phone)),
            {
                "phone": {"udid": "phone", "name": "Phone", "model": "Phone"},
            },
        )
        self.assertEqual(device_discovery.deploy_targets(response()), {})

    def test_with_two_iphones_takes_the_one_that_has_sjel(self):
        inventory = response(
            device("iPhone", "old", "Phone"),
            device("iPhone", "new", "Phone"),
            device("appleWatch", "watch", "Wrist"),
        )

        def targets(*with_sjel):
            with patch.object(
                device_discovery, "has_sjel", side_effect=lambda udid: udid in with_sjel
            ):
                return device_discovery.deploy_targets(inventory)

        self.assertEqual(targets("new")["phone"]["udid"], "new")
        for unclear in (targets(), targets("old", "new")):
            self.assertNotIn("phone", unclear)
            self.assertIn("IOS_UDID", unclear["phoneProblem"])
            self.assertEqual(unclear["watch"]["udid"], "watch")

    def test_an_unreachable_iphone_does_not_count_as_having_sjel(self):
        error = subprocess.CalledProcessError(1, "xcrun")
        with patch.object(device_discovery.subprocess, "run", side_effect=error):
            self.assertFalse(device_discovery.has_sjel("off"))

    def test_uses_coredevice_filter_and_bounds_discovery(self):
        with patch.object(device_discovery.subprocess, "run") as run:
            run.return_value.stdout = json.dumps(response()).encode()
            self.assertEqual(device_discovery.discover(), {})
            args = run.call_args.args[0]
            self.assertEqual(
                args[args.index("--filter") + 1], device_discovery.COREDEVICE_FILTER
            )
            self.assertEqual(args[args.index("--json-output") + 1], "-")
            self.assertLess(
                int(args[args.index("--timeout") + 1]), run.call_args.kwargs["timeout"]
            )

    def test_timeout_is_not_reported_as_no_devices(self):
        stderr, stdout = io.StringIO(), io.StringIO()
        with patch.object(
            device_discovery.subprocess,
            "run",
            side_effect=subprocess.TimeoutExpired("xcrun", 10),
        ):
            with contextlib.redirect_stderr(stderr), contextlib.redirect_stdout(stdout):
                self.assertEqual(device_discovery.main(), 1)
        self.assertIn("timed out", stderr.getvalue())
        self.assertEqual(stdout.getvalue(), "")
