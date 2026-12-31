#!/usr/bin/env -S uv run --no-python-downloads --script
# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Build, test, install and relaunch Sjel for Mac.

`build.sh` runs this file; the installed app calls `build.sh --relaunch-built`.
`bash build.sh` prints only the built app's path on stdout; logs go to stderr.
"""

from __future__ import annotations

import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
PROJECT = "Sjel"
APP_ID = "io.github.larsboes.sjel.mac"
DERIVED_DATA = HERE / ".build/DerivedData"
BUNDLE = DERIVED_DATA / f"Build/Products/Release/{PROJECT}.app"
RECEIPT = HERE / ".build/built-app"
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
STALE_BUILD = "The selected Sjel build is missing or has changed. Build again or select the new build."
USAGE = "Usage: bash build.sh [--test [CLASS...]|--test-app|--ui-test|--install [--allow-during-night] [--unreleased]]"
# Sjel writes this while a night or nap runs (soundscape NightMarker). Installing quits Sjel.
NIGHT_MARKER = (
    Path.home()
    / "Library/Group Containers/52Q4FQ5XN8.io.github.larsboes.sjel/Library/night-active.json"
)
# NightMarker.staleAfter: a marker this long past its end no longer blocks.
NIGHT_STALE_SECONDS = 2 * 3600
# Suites that draw many images on the main thread. Each group runs in its own process, beside the rest.
TEST_GROUPS = [
    ["FinancePlanTests"],
    ["FinanceEditingTests", "FinanceTaxRiskTests"],
    ["InventoryViewTests"],
    ["SecurityViewSnapshotTests"],
    ["StackViewSnapshotTests", "TodaySnapshotTests"],
    ["RoomSceneRenderTests", "SplatPLYTests"],
]
# The relaunch helper. Tests point it at their fixture wrapper.
WORKER = [sys.executable, str(Path(__file__).resolve())]


class BuildError(Exception):
    """A failure with a message for the user. `main` prints it and exits 1."""


def eprint(*parts: object) -> None:
    print(*parts, file=sys.stderr, flush=True)


def apps_dir() -> Path:
    return Path.home() / "Applications"


def destination() -> Path:
    return apps_dir() / BUNDLE.name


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
        f"A Sjel {marker.get('kind', 'night')} is running on the {marker.get('device', 'device')} "
        f"({marker.get('phase', '?')}, ends by {marker['endsBy']}). Installing would stop it."
    )


def check_no_night(allow: bool) -> None:
    text = NIGHT_MARKER.read_text() if NIGHT_MARKER.is_file() else None
    reason = night_marker_blocks(text, time.time())
    if reason and not allow:
        raise BuildError(
            f"{reason} Install refused. Pass --allow-during-night only with the owner's approval."
        )
    if reason:
        eprint(f"warning: {reason} --allow-during-night given; installing anyway.")


def main_checkout() -> Path:
    """The repository's main checkout. The app runs the repo tools from there, also when a worktree built it."""
    run = subprocess.run(
        [
            "git",
            "-C",
            str(HERE),
            "rev-parse",
            "--path-format=absolute",
            "--git-common-dir",
        ],
        capture_output=True,
        text=True,
    )
    return (
        Path(run.stdout.strip()).parent if run.returncode == 0 else HERE.parent.parent
    )


def head_commit() -> str:
    run = subprocess.run(
        ["git", "-C", str(HERE), "rev-parse", "HEAD"], capture_output=True, text=True
    )
    return run.stdout.strip() if run.returncode == 0 else ""


def check_released(unreleased: bool) -> None:
    if not unreleased and release_tag() is None:
        raise BuildError(
            "Install refused: this checkout is not a clean tagged release. When the owner asks for a release, "
            "run shell/release. Pass --unreleased only with the owner's approval."
        )


def read_plist(app: Path) -> dict:
    try:
        with (app / "Contents/Info.plist").open("rb") as file:
            return plistlib.load(file)
    except (OSError, plistlib.InvalidFileException):
        return {}


# --- External steps. The installer test replaces these functions. -------------------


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


def xcodebuild(args: list[str]) -> int:
    try:
        return run_xcodebuild(args)
    finally:
        unregister_builds()


def unregister_builds() -> None:
    """Xcode registers each app it builds, and then a `sjel://` link can open that copy beside the installed Sjel.
    lsregister also fails for a copy that is not registered, so its result does not count."""
    for app in HERE.glob(f".build/*/Build/Products/*/{PROJECT}.app"):
        subprocess.run([LSREGISTER, "-u", str(app)], capture_output=True)


def run_xcodebuild(args: list[str]) -> int:
    """Runs xcodebuild with its log on stderr. In a terminal, xcbeautify keeps only warnings, errors and
    failures. Sjel for Mac reads the raw log instead: it looks for "error:", which xcbeautify removes."""
    # Headless builds never serve the IDE index. Quiet builds also cap parallel compile jobs to reduce heat.
    extra = ["COMPILER_INDEX_STORE_ENABLE=NO"]
    testing = any(
        word in args for word in ("build-for-testing", "test-without-building", "test")
    )
    if jobs := os.environ.get("SJEL_JOBS"):  # From build-slot.
        extra += ["-jobs", jobs]
    before = [str(HERE.parent.parent / "shell/build-slot")] if testing else []
    full = [*before, "xcodebuild", *extra, *args]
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


def copy_bundle(source: Path, target: Path) -> None:
    # ditto keeps the extended attributes and the code signature intact.
    subprocess.run(["/usr/bin/ditto", str(source), str(target)], check=True)


def move(source: Path, target: Path) -> None:
    os.rename(source, target)


def register(app: Path) -> None:
    if subprocess.run([LSREGISTER, "-f", str(app)], stdout=sys.stderr).returncode != 0:
        eprint(f"Could not refresh Launch Services registration for {app}.")


def open_app(app: Path, *args: str) -> None:
    subprocess.run(["/usr/bin/open", "-g", str(app), *args], check=True)


# --- Build -------------------------------------------------------------------------------


def run_tests(bundle: Path, args: list[str], action: str = "test") -> int:
    """Runs a test action and prints the pass, fail and skip counts from its result bundle."""
    shutil.rmtree(bundle, ignore_errors=True)
    status = xcodebuild([*args, "-resultBundlePath", str(bundle), action])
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


def package_tests() -> None:
    """Runs the tests of the app's packages."""
    root = HERE.parent.parent
    for package in ("soundscape", "photo-review", "vault-intake", "rooms"):
        command = [
            "swift",
            "test",
            "--disable-index-store",
            "--package-path",
            str(root / package),
        ]
        if package == "soundscape":
            # The tests render sound, which is slow without optimization. `-c release` would drop
            # SoundscapeStorage.checkNotTesting, the guard for real user state.
            scratch = root / package / ".build/optimized"
            command += ["-Xswiftc", "-O", "--scratch-path", str(scratch)]
        subprocess.run(command, check=True)


def check_classes(names: list[str]) -> None:
    """Xcode passes when a selection matches no test."""
    source = "\n".join(file.read_text() for file in (HERE / "Tests").rglob("*.swift"))
    unknown = [
        name
        for name in names
        if not re.search(rf"\b(?:class|struct|enum)\s+{re.escape(name)}\b", source)
    ]
    if unknown:
        raise BuildError(f"No test class in Tests/: {', '.join(unknown)}")


def app_tests(classes: list[str]) -> int:
    """Build SjelTests once. Without `classes`, every test runs. Only an explicit fast run fans out into several
    Xcode processes."""
    products = HERE / ".build/UnitTestDD/Build/Products"
    for old in products.glob("*.xctestrun"):
        old.unlink()
    only = "-only-testing:SjelTests"
    args = [*scheme_args(".build/UnitTestDD"), "CODE_SIGNING_ALLOWED=NO", only]
    if status := xcodebuild([*args, "build-for-testing"]):
        return status
    runs = list(products.glob("*.xctestrun"))
    if len(runs) != 1:
        raise BuildError(
            f"Expected one test run file in {products}, found {len(runs)}."
        )
    rest = [only]
    rest += [
        f"-skip-testing:SjelTests/{suite}" for group in TEST_GROUPS for suite in group
    ]
    selections = [[f"{only}/{suite}" for suite in group] for group in TEST_GROUPS]
    target = [
        "-xctestrun",
        str(runs[0]),
        "-destination",
        f"platform=macOS,arch={os.uname().machine}",
        # Without it, each run leaves a new folder in ~/Library/Developer/Xcode/DerivedData.
        "-derivedDataPath",
        str(HERE / ".build/UnitTestDD"),
    ]
    if classes or os.environ.get("SJEL_FAST") != "1":
        chosen = [f"{only}/{name}" for name in classes] or [only]
        return run_tests(
            HERE / ".build/SjelTests.xcresult",
            [*target, "-parallel-testing-enabled", "NO", *chosen],
            action="test-without-building",
        )
    with ThreadPoolExecutor() as pool:
        results = pool.map(
            lambda item: run_tests(
                HERE / f".build/SjelTests-{item[0]}.xcresult",
                [*target, *item[1]],
                action="test-without-building",
            ),
            enumerate([*selections, rest]),
        )
        return max(results, key=abs)


def scheme_args(derived_data: str) -> list[str]:
    return [
        "-project",
        f"{PROJECT}.xcodeproj",
        "-scheme",
        PROJECT,
        "-configuration",
        "Debug",
        "-destination",
        f"platform=macOS,arch={os.uname().machine}",
        "-derivedDataPath",
        str(HERE / derived_data),
    ]


def signing_identity() -> str:
    if identity := os.environ.get("SJEL_SIGN_IDENTITY"):
        return identity
    listing = subprocess.run(
        ["security", "find-identity", "-v", "-p", "codesigning"],
        capture_output=True,
        text=True,
    ).stdout
    found = [
        line.split()[1]
        for line in listing.splitlines()
        if '"Apple Development:' in line
    ]
    # Reuse one local development identity, but don't guess between several accounts.
    return found[0] if len(found) == 1 else "-"


def build_app() -> str:
    """Builds, stamps and signs the Release app. Returns the new build ID."""
    if not shutil.which("xcodegen"):
        eprint("XcodeGen is required to build Sjel (brew install xcodegen).")
        raise SystemExit(127)
    # The updater must not select an artifact while Xcode may be rewriting it.
    RECEIPT.unlink(missing_ok=True)
    # A file saved after this point might have missed project generation or compilation.
    input_cutoff = time.time()
    icon = plistlib.loads((HERE / "Info.plist").read_bytes())["CFBundleIconName"]
    xcodegen()
    options = [
        "-project",
        f"{PROJECT}.xcodeproj",
        "-scheme",
        PROJECT,
        "-configuration",
        "Release",
        "-destination",
        f"platform=macOS,arch={os.uname().machine}",
        "-derivedDataPath",
        str(DERIVED_DATA),
        "CODE_SIGNING_ALLOWED=NO",
    ]
    if name := os.environ.get("SJEL_DISPLAY_NAME"):
        options.append(f"SJEL_DISPLAY_NAME={name}")
    if xcodebuild([*options, "build"]) != 0:
        raise BuildError("xcodebuild failed.")

    plist_path = BUNDLE / "Contents/Info.plist"
    resources = BUNDLE / "Contents/Resources"
    info = read_plist(BUNDLE)

    def nonempty(path: Path) -> bool:
        return path.is_file() and path.stat().st_size > 0

    if (
        info.get("CFBundleIconName") != icon
        or not nonempty(resources / "Assets.car")
        or not nonempty(resources / f"{icon}.icns")
    ):
        raise BuildError(
            f"Built app is missing the compiled Liquid Glass icon ({icon})."
        )
    for key in (
        "NSPhotoLibraryUsageDescription",
        "NSCalendarsFullAccessUsageDescription",
    ):
        if key not in info:
            raise BuildError(f"Built app is missing {key}.")
    if not nonempty(resources / "music"):
        raise BuildError("Built app is missing the music helper.")

    build_id = str(uuid.uuid4()).upper()
    info["SjelRepoPath"] = str(main_checkout())
    info["SjelCommit"] = head_commit()
    info["SjelRelease"] = release_tag() or ""
    info["SjelBuildTimestamp"] = input_cutoff
    info["SjelBuildID"] = build_id
    binary = plist_path.read_bytes().startswith(b"bplist")
    plist_path.write_bytes(
        plistlib.dumps(info, fmt=plistlib.FMT_BINARY if binary else plistlib.FMT_XML)
    )

    identity = signing_identity()
    # The release build skips Xcode signing; seal the nested widget before signing its host.
    for entitlements, target in (
        ("SjelWidget.entitlements", BUNDLE / f"Contents/PlugIns/{PROJECT}Widget.appex"),
        ("Sjel.entitlements", BUNDLE),
    ):
        subprocess.run(
            [
                "codesign",
                "--force",
                "--options",
                "runtime",
                "--sign",
                identity,
                "--entitlements",
                entitlements,
                str(target),
            ],
            check=True,
            stdout=sys.stderr,
        )
    subprocess.run(
        ["codesign", "--verify", "--deep", "--strict", str(BUNDLE)],
        check=True,
        stdout=sys.stderr,
    )
    sign_info = subprocess.run(
        ["codesign", "-dvv", str(BUNDLE)], capture_output=True, text=True
    ).stderr
    if not re.search(r"flags=.*runtime", sign_info):
        raise BuildError("Built app is missing Hardened Runtime.")

    with tempfile.NamedTemporaryFile(
        "w", dir=RECEIPT.parent, prefix=RECEIPT.name + ".", delete=False
    ) as tmp:
        tmp.write(f"{build_id}\n{BUNDLE}\n")
    os.replace(tmp.name, RECEIPT)
    return build_id


# --- Install -----------------------------------------------------------------------------


def check_build(app: Path, expected_id: str) -> None:
    info = read_plist(app)
    if (
        info.get("CFBundleIdentifier") != APP_ID
        or not expected_id
        or info.get("SjelBuildID") != expected_id
    ):
        raise BuildError(STALE_BUILD)


def check_destination() -> None:
    dest = destination()
    if dest.is_symlink() or (dest.exists() and not dest.is_dir()):
        raise BuildError(f"Refusing to replace {dest}.")
    if dest.is_dir() and read_plist(dest).get("CFBundleIdentifier") != APP_ID:
        raise BuildError(f"Refusing to replace a different app at {dest}.")


def discard_staging(staging: Path) -> None:
    """Removes a staging folder unless it holds the previous app as a backup."""
    if not (staging / "Previous.app").is_dir():
        shutil.rmtree(staging, ignore_errors=True)


def stage_app(source: Path, expected_id: str) -> Path:
    """Copies a verified build next to the destination. Returns the staging folder."""
    check_destination()
    check_build(source, expected_id)
    apps_dir().mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix=".sjel-install.", dir=apps_dir()))
    try:
        incoming = staging / BUNDLE.name
        copy_bundle(source, incoming)
        # ditto preserves the bundle directory's old mtime, which can keep a stale icon cached.
        os.utime(incoming)
        check_build(incoming, expected_id)
        subprocess.run(
            ["codesign", "--verify", "--deep", "--strict", str(incoming)],
            check=True,
            stdout=sys.stderr,
        )
    except BaseException:
        discard_staging(staging)
        raise
    return staging


def ere_escape(text: str) -> str:
    """Escapes the POSIX extended regex characters for `pgrep`."""
    return re.sub(r"([][\\.^$*+?(){}|])", r"\\\1", text)


def running_pid(app: Path) -> int | None:
    """PID of the Sjel process started from `app`, or None."""
    executable = read_plist(app).get("CFBundleExecutable")
    if not executable:
        raise BuildError(f"Cannot read the installed app at {app}.")
    # Match arguments too: the update helper reopens Sjel with `--args --sjel-update <id>`.
    pattern = f"^{ere_escape(str(app / 'Contents/MacOS' / executable))}( .*)?$"
    found = subprocess.run(["pgrep", "-f", pattern], capture_output=True, text=True)
    pids = found.stdout.split()
    return int(pids[0]) if found.returncode == 0 and pids else None


def request_quit() -> None:
    """Asks the running Sjel to quit, as Cmd-Q does: it saves its state first."""
    asked = subprocess.run(
        ["osascript", "-e", f'tell application id "{APP_ID}" to quit'],
        capture_output=True,
        text=True,
    )
    if asked.returncode:
        raise BuildError(
            "Sjel did not quit. Close its open dialog or sheet, then install again. "
            f"macOS says: {asked.stderr.strip()}"
        )


def install_and_relaunch(build_id: str) -> str:
    """Installs the build. A running Sjel quits, and the relaunch helper installs and reopens it."""
    dest = destination()
    pid = running_pid(dest) if dest.is_dir() else None
    if pid is None:
        return f"Installed {install_staged(stage_app(BUNDLE, build_id), build_id)}"
    schedule_relaunch(BUNDLE, build_id, pid)
    request_quit()
    for _ in range(600):
        if (
            read_plist(dest).get("SjelBuildID") == build_id
            and running_pid(dest) is not None
        ):
            return f"Installed {dest} and relaunched Sjel"
        time.sleep(0.1)
    raise BuildError(f"Sjel did not relaunch with the new build. Check {update_log()}.")


def install_staged(staging: Path, expected_id: str) -> Path:
    dest = destination()
    incoming = staging / BUNDLE.name
    previous = staging / "Previous.app"
    try:
        check_destination()
        check_build(incoming, expected_id)
        if dest.is_dir():
            if running_pid(dest) is not None:
                raise BuildError("Quit Sjel before updating it.")
            move(dest, previous)
        try:
            move(incoming, dest)
        except OSError:
            if previous.is_dir() and not dest.exists():
                move(previous, dest)
            raise BuildError(f"Installation failed at {dest}.") from None
        if previous.is_dir():
            eprint(f"Previous version kept at {previous}")
            for old in apps_dir().glob(".sjel-install.*"):
                if (
                    old != staging
                    and (old / "Previous.app").is_dir()
                    and not (old / BUNDLE.name).exists()
                ):
                    try:
                        shutil.rmtree(old)
                    except OSError:
                        eprint(f"Could not remove the older backup at {old}.")
        register(dest)
        return dest
    finally:
        discard_staging(staging)


def update_log() -> Path:
    return Path.home() / "Library/Logs/sjel-update.log"


def schedule_relaunch(source: Path, expected_id: str, pid: int) -> None:
    """Stages the build, then starts a helper that installs it once Sjel (PID) quits."""
    log = update_log()
    log.parent.mkdir(parents=True, exist_ok=True)
    staging = stage_app(source, expected_id)
    with log.open("w") as output:
        # A new session keeps the helper alive when Sjel quits.
        worker = subprocess.Popen(
            [*WORKER, "--finish-relaunch", str(staging), expected_id, str(pid)],
            stdin=subprocess.DEVNULL,
            stdout=output,
            stderr=output,
            start_new_session=True,
        )
    for _ in range(50):
        if (staging / "worker-ready").is_file():
            return
        if worker.poll() is not None:
            break
        time.sleep(0.1)
    worker.kill()
    worker.wait()
    discard_staging(staging)
    raise BuildError(f"Could not start the Sjel update helper. Check {log}.")


def process_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def finish_relaunch(staging: Path, expected_id: str, pid: int) -> None:
    try:
        print(
            f"Staged build {expected_id}; waiting for Sjel (PID {pid}) to quit.",
            flush=True,
        )
        (staging / "worker-ready").touch()
        deadline = time.monotonic() + 30
        while process_alive(pid):
            if time.monotonic() >= deadline:
                raise BuildError("Sjel did not quit; the installed app is unchanged.")
            time.sleep(0.2)
        (staging / "worker-ready").unlink(missing_ok=True)
        try:
            installed = install_staged(staging, expected_id)
        except (BuildError, OSError, subprocess.CalledProcessError) as error:
            eprint(error)
            eprint(
                "Could not install the update; reopening the previous Sjel if present."
            )
            if destination().is_dir():
                try:
                    check_destination()
                    open_app(destination())
                except (BuildError, subprocess.CalledProcessError):
                    pass
            raise SystemExit(1) from None
        open_app(installed, "--args", "--sjel-update", expected_id)
        print(f"Requested relaunch of {installed} (build {expected_id}).", flush=True)
    finally:
        discard_staging(staging)


# --- Entry point -------------------------------------------------------------------------


def usage() -> None:
    eprint(USAGE)
    raise SystemExit(2)


def main(argv: list[str]) -> int:
    os.chdir(HERE)
    os.environ["PATH"] += (
        ":/opt/homebrew/bin:/usr/local/bin"  # A Finder-launched Sjel has no Homebrew PATH.
    )
    mode = argv[0] if argv else "build"
    pid_pattern = re.compile(r"[1-9][0-9]*")

    if mode in ("--test", "--test-app"):
        classes = argv[1:]
        if classes and mode == "--test-app":
            usage()
        check_classes(classes)
        (HERE / ".build").mkdir(exist_ok=True)
        if mode == "--test" and not classes:
            package_tests()
        xcodegen()
        status = app_tests(classes)
        if status != 0 or classes:
            return status
        return subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "discover",
                "-s",
                "Tests",
                "-p",
                "test_*.py",
            ]
        ).returncode
    if mode == "--ui-test":
        xcodegen()
        return run_tests(
            HERE / ".build/SjelUITests.xcresult",
            [*scheme_args(".build/UITestDD"), "-only-testing:SjelUITests"],
        )
    if mode in ("build", "--install"):
        flags = set(argv[1:])
        allowed = (
            {"--allow-during-night", "--unreleased"} if mode == "--install" else set()
        )
        if flags - allowed:
            usage()
        if mode == "--install":
            check_released("--unreleased" in flags)
            check_no_night("--allow-during-night" in flags)
        build_id = build_app()
        if mode == "--install":
            # A night can start while Xcode builds.
            check_no_night("--allow-during-night" in flags)
            print(install_and_relaunch(build_id))
        else:
            print(BUNDLE)
        return 0
    if mode == "--relaunch-built":
        if (
            len(argv) != 4
            or argv[1] != str(BUNDLE)
            or not pid_pattern.fullmatch(argv[3])
        ):
            usage()
        schedule_relaunch(Path(argv[1]), argv[2], int(argv[3]))
        return 0
    if mode == "--finish-relaunch":
        staging = Path(argv[1]) if len(argv) == 4 else None
        if (
            staging is None
            or staging.parent != apps_dir()
            or not staging.name.startswith(".sjel-install.")
            or staging.is_symlink()
            or not staging.is_dir()
            or not pid_pattern.fullmatch(argv[3])
        ):
            usage()
        finish_relaunch(staging, argv[2], int(argv[3]))
        return 0
    usage()
    return 2


def cli(argv: list[str]) -> int:
    """`main` with user-facing errors printed instead of raised."""
    try:
        return main(argv)
    except BuildError as error:
        eprint(error)
    except subprocess.CalledProcessError as error:
        eprint(
            f"error: {' '.join(map(str, error.cmd))} exited with status {error.returncode}."
        )
    return 1


if __name__ == "__main__":
    sys.exit(cli(sys.argv[1:]))
