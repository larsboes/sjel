#!/usr/bin/env -S uv run --no-python-downloads --script
# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Build Sjel for iPhone and install it on the iPhone, and on the Apple Watch when it is reachable.

`deploy.sh` runs this file; Sjel for Mac calls `deploy.sh [--watch-only | IPHONE_UDID]` and reads
the last "Installed on" line, or the "error:" line, from the combined output.
"""

from __future__ import annotations

import base64
import fcntl
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path

import install_link

HERE = Path(__file__).resolve().parent
UI_TESTS = HERE / "UITests"
PROJECT = "Sjel"
# Debug compiles the audio engine without optimization, which costs about 23 times the CPU.
DEVICE_CONFIGURATION = "Release"
# The private values of both apps, see apps.example.json. The Mac app reads the file itself.
APPS_CONFIG = Path.home() / ".config/sjel/apps.json"
WEB_URL = Path.home() / ".config/sjel/web-url"
RECEIPT = HERE / ".build/last-iphone-app"
# A test that hangs fails after this time and does not block the other builds.
TEST_SECONDS = 300
SHELL = HERE.parent.parent / "shell"
# A group holds the build slot for about two minutes.
FLOW_GROUP = 5
# As in shell/affected.
PASSED_SECONDS = 24 * 3600
USAGE = "Usage: bash deploy.sh [--build-only | --link | --test [CLASS...] | --ui-test [--changed | --since-release | --again | TEST...] | --watch-only | IPHONE_UDID] [--allow-during-night] [--unreleased]"
# The UI flows by page. A new flow gets its places here. Every flow runs each night and before a release.
BIKE = (
    "testEverySjelLinkOpensItsPlace",
    "testTodayReachesSettingsInboxSoundAndBike",
)
CAPTURE = (
    "testTabNavigationAndVaultFixtureSections",
    "testSearchFindsAPageAndAnItem",
    "testEverySjelLinkOpensItsPlace",
    "testAppHandlesLinksWhileASheetIsOpen",
    "testLinkKeepsAnUnsavedNoteAndCancelDiscardsIt",
    "testVaultAndReflectPagesForReview",
    "testGearMovesAnItemToARoomAndUndoes",
    "testGearPacksAnItemAndMovesItToTheWishlist",
    "testMacOnlyLinkKeepsTheCurrentTab",
    "testCaptureMenuOpensEachForm",
    "testPhotosGoThroughTheTrayIntoTheVault",
    "testCaptureAtTheLargestTextSize",
    "testTodayReachesSettingsInboxSoundAndBike",
    "testTheCaptureNoteIsReadableButCannotBeMoved",
    "testAnInboxNoteIsDeletedRestoredAndFiled",
)
HOMELAB = (
    "testTabNavigationAndVaultFixtureSections",
    "testEverythingIsReachableAtAVeryLargeTextSize",
    "testProjectsAndSecurityShowWhatIsOpen",
    "testWithoutAConnectionTheCopyShowsItsAge",
    "testTheHomelabPagesFitTheLargestText",
    "testHomelabShowsTheMadeUpNodeOnly",
    "testToolsAndTheMapLeadToEachOther",
    "testTheMapOpensAsAWebPageAndLeadsBack",
    "testTheMapIsAListAtTheLargestText",
    "testGitHubShowsStarsAndFindsARepository",
)
REFLECT = (
    "testTabNavigationAndVaultFixtureSections",
    "testEverySjelLinkOpensItsPlace",
    "testAppHandlesLinksWhileASheetIsOpen",
    "testLinkKeepsAnUnsavedNoteAndCancelDiscardsIt",
    "testLinkKeepsTheCheckInChoices",
    "testEditAnExistingCheckIn",
    "testVaultAndReflectPagesForReview",
    "testCaptureMenuOpensEachForm",
    "testAMoodOnTodayStartsACheckIn",
)
SLEEP = (
    "testAnOwnSoundIsMixedSavedGivenASceneAndDeleted",
    "testLargeTextLibraryOpensNightPlanWithoutArmingIt",
    "testSoundSettingsAndAlarmDoNotStartPlaybackOrArmTimer",
    "testSyncShowsPeerPlayingOnThePlayer",
    "testEverySjelLinkOpensItsPlace",
    "testTodayReachesSettingsInboxSoundAndBike",
)
TRAVEL = (
    "testTabNavigationAndVaultFixtureSections",
    "testEverySjelLinkOpensItsPlace",
    "testSearchOpensTheSelectedTripAndPlace",
    "testTravelOpensTheNextTripWithItsStopsAndMap",
    "testExploreConnectsTripsPlacesAndFilms",
    "testExploreOpensTheSavedMapOffline",
    "testExploreReviewsAndUndoesFilmLinks",
    "testTravelShowsTheHomelabTripAlsoWithoutAConnection",
    "testAStopMovesToAnotherDayAndBack",
    "testATrackedTripSurvivesARelaunch",
    "testCaptureMenuOpensEachForm",
    "testTodayReachesSettingsInboxSoundAndBike",
    "testATravelDayShowsTheJourneyOnce",
    "testWithoutAnAnswerTheTripLeadsAndNothingReadsAsDone",
    "testEverythingIsReachableAtAVeryLargeTextSize",
)
SEARCH = (
    "testSearchOpensTheSelectedTripAndPlace",
    "testSearchFindsAPageAndAnItem",
    "testSearchOpensTheFlatAndBackLeadsThroughRooms",
)
VAULT = (
    "testSearchOpensTheFlatAndBackLeadsThroughRooms",
    "testTabNavigationAndVaultFixtureSections",
    "testEverySjelLinkOpensItsPlace",
    "testAppHandlesLinksWhileASheetIsOpen",
    "testVaultAndReflectPagesForReview",
    "testGearMovesAnItemToARoomAndUndoes",
    "testGearPacksAnItemAndMovesItToTheWishlist",
    "testMacOnlyLinkKeepsTheCurrentTab",
    "testCaptureMenuOpensEachForm",
    "testCaptureAtTheLargestTextSize",
)
TODAY = (
    "testSyncedShortNightShowsRecoveryOnToday",
    "testAFullDayOpensEachList",
    "testOneCardIsOpenAtATime",
    "testATaskIsFinishedOnTodayAndTakenBack",
    "testADecisionIsAnsweredAndTakenBack",
    "testALinkOpensTheListOfToday",
    "testAnOldAnswerShowsItsAge",
)
# They open every tab and the largest text. A change that belongs to no page, such as the shared look, runs only these.
SHORT = (
    "testTabNavigationAndVaultFixtureSections",
    "testEverySjelLinkOpensItsPlace",
    "testEverythingIsReachableAtAVeryLargeTextSize",
    "testAFullDayOpensEachList",
)
# Where the code of a page is, from the top of the repository. The longest match counts.
FLOWS = {
    "ios/Sjel/Sources/Bike/": BIKE,
    "ios/Sjel/Sources/Capture/": CAPTURE,
    "ios/Sjel/Sources/Homelab/": HOMELAB,
    "ios/Sjel/Sources/Reflect/": REFLECT,
    "ios/Sjel/Sources/Sleep/": SLEEP,
    "ios/Sjel/Sources/Transit/": TRAVEL,
    # The other files of this folder read and write the vault for the whole app.
    "ios/Sjel/Sources/Vault/VaultHomeView.swift": VAULT,
    "ios/Sjel/Sources/App/SearchTab.swift": SEARCH,
    "ios/Sjel/Sources/App/DecisionAnswers.swift": TODAY,
    "ios/Sjel/Sources/App/Today": TODAY,
    "sjel-kit/Sources/SjelKit/DecisionControl.swift": TODAY,
    "sjel-kit/Sources/SjelKit/Today": TODAY,
    "sjel-kit/Sources/SjelKit/Homelab": HOMELAB,
    "sjel-kit/Sources/SjelKit/HomelabTrip": TRAVEL,
    "sjel-kit/Sources/SjelKit/SampleTrip": TRAVEL,
    "sjel-kit/Sources/SjelKit/Trip": TRAVEL,
    "homelab/": HOMELAB,
    "rooms/": VAULT,
    "soundscape/": SLEEP,
    # No part of the app.
    "ios/Sjel/tests/": (),
    "homelab/Tests/": (),
    "rooms/Tests/": (),
    "sjel-kit/Tests/": (),
    "soundscape/Tests/": (),
}
APP_GROUP = "group.io.github.larsboes.sjel"
# Sjel writes this while a night or nap runs (soundscape NightMarker.containerPath). Installing stops it.
NIGHT_MARKER = "Library/night-active.json"
# NightMarker.staleAfter: a marker this long past its end no longer blocks.
NIGHT_STALE_SECONDS = 2 * 3600
MAIN = "origin/main"
# As in shell/release.
RELEASE_TAGS = "v20[0-9][0-9].*"
# devicectl reports a Watch the signing profile does not list yet with this code.
UNREGISTERED_DEVICE = "0xe8008012"
# devicectl's wording when the connection to a device drops. The next attempt often works.
DROPPED_CONNECTION = ("establish tunnel", "CoreDeviceError error 4000")
WATCH_ATTEMPTS = 3
WATCH_RETRY_SECONDS = 5


class DeployError(Exception):
    """A failure with a message for the user. `cli` prints it and exits 1."""


def eprint(*parts: object) -> None:
    print(*parts, file=sys.stderr, flush=True)


# --- External steps. The tests replace these. --------------------------------------------


def release_tag() -> str | None:
    """The release tag of this checkout, or None when it has changes or its commit has no tag."""

    def git(*args: str) -> str | None:
        run = subprocess.run(
            ["git", "-C", str(HERE), *args], capture_output=True, text=True
        )
        return run.stdout.strip() if run.returncode == 0 else None

    if git("status", "--porcelain") != "":
        return None
    return git("describe", "--exact-match", "--tags", "--match", "v20[0-9][0-9].*")


def xcodegen() -> None:
    subprocess.run(["xcodegen", "generate"], check=True, stdout=sys.stderr)


def xcodebuild(args: list[str], before: list[str] | None = None) -> int:
    """Runs xcodebuild with its log on stderr. In a terminal, xcbeautify keeps only warnings, errors and
    failures. Sjel for Mac reads the raw log instead: it looks for "error:", which xcbeautify removes.
    `before` is a command that runs it, such as build-slot."""
    # Headless builds never serve the IDE index. Quiet builds also cap parallel compile jobs to reduce heat.
    extra = ["COMPILER_INDEX_STORE_ENABLE=NO"]
    if jobs := os.environ.get("SJEL_JOBS"):  # From build-slot.
        extra += ["-jobs", jobs]
    full = [*(before or []), "xcodebuild", *extra, *args]
    if not (sys.stderr.isatty() and shutil.which("xcbeautify")):
        return subprocess.run([*full, "-quiet"], stdout=sys.stderr).returncode
    build = subprocess.Popen(full, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    subprocess.run(
        ["xcbeautify", "--quiet", "--disable-logging"],
        stdin=build.stdout,
        stdout=sys.stderr,
    )
    build.stdout.close()
    return build.wait()


def select_simulator() -> str:
    """Choose one iPhone on the newest usable iOS runtime, even across a runtime upgrade."""
    inventory = json.loads(
        subprocess.check_output(["xcrun", "simctl", "list", "--json"])
    )
    runtime = max(
        (
            item
            for item in inventory["runtimes"]
            if item["isAvailable"] and ".SimRuntime.iOS-" in item["identifier"]
        ),
        key=lambda item: tuple(map(int, item["version"].split("."))),
        default=None,
    )
    if runtime is None:
        raise DeployError("Install an iOS simulator runtime in Xcode Settings.")
    identifier = runtime["identifier"]
    models = [
        item
        for item in runtime.get("supportedDeviceTypes", [])
        if item.get("productFamily") == "iPhone"
    ]
    rank = {model["identifier"]: index for index, model in enumerate(models)}
    phones = [
        device
        for device in inventory["devices"].get(identifier, [])
        if device["isAvailable"]
        and (
            device["deviceTypeIdentifier"] in rank
            or ".iPhone-" in device["deviceTypeIdentifier"]
        )
    ]
    eprint(f"Using the iOS {runtime['version']} simulator.")
    if phones:
        # Keep the same destination across worktrees. Reuse an already running phone.
        chosen = min(
            phones,
            key=lambda d: (
                d["state"] != "Booted",
                rank.get(d["deviceTypeIdentifier"], len(rank)),
                d["udid"],
            ),
        )
        return chosen["udid"]
    if not models:
        raise DeployError(f"Create an iPhone simulator for iOS {runtime['version']}.")
    model = models[0]
    return subprocess.check_output(
        [
            "xcrun",
            "simctl",
            "create",
            f"Sjel {model['name']}",
            model["identifier"],
            identifier,
        ],
        text=True,
    ).strip()


def build_state() -> Path:
    return Path(
        os.environ.get("SJEL_BUILD_STATE") or Path.home() / ".local/state/sjel/build"
    )


@contextmanager
def simulator_lock() -> Iterator[Path]:
    """Serialize device changes across worktrees. Never wait for the build slot here."""
    root = build_state() / "simulators"
    root.mkdir(parents=True, exist_ok=True)
    with (root / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield root


def try_exclusive_lock(fd: int) -> bool:
    """Take the lock only if no other session holds a shared lock."""
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return False
    return True


@contextmanager
def simulator_session() -> Iterator[str]:
    """Keep the phone in use from destination selection through the last test group."""
    with simulator_lock() as root:
        udid = select_simulator()
        users = (root / f"{udid}.users").open("a")
        owned = root / f"{udid}.owned"
        # A previous process may have died before cleanup. Never inherit a stale claim.
        if try_exclusive_lock(users.fileno()):
            owned.unlink(missing_ok=True)
        fcntl.flock(users, fcntl.LOCK_SH)
    with users:
        try:
            yield udid
        finally:
            with simulator_lock():
                fcntl.flock(users, fcntl.LOCK_UN)
                if try_exclusive_lock(users.fileno()) and owned.exists():
                    shutdown_simulator(udid)
                    owned.unlink()


def shutdown_simulator(udid: str) -> None:
    result = subprocess.run(
        ["xcrun", "simctl", "shutdown", udid], capture_output=True, text=True
    )
    if result.returncode:
        eprint(f"Simulator shutdown failed: {result.stderr.strip()}")


def boot_simulator(udid: str) -> None:
    with simulator_lock() as root:
        boot = subprocess.run(["xcrun", "simctl", "boot", udid], capture_output=True)
        # A running simulator rejects a second boot. Never claim a manual boot.
        if boot.returncode == 0:
            (root / f"{udid}.owned").touch()
    try:
        ready = subprocess.run(
            ["xcrun", "simctl", "bootstatus", udid],
            capture_output=True,
            timeout=TEST_SECONDS,
        )
    except subprocess.TimeoutExpired:
        raise DeployError("Simulator startup timed out. Retry the test.") from None
    if ready.returncode:
        raise DeployError("Simulator startup failed. Check the simulator and retry.")


def built_app(options: list[str]) -> Path:
    """The app path Xcode reports for these build options."""
    listing = subprocess.run(
        ["xcodebuild", *options, "-showBuildSettings", "-json"],
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    matches = [
        row["buildSettings"]
        for row in json.loads(listing)
        if row.get("target") == PROJECT
    ]
    if len(matches) != 1:
        raise DeployError(
            "error: Xcode did not identify exactly one iPhone app target."
        )
    return Path(matches[0]["TARGET_BUILD_DIR"]) / matches[0]["FULL_PRODUCT_NAME"]


def discover() -> dict:
    """Reachable devices from `device_discovery.py`: {"phone": {"udid": …}, "watch": {…}}.
    With several iPhones and no clear target, "phoneProblem" replaces "phone"."""
    result = subprocess.run(
        [sys.executable, str(HERE / "device_discovery.py")],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise DeployError(
            f"error: {result.stderr.strip() or 'Device discovery failed.'}"
        )
    return json.loads(result.stdout)


def install(udid: str, app: Path) -> tuple[int, str]:
    """Installs an app with devicectl. Returns the exit status and the combined output."""
    result = subprocess.run(
        [
            "xcrun",
            "devicectl",
            "device",
            "install",
            "app",
            "--timeout",
            "60",
            "--device",
            udid,
            str(app),
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    return result.returncode, result.stdout


def read_night_marker(udid: str) -> str | None:
    """The iPhone's night marker JSON, or None when no night runs. Reads only; changes nothing."""
    with tempfile.TemporaryDirectory() as folder:
        target = Path(folder) / "night.json"
        result = subprocess.run(
            [
                "xcrun",
                "devicectl",
                "device",
                "copy",
                "from",
                "--device",
                udid,
                "--timeout",
                "30",
                "--domain-type",
                "appGroupDataContainer",
                "--domain-identifier",
                APP_GROUP,
                "--source",
                NIGHT_MARKER,
                "--destination",
                str(target),
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )
        if target.is_file():
            return target.read_text()
        if "No such file" in result.stdout:
            return None
        raise DeployError(
            f"{result.stdout}\nerror: Could not check iPhone {udid} for a running Sjel night. "
            "Unlock it and retry. If Sjel runs on another iPhone, set IOS_UDID to that one "
            "(xcrun devicectl list devices). On a first install, pass --allow-during-night "
            "with the owner's approval."
        )


def night_marker_blocks(text: str | None, now: float) -> str | None:
    """The reason to refuse an install, or None. `text` is the marker JSON, None when absent."""
    if text is None:
        return None
    try:
        marker = json.loads(text)
        ends = datetime.fromisoformat(marker["endsBy"]).timestamp()
    except (ValueError, KeyError, TypeError):
        return "Sjel night marker is unreadable; treating it as an active night."
    if now >= ends + NIGHT_STALE_SECONDS:
        return None
    return (
        f"A Sjel {marker.get('kind', 'night')} is running on the {marker.get('device', 'iPhone')} "
        f"({marker.get('phase', '?')}, ends by {marker['endsBy']}). Installing would stop it."
    )


def check_released(request: Request) -> None:
    if not request.unreleased and release_tag() is None:
        raise DeployError(
            "error: Install refused: this checkout is not a clean tagged release. When the owner asks for a release, "
            "run shell/release. Pass --unreleased only with the owner's approval."
        )


def check_no_night(request: Request) -> None:
    reason = (
        night_marker_blocks(read_night_marker(request.phone), time.time())
        if request.phone
        else None
    )
    if reason and not request.allow_during_night:
        raise DeployError(
            f"error: {reason} Install refused. Pass --allow-during-night only with the owner's approval."
        )
    if reason:
        eprint(f"warning: {reason} --allow-during-night given; installing anyway.")


# --- Steps -------------------------------------------------------------------------------


def web_options() -> list[str]:
    """The build setting that puts the address in WEB_URL into the app's Info.plist. It never enters the project files."""
    try:
        address = WEB_URL.read_text().strip()
    except FileNotFoundError:
        eprint(f"No {WEB_URL}: Gear will be empty.")
        return []
    if not address.startswith(("https://", "http://")):
        raise DeployError(f"error: {WEB_URL} must hold the address of the web app.")
    return [f"SJEL_WEB_URL={address}"]


def config_options() -> list[str]:
    """The build setting that puts APPS_CONFIG into the app's Info.plist. It never enters the project files."""
    try:
        data = APPS_CONFIG.read_bytes()
    except FileNotFoundError:
        eprint(
            f"No {APPS_CONFIG}: Homelab and the places in Travel will not be set up. "
            "Copy ios/Sjel/apps.example.json there and edit it."
        )
        return []
    try:
        if not isinstance(json.loads(data), dict):
            raise ValueError("it must hold a JSON object")
    except ValueError as error:
        raise DeployError(f"error: Cannot read {APPS_CONFIG}: {error}") from error
    return [f"SJEL_CONFIG={base64.b64encode(data).decode()}"]


def run_tests(
    bundle: Path,
    args: list[str],
    action: str = "test",
    before: list[str] | None = None,
) -> int:
    """Runs a test action and prints the pass, fail and skip counts from its result bundle."""
    shutil.rmtree(bundle, ignore_errors=True)
    status = xcodebuild([*args, "-resultBundlePath", str(bundle), action], before)
    if bundle.is_dir():
        result = subprocess.run(
            [
                "xcrun",
                "xcresulttool",
                "get",
                "test-results",
                "summary",
                "--path",
                str(bundle),
            ],
            capture_output=True,
            text=True,
        )
        if result.returncode == 0:
            s = json.loads(result.stdout)
            eprint(
                f"{s['title']}: {s['result']}, {s['passedTests']} passed, {s['failedTests']} failed, "
                f"{s['skippedTests']} skipped of {s['totalTestCount']}"
            )
            for failure in s.get("testFailures", []):
                eprint(
                    f"  FAILED {failure.get('testName')}: {failure.get('failureText')}"
                )
    return status


def test_options(udid: str) -> list[str]:
    return [
        "-project",
        f"{PROJECT}.xcodeproj",
        "-scheme",
        PROJECT,
        "-configuration",
        "Debug",
        "-destination",
        f"platform=iOS Simulator,id={udid}",
        "-derivedDataPath",
        str(HERE / ".build/SimDD"),
    ]


def test_selection(names: list[str]) -> list[str]:
    return [
        "-test-timeouts-enabled",
        "YES",
        "-default-test-execution-time-allowance",
        str(TEST_SECONDS),
        "-maximum-test-execution-time-allowance",
        str(TEST_SECONDS),
        *(f"-only-testing:{name}" for name in names),
    ]


def unit_tests(classes: list[str]) -> int:
    xcodegen()
    slot = [str(SHELL / "build-slot")]
    names = [f"SjelTests/{name}" for name in classes] or ["SjelTests"]
    bundle = HERE / ".build/SjelTests.xcresult"
    with simulator_session() as udid:
        options = test_options(udid)
        if status := xcodebuild(
            [*options, "-only-testing:SjelTests", "build-for-testing"], slot
        ):
            return status
        boot_simulator(udid)
        status = run_tests(
            bundle,
            [*options, "-parallel-testing-enabled", "NO", *test_selection(names)],
            "test-without-building",
            slot,
        )
    if not status and classes and not passed_flows(bundle):
        eprint("No selected unit test passed. Check the class names and test target.")
        return 1
    return status


def flow_mark(flow: str) -> Path | None:
    """The file that remembers a pass of this flow with the present content of the app, for a day and in every worktree."""
    run = subprocess.run(
        [str(SHELL / "affected"), "--mark", "ios/flows"], capture_output=True, text=True
    )
    name = flow.split("/")[-1]
    return Path(f"{run.stdout.strip()}-{name}") if run.returncode == 0 else None


def passed_flows(bundle: Path) -> set[str]:
    run = subprocess.run(
        [
            "xcrun",
            "xcresulttool",
            "get",
            "test-results",
            "tests",
            "--path",
            str(bundle),
        ],
        capture_output=True,
        text=True,
    )
    found: set[str] = set()

    def look(node: dict) -> None:
        if node.get("nodeType") == "Test Case" and node.get("result") == "Passed":
            found.add(node["name"].removesuffix("()"))
        for child in node.get("children", []):
            look(child)

    if run.returncode == 0:
        for node in json.loads(run.stdout).get("testNodes", []):
            look(node)
    return found


def failed_flows() -> Path:
    """Holds the flows that failed in the last run of each, in any worktree."""
    return build_state() / "failed-flows.json"


def read_failed() -> set[str]:
    try:
        return set(json.loads(failed_flows().read_text()))
    except (OSError, ValueError, TypeError):
        return set()


def ui_flows(only: list[str], again: bool = False, stop: bool = False) -> int:
    """Builds once, then runs the flows in groups. Each step waits in the build slot, so other builds go in between.
    A flow that passed with the same content does not run again, so an ended run continues where it stopped.
    Flows that failed last time go first. With `stop`, a failed group ends the run: a fix changes the app, so the passes of the others would not count."""
    flows = only or all_ui_tests()
    if mark := None if again else flow_mark(""):
        recent = time.time() - PASSED_SECONDS
        done = {
            flow
            for flow in flows
            if (file := mark.with_name(mark.name + flow.split("/")[-1])).is_file()
            and file.stat().st_mtime > recent
        }
        if done:
            eprint(
                f"{len(done)} of {len(flows)} UI flows passed with the same files. --again repeats them."
            )
        flows = [flow for flow in flows if flow not in done]
    if not flows:
        return 0
    xcodegen()
    with simulator_session() as udid:
        return run_ui_groups(flows, stop, udid)


def run_ui_groups(flows: list[str], stop: bool, udid: str) -> int:
    slot = [str(SHELL / "build-slot")]
    options = test_options(udid)
    status = xcodebuild([*options, "build-for-testing"], slot)
    if status != 0:
        return status
    boot_simulator(udid)
    known = read_failed()
    flows.sort(key=lambda flow: flow.split("/")[-1] not in known)
    before = flow_mark("")
    for old in (HERE / ".build").glob("SjelUITests*.xcresult"):
        shutil.rmtree(old, ignore_errors=True)
    for start in range(0, len(flows), FLOW_GROUP):
        group = flows[start : start + FLOW_GROUP]
        eprint(f"UI flows {start + 1} to {start + len(group)} of {len(flows)}")
        bundle = HERE / f".build/SjelUITests-{start // FLOW_GROUP + 1}.xcresult"
        result = run_tests(
            bundle,
            [*options, "-parallel-testing-enabled", "NO", *test_selection(group)],
            "test-without-building",
            slot,
        )
        status = status or result
        passed = passed_flows(bundle)
        ran = {flow.split("/")[-1] for flow in group}
        failed_flows().parent.mkdir(parents=True, exist_ok=True)
        failed_flows().write_text(
            json.dumps(sorted(read_failed() - ran | (ran - passed)))
        )
        # A file that changed during the run was perhaps not tested.
        if before and flow_mark("") == before:
            before.parent.mkdir(parents=True, exist_ok=True)
            for name in passed:
                before.with_name(before.name + name).touch()
        left = len(flows) - start - len(group)
        if status and stop and left:
            eprint(f"Stopped after a failure. {left} flows did not run.")
            break
    return status


@dataclass
class Request:
    build_only: bool = False
    link: bool = False
    run_tests: bool = False
    run_ui_tests: bool = False
    unit_classes: list[str] = field(default_factory=list)
    ui_tests: list[str] = field(default_factory=list)
    changed: bool = False
    since_release: bool = False
    again: bool = False
    watch_only: bool = False
    allow_during_night: bool = False
    unreleased: bool = False
    phone: str = ""
    watch: str = ""


def parse(argv: list[str]) -> Request:
    request = Request(
        phone=os.environ.get("IOS_UDID", ""), watch=os.environ.get("WATCH_UDID", "")
    )
    flags = {
        "--build-only": "build_only",
        "--link": "link",
        "--test": "run_tests",
        "--ui-test": "run_ui_tests",
        "--changed": "changed",
        "--since-release": "since_release",
        "--again": "again",
        "--watch-only": "watch_only",
        "--allow-during-night": "allow_during_night",
        "--unreleased": "unreleased",
    }
    for arg in argv:
        if arg in flags:
            setattr(request, flags[arg], True)
        elif arg.startswith("-"):
            raise SystemExit(usage())
        elif request.run_ui_tests:
            request.ui_tests.append(ui_test_id(arg))
        elif request.run_tests:
            if not re.fullmatch(r"\w+", arg) or not any(
                re.search(rf"\bclass\s+{arg}\s*:\s*XCTestCase\b", file.read_text())
                for file in (HERE / "tests").glob("*.swift")
            ):
                eprint(f"No SjelTests class named {arg}.")
                raise SystemExit(2)
            request.unit_classes.append(arg)
        else:
            request.phone = arg
    choices = request.changed + request.since_release + request.again
    if choices and (not request.run_ui_tests or request.ui_tests):
        raise SystemExit(usage())
    allowed = 1 + len(request.unit_classes) + len(request.ui_tests) + min(choices, 1)
    allowed += request.link and request.unreleased
    if (request.run_tests or request.run_ui_tests or request.link) and len(
        argv
    ) != allowed:
        raise SystemExit(usage())
    return request


def all_ui_tests() -> list[str]:
    return [
        f"SjelUITests/{file.stem}/{name}"
        for file in sorted(UI_TESTS.glob("*.swift"))
        for name in re.findall(r"\bfunc (test\w+)\(", file.read_text())
    ]


def ui_test_id(name: str) -> str:
    """The xcodebuild name of one UI test. A name without a test would run nothing and pass."""
    for file in sorted(UI_TESTS.glob("*.swift")):
        if re.search(rf"\bfunc {re.escape(name)}\(", file.read_text()):
            return f"SjelUITests/{file.stem}/{name}"
    raise SystemExit(f"error: No UI test is called {name}.")


def last_release() -> str | None:
    """The tag of the release before this commit."""
    run = subprocess.run(
        ["git", "describe", "--tags", "--abbrev=0", "--match", RELEASE_TAGS, "HEAD^"],
        cwd=HERE,
        capture_output=True,
        text=True,
    )
    return run.stdout.strip() if run.returncode == 0 else None


def changed_app_files(base: str) -> list[str] | None:
    """The files that the app is built from and that differ from `base`. None when Git cannot tell."""
    run = subprocess.run(
        [str(HERE.parent.parent / "shell/affected"), "--files", "ios/Sjel", base],
        capture_output=True,
        text=True,
    )
    return run.stdout.splitlines() if run.returncode == 0 else None


def changed_flows(file: str, since: str) -> set[str] | None:
    """The flows of this file whose text differs from `since`, or all its flows when a helper of only this file differs.
    None when other code changed too, because flows in other files can use it."""
    root = HERE.parent.parent

    def git(*args: str) -> str:
        return subprocess.run(
            ["git", "-C", str(root), *args], capture_output=True, text=True
        ).stdout

    def parts(text: str) -> dict[str, str]:
        # The first part is everything before the first function.
        found = re.split(r"(?m)^(?=.*\bfunc (\w+)\()", text)
        return {"": found[0], **dict(zip(found[1::2], found[2::2]))}

    base = git("merge-base", "HEAD", since).strip()
    path = root / file
    old = parts(git("show", f"{base}:{file}"))
    new = parts(path.read_text() if path.is_file() else "")
    changed = {name for name in new if new[name] != old.get(name)}
    flows = {name for name in new if name.startswith("test")}
    helpers = changed - flows
    # The members of a class have 4 spaces in front. With more, the function is inside a flow or a helper.
    if not all(re.match(r" {8}|.*\bprivate func ", new[name]) for name in helpers):
        return None
    return flows if helpers else changed


def flows_for(changed: list[str] | None, since: str = MAIN) -> list[str] | None:
    """The UI flows for these files: those of a changed page, or the short set for shared code. None means all."""
    if changed is None:
        return None
    found: set[str] = set()
    for name in changed:
        if name.endswith(".md"):
            continue
        if name.startswith("ios/Sjel/UITests/"):
            flows = changed_flows(name, since)
            if flows is None:
                return None
            found |= flows
            continue
        places = [place for place in FLOWS if name.startswith(place)]
        found.update(FLOWS[max(places, key=len)] if places else SHORT)
    return sorted(found)


def usage() -> int:
    eprint(USAGE)
    return 2


def connection_dropped(output: str) -> bool:
    return any(text in output for text in DROPPED_CONNECTION)


def install_on_watch(udid: str, app: Path) -> tuple[int, str]:
    """`install`, repeated while the connection to the Watch drops."""
    for attempt in range(1, WATCH_ATTEMPTS + 1):
        status, output = install(udid, app)
        if status == 0 or not connection_dropped(output) or attempt == WATCH_ATTEMPTS:
            break
        eprint(
            f"Apple Watch connection dropped ({attempt}/{WATCH_ATTEMPTS}). Retrying..."
        )
        time.sleep(WATCH_RETRY_SECONDS)
    return status, output


def install_watch(request: Request, app: Path, build_options: list[str]) -> None:
    watch_apps = list(app.glob("Watch/*.app"))
    if len(watch_apps) != 1 or not watch_apps[0].is_dir():
        raise DeployError(
            "error: iPhone installed, but the build has no single embedded Watch app."
        )
    print(f"Deploying {PROJECT} to Apple Watch ({request.watch})...", flush=True)
    status, output = install_on_watch(request.watch, watch_apps[0])
    if status == 0:
        return
    if "still locked" in output or connection_dropped(output):
        raise DeployError(
            f"{output}\nerror: Apple Watch is locked or asleep. Unlock it, then use Retry Watch (deploy.sh --watch-only)."
        )
    if request.watch_only and UNREGISTERED_DEVICE in output:
        raise DeployError(
            f"{output}\nerror: This Watch is not registered for signing yet. Run a full deploy once."
        )
    if UNREGISTERED_DEVICE not in output:
        raise DeployError(
            f"{output}\nerror: iPhone installed, but Apple Watch install failed."
        )
    # One build aimed at the Watch registers it with the team and refreshes the profile;
    # then rebuild the iPhone app, which embeds the Watch app, and retry.
    print("Registering the new Apple Watch for signing...", flush=True)
    if (
        xcodebuild(
            [
                "-project",
                f"{PROJECT}.xcodeproj",
                "-scheme",
                f"{PROJECT}Watch",
                "-configuration",
                DEVICE_CONFIGURATION,
                "-derivedDataPath",
                str(HERE / ".build/DerivedData"),
                "-destination",
                f"id={request.watch}",
                "-allowProvisioningUpdates",
                "-allowProvisioningDeviceRegistration",
                "build",
            ]
        )
        != 0
    ):
        raise DeployError(
            "error: iPhone installed, but registering the Apple Watch failed."
        )
    if xcodebuild([*build_options, "build"]) != 0:
        raise DeployError(
            "error: iPhone installed, but rebuilding for the Apple Watch failed."
        )
    status, output = install_on_watch(request.watch, watch_apps[0])
    if status != 0:
        raise DeployError(
            f"{output}\nerror: iPhone installed, but Apple Watch install failed after registering it."
        )


def deploy(request: Request) -> int:
    if request.run_ui_tests:
        selected = request.changed or request.since_release
        if selected:
            since = last_release() if request.since_release else MAIN
            flows = flows_for(changed_app_files(since) if since else None, since or "")
            if request.since_release and flows is not None:
                # A flow that failed in the nightly run must pass before a release.
                known = {name.split("/")[-1] for name in all_ui_tests()}
                flows = sorted({*flows, *(read_failed() & known)})
            if flows == []:
                print("No iOS UI test opens a changed page.")
                return 0
            print(f"UI flows for the changed files: {' '.join(flows or ['all'])}")
            request.ui_tests = [ui_test_id(name) for name in flows or []]
        # Flows that someone names run in any case.
        status = ui_flows(
            request.ui_tests,
            request.again or bool(request.ui_tests and not selected),
            stop=selected,
        )
        if status == 0:
            print("Passed iOS UI tests (SjelUITests).")
        return status
    if request.run_tests:
        if request.unit_classes:
            return unit_tests(request.unit_classes)
        unit = subprocess.run(
            [sys.executable, "-B", "-m", "unittest", "discover", "-s", "tests"]
        ).returncode
        if unit != 0:
            return unit
        status = unit_tests([])
        if status == 0:
            print("Passed iOS tests (Python discovery and SjelTests).")
        return status

    app = Path()
    build_options: list[str] = []
    if request.watch_only:
        # Retry only the Watch with the last iPhone build, e.g. after it was locked.
        if not request.watch:
            try:
                request.watch = discover().get("watch", {}).get("udid", "")
            except DeployError:
                request.watch = ""
        if not request.watch:
            raise DeployError(
                "error: No reachable Apple Watch. Unlock it and keep it near the iPhone."
            )
        if not request.phone:
            try:
                request.phone = discover().get("phone", {}).get("udid", "")
            except DeployError:
                request.phone = ""
        # The Watch app runs the wrist half of a night. Without a reachable iPhone, the check is skipped.
        check_no_night(request)
        receipt = RECEIPT.read_text().strip() if RECEIPT.is_file() else ""
        if not receipt or not Path(receipt).is_dir():
            raise DeployError(
                "error: No iPhone build to take the Watch app from. Deploy to the iPhone first."
            )
        app = Path(receipt)
    else:
        if not request.build_only:
            check_released(request)
        if not (request.build_only or request.link):
            # The Watch is optional: install on it when it is reachable, otherwise skip it.
            if not request.phone or not request.watch:
                devices = discover()
                request.phone = request.phone or devices.get("phone", {}).get(
                    "udid", ""
                )
                request.watch = request.watch or devices.get("watch", {}).get(
                    "udid", ""
                )
            if not request.phone:
                if problem := devices.get("phoneProblem"):
                    raise DeployError(f"error: {problem}")
                raise DeployError(
                    "error: No reachable iPhone. Unlock it and keep it on the same Wi-Fi, or connect the cable. "
                    "Away from home, use deploy.sh --link."
                )
            check_no_night(request)
        xcodegen()
        build_options = [
            "-project",
            f"{PROJECT}.xcodeproj",
            "-scheme",
            PROJECT,
            "-configuration",
            DEVICE_CONFIGURATION,
            "-derivedDataPath",
            str(HERE / ".build/DerivedData"),
            *config_options(),
            *web_options(),
        ]
        if name := os.environ.get("SJEL_DISPLAY_NAME"):
            build_options.append(f"SJEL_DISPLAY_NAME={name}")
        if request.build_only:
            build_options += [
                "-destination",
                "generic/platform=iOS",
                "CODE_SIGNING_ALLOWED=NO",
            ]
        elif request.link:
            build_options += [
                "-destination",
                "generic/platform=iOS",
                "-allowProvisioningUpdates",
            ]
        else:
            eprint(f"Deploying {PROJECT} to iPhone ({request.phone})...")
            build_options += [
                "-destination",
                f"id={request.phone}",
                "-allowProvisioningUpdates",
                "-allowProvisioningDeviceRegistration",
            ]
        if xcodebuild([*build_options, "build"]) != 0:
            raise DeployError("xcodebuild failed.")
        app = built_app(build_options)
        if not app.is_dir():
            raise DeployError(
                f"error: Xcode did not build the expected iPhone app at {app}."
            )
        if request.build_only:
            print(app)
            return 0
        if request.link:
            try:
                if not install_link.offer(app):
                    raise DeployError("error: The iPhone did not download the app.")
            except install_link.LinkError as error:
                raise DeployError(f"error: {error}") from error
            print("Sent to the iPhone. iOS finishes the install there.")
            return 0
        status, output = install(request.phone, app)
        print(output, end="", flush=True)
        if status != 0:
            raise DeployError("error: iPhone install failed.")
        RECEIPT.parent.mkdir(parents=True, exist_ok=True)
        RECEIPT.write_text(f"{app}\n")

    if not request.watch:
        print("Installed on iPhone. Apple Watch not reachable, skipped.")
        return 0
    install_watch(request, app, build_options)
    print(
        "Installed on Apple Watch."
        if request.watch_only
        else "Installed on iPhone and Apple Watch."
    )
    return 0


def cli(argv: list[str]) -> int:
    os.chdir(HERE)
    os.environ["PATH"] += (
        ":/opt/homebrew/bin:/usr/local/bin"  # Sjel for Mac starts this without Homebrew's PATH.
    )
    try:
        return deploy(parse(argv))
    except DeployError as error:
        eprint(error)
    except subprocess.CalledProcessError as error:
        eprint(
            f"error: {' '.join(map(str, error.cmd))} exited with status {error.returncode}."
        )
    return 1


def stop_tests(number: int, _frame: object) -> None:
    # Let the simulator session release its lock on cancellation.
    raise SystemExit(128 + number)


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] in ("--test", "--ui-test"):
        signal.signal(signal.SIGTERM, stop_tests)
        signal.signal(signal.SIGHUP, stop_tests)
    sys.exit(cli(sys.argv[1:]))
