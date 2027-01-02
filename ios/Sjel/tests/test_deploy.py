"""deploy.py decisions with xcodebuild, discovery and devicectl replaced."""

import base64
import contextlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import deploy

PHONE, WATCH = "PHONE-UDID", "WATCH-UDID"
LOCKED = "ERROR: The device is still locked."
DROPPED = "ERROR: The tunnel was interrupted. (com.apple.dt.CoreDeviceError error 4000 (0xFA0))"


class SimulatorSelectionTests(unittest.TestCase):
    def setUp(self):
        newest = "com.apple.CoreSimulator.SimRuntime.iOS-27-10"
        older = "com.apple.CoreSimulator.SimRuntime.iOS-27-9"
        model = deploy.SIMULATOR_MODEL
        self.runtime = newest
        self.model = model
        phone = {
            "deviceTypeIdentifier": model,
            "state": "Shutdown",
            "isAvailable": True,
            "udid": "NEW",
        }
        self.phones = [
            dict(phone, deviceTypeIdentifier="SimDeviceType.iPad-Pro", udid="PAD"),
            dict(phone, isAvailable=False, udid="MISSING"),
        ]
        self.inventory = {
            "runtimes": [
                {
                    "identifier": newest,
                    "version": "27.10",
                    "isAvailable": True,
                    "supportedDeviceTypes": [
                        {"identifier": model, "productFamily": "iPhone", "name": "Demo"}
                    ],
                },
                {"identifier": older, "version": "27.9", "isAvailable": True},
                {
                    "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-28",
                    "version": "28",
                    "isAvailable": False,
                },
                {
                    "identifier": "com.apple.CoreSimulator.SimRuntime.tvOS-29",
                    "version": "29",
                    "isAvailable": True,
                },
            ],
            "devices": {
                newest: self.phones,
                older: [dict(phone, state="Booted", udid="OLD")],
            },
        }
        self.phone = phone

    def test_latest_available_ios_wins_over_a_running_older_phone(self):
        self.phones.extend([self.phone, dict(self.phone, state="Booted", udid="OPEN")])
        with patch.object(
            deploy.subprocess, "check_output", return_value=json.dumps(self.inventory)
        ) as call:
            self.assertEqual(deploy.select_simulator(), "OPEN")
            call.assert_called_once_with(["xcrun", "simctl", "list", "--json"])

    def test_create_only_when_the_latest_runtime_has_no_usable_iphone(self):
        with patch.object(
            deploy.subprocess,
            "check_output",
            side_effect=[json.dumps(self.inventory), "CREATED\n"],
        ) as call:
            self.assertEqual(deploy.select_simulator(), "CREATED")
            self.assertEqual(
                call.call_args.args[0],
                ["xcrun", "simctl", "create", "Sjel iPhone", self.model, self.runtime],
            )

    def test_a_newer_runtime_for_another_iphone_is_passed_over(self):
        duo = "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"
        folding = "com.apple.CoreSimulator.SimRuntime.iOS-27-11"
        self.phones.append(self.phone)
        self.inventory["devices"][folding] = [
            dict(self.phone, deviceTypeIdentifier=duo, state="Booted", udid="DUO")
        ]
        self.inventory["runtimes"].insert(
            0,
            {
                "identifier": folding,
                "version": "27.11",
                "isAvailable": True,
                "supportedDeviceTypes": [
                    {"identifier": duo, "productFamily": "iPhone", "name": "Duo"}
                ],
            },
        )
        with patch.object(
            deploy.subprocess, "check_output", return_value=json.dumps(self.inventory)
        ):
            self.assertEqual(deploy.select_simulator(), "NEW")

    def test_no_ios_runtime_explains_what_to_install(self):
        self.inventory["runtimes"] = self.inventory["runtimes"][2:]
        with (
            patch.object(
                deploy.subprocess,
                "check_output",
                return_value=json.dumps(self.inventory),
            ),
            self.assertRaisesRegex(deploy.DeployError, "Install an iOS"),
        ):
            deploy.select_simulator()


class DeployTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, self.root, True)
        self.app = self.root / "Build/Sjel.app"
        (self.app / "Watch/Sjel Watch.app").mkdir(parents=True)
        self.builds, self.installs = [], []
        self.install_results = []  # (status, output) per install call; success when empty
        self.devices = {"phone": {"udid": PHONE}, "watch": {"udid": WATCH}}
        self.night = None  # The iPhone's night marker JSON; None when no night runs.
        self.night_reads = []
        self.release = "v2026.01.02"

        def install(udid, app):
            self.installs.append((udid, app.name))
            return (
                self.install_results.pop(0)
                if self.install_results
                else (0, "App installed.\n")
            )

        for name, value in {
            "HERE": self.root,
            "select_simulator": lambda: "SIM",
            "simulator_is_on": lambda udid: False,
            "APPS_CONFIG": self.root / "apps.json",
            "WEB_URL": self.root / "web-url",
            "WATCH_RETRY_SECONDS": 0,
            "RECEIPT": self.root / ".build/last-iphone-app",
            "xcodegen": lambda: None,
            "release_tag": lambda: self.release,
            "xcodebuild": lambda args: self.builds.append(args) or 0,
            "built_app": lambda options: self.app,
            "discover": lambda: self.devices,
            "install": install,
            "read_night_marker": lambda udid: (
                self.night_reads.append(udid) or self.night
            ),
        }.items():
            patcher = patch.object(deploy, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        # cli() extends PATH and changes the working directory; restore both.
        environment = patch.dict(os.environ, SJEL_BUILD_STATE=str(self.root / "state"))
        environment.start()
        self.addCleanup(environment.stop)
        self.addCleanup(os.chdir, os.getcwd())

    def run_deploy(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                status = deploy.cli(list(argv))
            except SystemExit as exit:
                status = exit.code
        return status, out.getvalue(), err.getvalue()

    def test_usage(self):
        self.assertEqual(self.run_deploy("--bogus")[0], 2)
        self.assertEqual(self.run_deploy("--test", PHONE)[0], 2)
        self.assertEqual(self.run_deploy("--ui-test", "--link")[0], 2)

    def test_selected_unit_classes_are_checked_before_boot(self):
        names = ["ExploreTests", "InboxTriageTests"]
        (self.root / "tests").mkdir()
        for name in names:
            (self.root / "tests" / f"{name}.swift").write_text(
                f"final class {name}: XCTestCase {{}}"
            )
        with patch.object(deploy, "unit_tests", return_value=0) as run:
            self.assertEqual(self.run_deploy("--test", *names)[0], 0)
            self.assertEqual(self.run_deploy("--test", "MissingTests")[0], 2)
            self.assertEqual(self.run_deploy("--test", names[0], "--link")[0], 2)
            run.assert_called_once_with(names)

    def test_unit_filter_cannot_silently_run_nothing(self):
        with (
            patch.object(deploy, "xcodegen"),
            patch.object(deploy, "xcodebuild", return_value=0) as build,
            patch.object(deploy, "boot_simulator"),
            patch.object(deploy, "run_tests", return_value=0) as run,
            patch.object(deploy, "passed_flows", return_value=set()),
            contextlib.redirect_stderr(io.StringIO()),
        ):
            self.assertEqual(deploy.unit_tests(["ExploreTests"]), 1)
            self.assertEqual(build.call_args.args[0][-1], "build-for-testing")
            self.assertIn("platform=iOS Simulator,id=SIM", build.call_args.args[0])
            self.assertIn("platform=iOS Simulator,id=SIM", run.call_args.args[1])
            self.assertEqual(run.call_args.args[2], "test-without-building")
            self.assertEqual(run.call_args.args[3], build.call_args.args[1])
            self.assertEqual(Path(run.call_args.args[3][0]).name, "build-slot")
            self.assertIn("-only-testing:SjelTests/ExploreTests", run.call_args.args[1])
            self.assertEqual(deploy.unit_tests([]), 0)
            self.assertIn("-only-testing:SjelTests", run.call_args.args[1])

    def test_boot_waits_for_readiness_without_changing_simulator_priority(self):
        for status in (0, 1):
            with (
                self.subTest(status=status),
                patch.object(deploy.subprocess, "run") as run,
            ):
                run.side_effect = [
                    subprocess.CompletedProcess([], code) for code in (status, 0)
                ]
                with (
                    patch.object(deploy, "shutdown_simulator") as shutdown,
                    deploy.simulator_session() as udid,
                ):
                    deploy.boot_simulator(udid)
                self.assertEqual(shutdown.call_count, int(status == 0))
                self.assertEqual(
                    [call.args[0] for call in run.call_args_list],
                    [
                        ["xcrun", "simctl", action, "SIM"]
                        for action in ("boot", "bootstatus")
                    ],
                )
                self.assertEqual(run.call_args.kwargs["timeout"], deploy.TEST_SECONDS)

    def test_last_session_closes_the_phone_even_if_the_starter_left_first(self):
        with (
            patch.object(deploy.subprocess, "run") as run,
            patch.object(deploy, "shutdown_simulator") as shutdown,
            contextlib.ExitStack() as second,
        ):
            run.return_value = subprocess.CompletedProcess([], 0)
            with deploy.simulator_session() as udid:
                deploy.boot_simulator(udid)
                second.enter_context(deploy.simulator_session())
            shutdown.assert_not_called()
        shutdown.assert_called_once_with("SIM")

    def test_cancelled_session_releases_its_phone(self):
        with (
            patch.object(deploy.subprocess, "run") as run,
            patch.object(deploy, "shutdown_simulator") as shutdown,
            self.assertRaises(SystemExit),
            deploy.simulator_session() as udid,
        ):
            run.return_value = subprocess.CompletedProcess([], 0)
            deploy.boot_simulator(udid)
            deploy.stop_tests(15, None)
        shutdown.assert_called_once_with("SIM")

    def test_a_running_simulator_stays_on_although_its_boot_reports_success(self):
        with (
            patch.object(deploy, "simulator_is_on", return_value=True),
            patch.object(deploy.subprocess, "run") as run,
            patch.object(deploy, "shutdown_simulator") as shutdown,
            deploy.simulator_session() as udid,
        ):
            run.return_value = subprocess.CompletedProcess([], 0)
            deploy.boot_simulator(udid)
        shutdown.assert_not_called()

    def test_stale_ownership_does_not_close_a_manual_boot(self):
        state = deploy.build_state() / "simulators"
        state.mkdir(parents=True)
        (state / "SIM.owned").touch()
        with (
            patch.object(deploy.subprocess, "run") as run,
            patch.object(deploy, "shutdown_simulator") as shutdown,
            deploy.simulator_session() as udid,
        ):
            run.side_effect = [subprocess.CompletedProcess([], code) for code in (1, 0)]
            deploy.boot_simulator(udid)
        shutdown.assert_not_called()

    def test_failed_or_stalled_start_only_closes_the_simulator_we_booted(self):
        for status in (0, 1):
            for failure in (
                subprocess.CompletedProcess([], 1),
                subprocess.TimeoutExpired("bootstatus", deploy.TEST_SECONDS),
            ):
                with (
                    self.subTest(status=status, failure=failure),
                    patch.object(deploy.subprocess, "run") as run,
                    patch.object(deploy, "shutdown_simulator") as shutdown,
                ):
                    run.side_effect = [subprocess.CompletedProcess([], status), failure]
                    with (
                        self.assertRaisesRegex(deploy.DeployError, "Simulator startup"),
                        deploy.simulator_session() as udid,
                    ):
                        deploy.boot_simulator(udid)
                    self.assertEqual(shutdown.call_count, int(status == 0))

    def test_unit_build_failure_never_boots_and_only_our_simulator_stops(self):
        with (
            patch.object(deploy, "xcodegen"),
            patch.object(deploy, "xcodebuild", side_effect=[65, 0, 0]),
            patch.object(deploy, "run_tests", return_value=1),
            patch.object(deploy.subprocess, "run") as call,
        ):
            call.side_effect = [
                subprocess.CompletedProcess([], code) for code in (1, 0, 0, 0, 0)
            ]
            self.assertEqual(deploy.unit_tests([]), 65)
            call.assert_not_called()
            self.assertEqual(deploy.unit_tests([]), 1)
            self.assertEqual(call.call_count, 2)
            self.assertEqual(deploy.unit_tests([]), 1)
            self.assertEqual(call.call_count, 5)
            self.assertEqual(
                call.call_args.args[0], ["xcrun", "simctl", "shutdown", "SIM"]
            )

    def test_one_ui_test_by_name(self):
        name = "testAppHandlesLinksWhileASheetIsOpen"
        request = deploy.parse(["--ui-test", name])
        self.assertEqual(request.ui_tests, [f"SjelUITests/SjelIOSUITests/{name}"])
        self.assertEqual(request.phone, os.environ.get("IOS_UDID", ""))
        # A wrong name would run no test and pass.
        self.assertIn("No UI test", self.run_deploy("--ui-test", "testMissing")[0])

    def test_a_change_selects_the_flows_of_its_page(self):
        def flows(*names):
            return set(deploy.flows_for(list(names)))

        sources, kit = "ios/Sjel/Sources", "sjel-kit/Sources/SjelKit"
        self.assertEqual(flows(f"{sources}/Bike/New.swift", "a.md"), set(deploy.BIKE))
        self.assertEqual(
            flows(f"{sources}/Bike/New.swift", f"{sources}/Reflect/New.swift"),
            {*deploy.BIKE, *deploy.REFLECT},
        )
        self.assertEqual(flows("ios/Sjel/tests/TripLegTests.swift"), set())
        # A page also has code in the shared package, and the longest match counts.
        self.assertEqual(flows(f"{kit}/HomelabMapView.swift"), set(deploy.HOMELAB))
        self.assertEqual(flows(f"{kit}/HomelabTrip.swift"), set(deploy.TRAVEL))
        for shared in (
            f"{sources}/App/AppShell.swift",
            f"{sources}/Vault/Vault.swift",
            f"{sources}/New/Page.swift",
            f"{kit}/SjelComponents.swift",
            "ios/Sjel/project.yml",
        ):
            self.assertEqual(flows(shared), set(deploy.SHORT), shared)
            both = flows(shared, f"{sources}/Bike/New.swift")
            self.assertEqual(both, {*deploy.SHORT, *deploy.BIKE})
        self.assertIsNone(deploy.flows_for(None))

    def test_a_changed_flow_runs_and_a_changed_helper_runs_what_can_use_it(self):
        old = "class A {\n    func testA() {\n        a()\n    }\n\n    private func open() {\n    }\n\n    func testB() {\n    }\n}\n"
        file = "ios/Sjel/UITests/SomeUITests.swift"
        (self.root / file).parent.mkdir(parents=True)

        def git(command, **_):
            text = old if "show" in command else "base\n"
            return subprocess.CompletedProcess(command, 0, stdout=text)

        for new, expected in (
            (old, []),
            (old.replace("a()", "b()"), ["testA"]),
            (old.replace("open() {", "open() { b()"), ["testA", "testB"]),
            (old.replace("private func open() {", "func open() { b()"), None),
            (
                old.replace("a()", "func b() {}\n        func c() {}"),
                ["testA", "testB"],
            ),
            (old.replace("class A {", "class A {\n    let a = 1"), None),
        ):
            (self.root / file).write_text(new)
            with (
                patch.object(deploy, "HERE", self.root / "ios/Sjel"),
                patch.object(deploy.subprocess, "run", git),
            ):
                self.assertEqual(deploy.flows_for([file]), expected)

    def test_every_flow_has_its_places(self):
        written = {name.split("/")[-1] for name in deploy.all_ui_tests()}
        self.assertEqual(
            {name for names in deploy.FLOWS.values() for name in names}, written
        )
        self.assertLess(set(deploy.SHORT), written)
        top = deploy.UI_TESTS.parents[2]
        for place in deploy.FLOWS:
            folder, _, start = place.rpartition("/")
            self.assertTrue(list((top / folder).glob(f"{start}*")), place)

    def test_changed_runs_only_these_flows(self):
        runs = []
        tests = patch.object(
            deploy, "ui_flows", lambda *given, stop: runs.append((*given, stop)) or 0
        )
        short = [deploy.ui_test_id(name) for name in sorted(deploy.SHORT)]
        for changed, expected in (
            (["ios/Sjel/tests/TripLegTests.swift"], []),
            (["ios/Sjel/project.yml"], [(short, False, True)]),
            (None, [([], False, True)]),
        ):
            runs.clear()
            files = patch.object(deploy, "changed_app_files", lambda _, c=changed: c)
            with tests, files:
                self.assertEqual(self.run_deploy("--ui-test", "--changed")[0], 0)
            self.assertEqual(runs, expected)
        runs.clear()
        with tests:
            self.run_deploy("--ui-test")
            self.run_deploy("--ui-test", "--again")
            self.run_deploy("--ui-test", "testAFullDayOpensEachList")
        self.assertEqual(
            [run[1:] for run in runs], [(False, False), (True, False), (True, False)]
        )
        self.assertEqual(self.run_deploy("--changed")[0], 2)
        self.assertEqual(self.run_deploy("--since-release")[0], 2)
        both = ("--ui-test", "--changed", "--since-release")
        self.assertEqual(self.run_deploy(*both)[0], 2)
        self.assertEqual(self.run_deploy("--test", "--changed")[0], 2)
        self.assertEqual(self.run_deploy("--again")[0], 2)

    def test_a_release_runs_what_changed_since_the_last_one_and_what_failed(self):
        runs, asked = [], []

        def files(base):
            asked.append(base)
            return ["ios/Sjel/Sources/Bike/New.swift"]

        def release(tag, failed):
            runs.clear()
            with (
                patch.object(
                    deploy, "ui_flows", lambda only, *_, stop: runs.append(only) or 0
                ),
                patch.object(deploy, "changed_app_files", files),
                patch.object(deploy, "last_release", lambda: tag),
                patch.object(deploy, "read_failed", lambda: failed),
            ):
                self.assertEqual(self.run_deploy("--ui-test", "--since-release")[0], 0)
            return {name.split("/")[-1] for name in runs[0]}

        # A failed flow that no longer exists is no reason to stop.
        failed = {"testAFullDayOpensEachList", "testGone"}
        expected = {*deploy.BIKE, "testAFullDayOpensEachList"}
        self.assertEqual(release("v2026.1.1", failed), expected)
        self.assertEqual(asked, ["v2026.1.1"])
        # Without an earlier release every flow runs.
        self.assertEqual(release(None, failed), set())
        self.assertEqual(runs, [[]])

    def flows(self, *given, statuses=(), passed=(), mark="app-1-"):
        """Runs `ui_flows` without Xcode. Returns its status and each command with its flows."""
        runs, results = [], iter(statuses)

        def xcodebuild(args, before=None):
            self.assertIn("platform=iOS Simulator,id=SIM", args)
            names = [a.split("/")[-1] for a in args if "-only-testing" in a]
            runs.append((args[-1], Path(before[0]).name, names))
            return next(results, 0)

        with (
            patch.object(deploy, "xcodebuild", xcodebuild),
            patch.object(deploy, "xcodegen"),
            patch.object(deploy.subprocess, "run") as simctl,
            patch.object(deploy, "passed_flows", lambda _: set(passed)),
            patch.object(
                deploy, "flow_mark", lambda f: self.root / f"passed/{mark}{f}"
            ),
            patch.object(deploy, "HERE", self.root),
            patch.dict(os.environ, SJEL_BUILD_STATE=str(self.root / "state")),
            contextlib.redirect_stderr(io.StringIO()),
        ):
            simctl.return_value = subprocess.CompletedProcess([], 0)
            status = deploy.ui_flows(*given)
            actions = [call.args[0][2] for call in simctl.call_args_list]
            expected = ["boot", "bootstatus", "shutdown"] if len(runs) > 1 else []
            self.assertEqual(actions, expected)
            return status, runs

    def test_the_flows_build_once_and_run_in_groups_in_the_build_slot(self):
        # A failure in the first group does not stop the others, and the run still fails.
        status, runs = self.flows([], statuses=(0, 65))
        self.assertEqual(status, 65)
        self.assertEqual(runs[0][0], "build-for-testing")
        self.assertEqual({run[0] for run in runs[1:]}, {"test-without-building"})
        self.assertEqual({run[1] for run in runs}, {"build-slot"})
        names = [name.split("/")[-1] for name in deploy.all_ui_tests()]
        self.assertLessEqual(max(len(run[2]) for run in runs), deploy.FLOW_GROUP)
        self.assertEqual([name for run in runs for name in run[2]], names)
        for name in deploy.all_ui_tests():
            self.assertEqual(deploy.ui_test_id(name.split("/")[-1]), name)

    def test_a_failed_flow_goes_first_and_ends_a_run_for_a_change(self):
        names = [name.split("/")[-1] for name in deploy.all_ui_tests()]
        size, last = deploy.FLOW_GROUP, names[-1]
        # A complete run shows every failure. Only the last flow failed.
        groups = -(-len(names) // size)
        status, runs = self.flows([], statuses=[0] * groups + [65], passed=names[:-1])
        self.assertEqual((status, len(runs)), (65, groups + 1))
        # The next run for a change starts with it, and does not go on when it fails again.
        status, runs = self.flows([], True, True, statuses=(0, 65), passed=names[:-1])
        self.assertEqual((status, len(runs), runs[1][2][0]), (65, 2, last))
        # Once it has passed, the usual order is back.
        self.flows([], True, passed=names)
        self.assertEqual(self.flows([], True, passed=names)[1][1][2], names[:size])

    def test_a_flow_that_passed_runs_again_only_after_a_change(self):
        both = [
            deploy.ui_test_id(name)
            for name in (
                "testAFullDayOpensEachList",
                "testATaskIsFinishedOnTodayAndTakenBack",
            )
        ]
        # The second flow failed, so only the first one is remembered.
        self.assertEqual(
            self.flows(both, statuses=(0, 65), passed=["testAFullDayOpensEachList"])[0],
            65,
        )
        self.assertEqual(
            self.flows(both)[1][1][2], ["testATaskIsFinishedOnTodayAndTakenBack"]
        )
        done = ["testAFullDayOpensEachList", "testATaskIsFinishedOnTodayAndTakenBack"]
        self.assertEqual(self.flows(both, passed=done)[0], 0)
        self.assertEqual(self.flows(both), (0, []))
        self.assertEqual(self.flows(both, True)[1][1][2], done)
        self.assertEqual(self.flows(both, mark="app-2-")[1][1][2], done)
        old = time.time() - deploy.PASSED_SECONDS - 60
        for file in (self.root / "passed").iterdir():
            os.utime(file, (old, old))
        self.assertEqual(self.flows(both)[1][1][2], done)

    def test_only_a_release_reaches_a_device(self):
        self.release = None
        for arguments in ([], [PHONE], ["--link"]):
            status, _, err = self.run_deploy(*arguments)
            self.assertEqual(status, 1)
            self.assertIn("not a clean tagged release", err)
        self.assertEqual((self.builds, self.installs), ([], []))
        self.assertEqual(self.run_deploy("--build-only")[0], 0)
        self.assertEqual(self.run_deploy("--unreleased")[0], 0)
        self.assertEqual(len(self.installs), 2)

    def test_private_config_reaches_the_build_only(self):
        setting = "SJEL_CONFIG="
        status, _, err = self.run_deploy("--build-only")
        self.assertEqual(status, 0)
        self.assertIn(f"No {deploy.APPS_CONFIG}", err)
        self.assertFalse(any(option.startswith(setting) for option in self.builds[0]))

        example = Path(deploy.__file__).with_name("apps.example.json").read_bytes()
        deploy.APPS_CONFIG.write_bytes(example)
        self.assertEqual(self.run_deploy("--build-only")[0], 0)
        (value,) = [o for o in self.builds[1] if o.startswith(setting)]
        self.assertEqual(base64.b64decode(value.removeprefix(setting)), example)

        deploy.APPS_CONFIG.write_text("[")
        status, _, err = self.run_deploy("--build-only")
        self.assertEqual(status, 1)
        self.assertIn(f"Cannot read {deploy.APPS_CONFIG}", err)
        self.assertEqual(len(self.builds), 2)

    def test_the_address_of_the_web_app_reaches_the_build_only(self):
        status, _, err = self.run_deploy("--build-only")
        self.assertEqual(status, 0)
        self.assertIn(f"No {deploy.WEB_URL}", err)
        deploy.WEB_URL.write_text("https://sjel.example:8443\n")
        self.assertEqual(self.run_deploy("--build-only")[0], 0)
        self.assertIn("SJEL_WEB_URL=https://sjel.example:8443", self.builds[1])
        self.assertIn("SJEL_WEB_HOST=sjel.example", self.builds[1])
        deploy.WEB_URL.write_text("nonsense")
        self.assertEqual(self.run_deploy("--build-only")[0], 1)
        self.assertEqual(len(self.builds), 2)

    def test_no_reachable_iphone(self):
        self.devices = {}
        status, _, err = self.run_deploy()
        self.assertEqual(status, 1)
        self.assertIn("error: No reachable iPhone.", err)
        self.assertEqual(self.builds, [])

    def test_iphone_only_when_watch_unreachable(self):
        self.devices = {"phone": {"udid": PHONE}}
        status, out, _ = self.run_deploy()
        self.assertEqual(status, 0)
        self.assertEqual(
            out.splitlines()[-1],
            "Installed on iPhone. Apple Watch not reachable, skipped.",
        )
        self.assertIn(f"id={PHONE}", self.builds[0])
        # Debug would run the audio engine unoptimized all night.
        configuration = self.builds[0].index("-configuration") + 1
        self.assertEqual(self.builds[0][configuration], "Release")
        self.assertEqual(self.installs, [(PHONE, "Sjel.app")])
        self.assertEqual(deploy.RECEIPT.read_text(), f"{self.app}\n")

    def test_explicit_udid_skips_discovery_for_the_phone(self):
        self.devices = {"watch": {"udid": WATCH}}
        status, out, _ = self.run_deploy("CABLE-UDID")
        self.assertEqual(status, 0)
        self.assertEqual(
            self.installs, [("CABLE-UDID", "Sjel.app"), (WATCH, "Sjel Watch.app")]
        )
        self.assertEqual(out.splitlines()[-1], "Installed on iPhone and Apple Watch.")

    def test_locked_watch_names_the_retry(self):
        self.install_results = [(0, ""), (1, LOCKED)]
        status, _, err = self.run_deploy()
        self.assertEqual(status, 1)
        self.assertEqual(
            err.splitlines()[-1],
            "error: Apple Watch is locked. Unlock it, then use Retry Watch (deploy.sh --watch-only).",
        )

    def test_dropped_watch_connection_is_retried(self):
        self.install_results = [(0, ""), (1, DROPPED), (0, "")]
        status, out, _ = self.run_deploy()
        self.assertEqual(status, 0)
        self.assertEqual(out.splitlines()[-1], "Installed on iPhone and Apple Watch.")

        self.installs.clear()
        self.install_results = [(0, "")] + [(1, DROPPED)] * deploy.WATCH_ATTEMPTS
        status, _, err = self.run_deploy()
        self.assertEqual(status, 1)
        self.assertEqual(len(self.installs), 1 + deploy.WATCH_ATTEMPTS)
        self.assertIn("error: This Mac did not reach the Apple Watch in time.", err)

    def test_unclear_iphone_stops_before_the_build(self):
        self.devices = {"phoneProblem": "No iPhone reported Sjel.", "watch": {}}
        status, _, err = self.run_deploy()
        self.assertEqual(status, 1)
        self.assertIn("error: No iPhone reported Sjel.", err)
        self.assertEqual((self.builds, self.installs), ([], []))

    def test_unregistered_watch_registers_then_retries(self):
        self.install_results = [
            (0, ""),
            (1, f"failed {deploy.UNREGISTERED_DEVICE}"),
            (0, ""),
        ]
        status, out, _ = self.run_deploy()
        self.assertEqual(status, 0)
        self.assertIn("SjelWatch", self.builds[1])
        self.assertEqual(self.builds[2], self.builds[0])
        self.assertEqual(out.splitlines()[-1], "Installed on iPhone and Apple Watch.")

    def test_watch_only_uses_last_build_and_does_not_register(self):
        deploy.RECEIPT.parent.mkdir(parents=True)
        deploy.RECEIPT.write_text(f"{self.app}\n")
        self.install_results = [(1, deploy.UNREGISTERED_DEVICE)]
        status, _, err = self.run_deploy("--watch-only")
        self.assertEqual(status, 1)
        self.assertIn("This Watch is not registered for signing yet.", err)
        self.assertEqual(self.builds, [])

    def test_watch_only_needs_an_earlier_iphone_build(self):
        status, _, err = self.run_deploy("--watch-only")
        self.assertEqual(status, 1)
        self.assertIn("error: No iPhone build to take the Watch app from.", err)

    def night_json(self, seconds_from_now: float) -> str:
        ends = datetime.fromtimestamp(
            time.time() + seconds_from_now, timezone.utc
        ).strftime("%Y-%m-%dT%H:%M:%SZ")
        return f'{{"kind": "overnight", "phase": "asleep", "device": "iPhone", "endsBy": "{ends}"}}'

    def test_refuses_to_install_during_a_night(self):
        self.night = self.night_json(3600)
        status, _, err = self.run_deploy()
        self.assertEqual(status, 1)
        self.assertIn("Install refused", err)
        self.assertEqual((self.builds, self.installs), ([], []))
        self.assertEqual(self.night_reads, [PHONE])

        deploy.RECEIPT.parent.mkdir(parents=True)
        deploy.RECEIPT.write_text(f"{self.app}\n")
        status, _, err = self.run_deploy("--watch-only")
        self.assertEqual(status, 1)
        self.assertIn("Install refused", err)
        self.assertEqual(self.installs, [])

        status, out, err = self.run_deploy("--allow-during-night")
        self.assertEqual(status, 0)
        self.assertIn("installing anyway", err)
        self.assertEqual(out.splitlines()[-1], "Installed on iPhone and Apple Watch.")

    def test_a_night_that_starts_during_the_build_stops_the_install(self):
        def build(args):
            self.builds.append(args)
            self.night = self.night_json(3600)
            return 0

        with patch.object(deploy, "xcodebuild", build):
            status, _, err = self.run_deploy()
        self.assertEqual(status, 1)
        self.assertIn("Install refused", err)
        self.assertEqual((len(self.builds), self.installs), (1, []))

    def test_stale_night_marker_does_not_block(self):
        self.night = self.night_json(-deploy.NIGHT_STALE_SECONDS - 60)
        self.assertEqual(self.run_deploy()[0], 0)
        self.assertIn("unreadable", deploy.night_marker_blocks("{", time.time()))

    def test_link_needs_no_device_and_signs_the_build(self):
        self.devices = {}
        for sent in (True, False):
            with patch.object(deploy.install_link, "offer", return_value=sent) as offer:
                status, _, err = self.run_deploy("--link")
            offer.assert_called_once_with(self.app)
            self.assertEqual(status, 0 if sent else 1)
        self.assertIn("error: The iPhone did not download the app.", err)
        self.assertNotIn("CODE_SIGNING_ALLOWED=NO", self.builds[0])
        self.assertEqual(self.installs, [])

    def test_build_only_prints_the_app_and_installs_nothing(self):
        status, out, _ = self.run_deploy("--build-only")
        self.assertEqual((status, out.strip()), (0, str(self.app)))
        self.assertIn("CODE_SIGNING_ALLOWED=NO", self.builds[0])
        self.assertEqual(self.installs, [])


if __name__ == "__main__":
    unittest.main()
