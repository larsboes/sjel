"""Installer fixtures for build.py: the real staging, signing and relaunch handoff,
with xcodebuild, Launch Services and `open` replaced by the fixture wrapper below."""

from __future__ import annotations

import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from unittest.mock import patch
from pathlib import Path

MAC = Path(__file__).resolve().parent.parent
STALE_BUILD = "The selected Sjel build is missing or has changed."

# Runs build.py with the external steps replaced. FIXTURE_* variables pick a failure.
FIXTURE = textwrap.dedent("""
    import os, plistlib, shutil, subprocess, sys, time
    from pathlib import Path
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import build

    trace_file = Path(os.environ["FIXTURE_TRACE"])

    def trace(line):
        with trace_file.open("a") as file:
            file.write(line + "\\n")

    def write_plist(path, values):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(plistlib.dumps(values))

    def xcodebuild(args):
        trace("build")
        if night := os.environ.get("FIXTURE_NIGHT_DURING_BUILD"):
            build.NIGHT_MARKER.parent.mkdir(parents=True, exist_ok=True)
            build.NIGHT_MARKER.write_text(night)
        contents = build.BUNDLE / "Contents"
        widget = contents / "PlugIns/SjelWidget.appex/Contents"
        for folder in (contents / "Resources", contents / "MacOS", widget / "MacOS"):
            folder.mkdir(parents=True, exist_ok=True)
        (contents / "Resources/Assets.car").write_text("fixture assets\\n")
        (contents / "Resources/Sjel.icns").write_text("fixture icns\\n")
        (contents / "Resources/music").write_text("fixture music\\n")
        shutil.copy("/usr/bin/true", contents / "MacOS/Sjel")
        shutil.copy("/usr/bin/true", widget / "MacOS/SjelWidget")
        write_plist(contents / "Info.plist", {
            "CFBundleIdentifier": build.APP_ID, "CFBundleExecutable": "Sjel", "CFBundlePackageType": "APPL",
            "CFBundleIconName": "Sjel", "NSPhotoLibraryUsageDescription": "fixture",
            "NSCalendarsFullAccessUsageDescription": "fixture"})
        write_plist(widget / "Info.plist", {
            "CFBundleIdentifier": build.APP_ID + ".widget", "CFBundleExecutable": "SjelWidget",
            "CFBundlePackageType": "XPC!"})
        if os.environ.get("FIXTURE_EDIT_DURING_BUILD") == "1":
            with open("project.yml", "a") as file:
                file.write("# saved during compilation\\n")
            # Even a whole-second, end-of-build timestamp would now land after the edit.
            time.sleep(1.1)
        return 0

    def open_app(app, *args):
        if os.environ.get("FIXTURE_FAIL_INSTALL"):
            ok = not args
        else:
            ok = len(args) == 3 and args[:2] == ("--args", "--sjel-update") and args[2] == build.read_plist(app).get("SjelBuildID")
        if not ok:
            raise subprocess.CalledProcessError(1, ["/usr/bin/open", "-g", str(app), *args])
        trace(f"opened {app}")

    real_move, real_copy = build.move, build.copy_bundle

    def move(source, target):
        if os.environ.get("FIXTURE_FAIL_INSTALL") and source.name == "Sjel.app" and source.parent.name.startswith(".sjel-install."):
            raise OSError("fixture: move failed")
        real_move(source, target)

    def copy_bundle(source, target):
        real_copy(source, target)
        if replacement := os.environ.get("FIXTURE_REPLACE_DURING_COPY"):
            plist = target / "Contents/Info.plist"
            values = plistlib.loads(plist.read_bytes())
            values["SjelBuildID"] = replacement
            plist.write_bytes(plistlib.dumps(values))

    def running_pid(app):
        pid = int(os.environ.get("FIXTURE_RUNNING_PID", "0"))
        alive = pid > 0 and build.process_alive(pid)
        if alive:
            return pid
        # After the fixture's app quits, the reopened app counts as running.
        return 1 if pid > 0 and any(l.startswith("opened ") for l in trace_file.read_text().splitlines()) else None

    def request_quit():
        trace("quit requested")
        os.kill(int(os.environ["FIXTURE_RUNNING_PID"]), 15)

    build.running_pid = running_pid
    build.request_quit = request_quit
    build.xcodegen = lambda: None
    build.release_tag = lambda: os.environ.get("FIXTURE_RELEASE", "v2026.01.02") or None
    build.xcodebuild = xcodebuild
    build.register = lambda app: trace(f"registered {app}")
    build.open_app = open_app
    build.move = move
    build.copy_bundle = copy_bundle
    build.WORKER = [sys.executable, str(Path(__file__).resolve())]
    sys.exit(build.cli(sys.argv[1:]))
""")


def read_id(app: Path) -> str:
    return plistlib.loads((app / "Contents/Info.plist").read_bytes())["SjelBuildID"]


class InstallerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.work = Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, self.work, True)
        # The apostrophe and space check quoting in every path the installer builds.
        self.checkout = self.work / "Sjel's checkout"
        home = self.work / "Test Home"
        self.checkout.mkdir()
        home.mkdir()
        for name in (
            "build.py",
            "Info.plist",
            "Sjel.entitlements",
            "SjelWidget.entitlements",
        ):
            shutil.copy(MAC / name, self.checkout)
        shutil.copytree(MAC / "Resources", self.checkout / "Resources")
        (self.checkout / "fixture.py").write_text(FIXTURE)
        self.trace = self.work / "trace"
        self.trace.touch()
        self.env = {
            **os.environ,
            "HOME": str(home),
            "SJEL_SIGN_IDENTITY": "-",
            "FIXTURE_TRACE": str(self.trace),
        }
        self.destination = home / "Applications/Sjel.app"
        self.artifact = (
            self.checkout / ".build/DerivedData/Build/Products/Release/Sjel.app"
        )
        self.log = home / "Library/Logs/sjel-update.log"

    def run_build(
        self, *args: str, check: bool = True, **env: str
    ) -> subprocess.CompletedProcess[str]:
        result = subprocess.run(
            [sys.executable, str(self.checkout / "fixture.py"), *args],
            cwd=self.checkout,
            env={**self.env, **env},
            capture_output=True,
            text=True,
        )
        if check and result.returncode != 0:
            self.fail(
                f"build.py {' '.join(args)} exited {result.returncode}:\n{result.stderr}"
            )
        return result

    def lines(self, prefix: str = "") -> list[str]:
        return [
            line
            for line in self.trace.read_text().splitlines()
            if line.startswith(prefix)
        ]

    def wait_for(self, condition) -> None:
        for _ in range(50):
            if condition():
                return
            time.sleep(0.1)
        self.fail(
            f"Timed out. Update log:\n{self.log.read_text() if self.log.exists() else '(none)'}"
        )

    def gate(self) -> subprocess.Popen:
        """A stand-in for the running app: the helper waits for this process to exit."""
        process = subprocess.Popen(["sleep", "30"])
        self.addCleanup(process.kill)
        return process

    def test_install_relaunch_and_recovery(self) -> None:
        installed = self.run_build("--install").stdout.strip()
        self.assertEqual(installed, f"Installed {self.destination}")
        self.assertEqual(self.lines("build"), ["build"])
        self.assertIn(f"registered {self.destination}", self.lines())
        subprocess.run(
            ["codesign", "--verify", "--deep", "--strict", str(self.destination)],
            check=True,
        )
        first = read_id(self.destination)

        self.assertEqual(self.run_build().stdout.strip(), str(self.artifact))
        selected = read_id(self.artifact)
        self.assertNotEqual(selected, first)
        self.assertEqual(
            (self.checkout / ".build/built-app").read_text(),
            f"{selected}\n{self.artifact}\n",
        )

        # Complete a relaunch only after the old process exits, without another build.
        app = self.gate()
        self.run_build("--relaunch-built", str(self.artifact), selected, str(app.pid))
        self.assertEqual(
            self.lines("opened "), [], "Relaunch ran before the old process exited."
        )
        self.assertEqual(read_id(self.destination), first)
        # Another build may publish to the same DerivedData path before the app finishes quitting.
        self.assertEqual(self.run_build().stdout.strip(), str(self.artifact))
        newer = read_id(self.artifact)
        self.assertNotEqual(newer, selected)
        app.kill()
        app.wait()
        self.wait_for(lambda: f"opened {self.destination}" in self.lines())
        self.assertEqual(len(self.lines("build")), 3)
        self.assertEqual(read_id(self.destination), selected)
        backups = list((self.destination.parent).glob(".sjel-install.*/Previous.app"))
        self.assertEqual(len(backups), 1)
        self.assertEqual(read_id(backups[0]), first)

        # Reject stale selections and copies that change during staging, without asking the app to quit.
        app = self.gate()
        for expected in (selected, newer):
            result = self.run_build(
                "--relaunch-built",
                str(self.artifact),
                expected,
                str(app.pid),
                check=False,
                FIXTURE_REPLACE_DURING_COPY=selected,
            )
            self.assertNotEqual(
                result.returncode,
                0,
                "A replaced build must be rejected before quitting.",
            )
            self.assertIn(STALE_BUILD, result.stderr)
            self.assertEqual(read_id(self.destination), selected)
        self.assertEqual(len(self.lines("opened ")), 1)

        # If the staged move fails after the app quits, restore and open the previous version.
        self.run_build(
            "--relaunch-built",
            str(self.artifact),
            newer,
            str(app.pid),
            FIXTURE_FAIL_INSTALL="1",
        )
        app.kill()
        app.wait()
        self.wait_for(lambda: len(self.lines("opened ")) == 2)
        self.assertEqual(read_id(self.destination), selected)
        self.assertEqual(len(self.lines("registered ")), 2)
        self.assertEqual(self.lines("opened "), [f"opened {self.destination}"] * 2)

        # A save after compilation started must be newer than the cutoff in the signed artifact.
        before_build = time.time()
        self.assertEqual(
            self.run_build(FIXTURE_EDIT_DURING_BUILD="1").stdout.strip(),
            str(self.artifact),
        )
        cutoff = plistlib.loads((self.artifact / "Contents/Info.plist").read_bytes())[
            "SjelBuildTimestamp"
        ]
        self.assertLessEqual(before_build, cutoff, "Build cutoff lost precision")
        self.assertLess(
            cutoff,
            (self.checkout / "project.yml").stat().st_mtime,
            "Build cutoff hid a save during compilation",
        )

    def test_install_quits_and_relaunches_a_running_app(self) -> None:
        self.run_build("--install")
        # Not a child of this test: launchd reaps it when the fixture's quit kills it.
        pid = subprocess.run(
            ["sh", "-c", "sleep 30 >/dev/null 2>&1 & echo $!"],
            capture_output=True,
            text=True,
        ).stdout.strip()
        self.addCleanup(subprocess.run, ["kill", pid], capture_output=True)
        result = self.run_build("--install", FIXTURE_RUNNING_PID=pid)
        self.assertEqual(
            result.stdout.strip(), f"Installed {self.destination} and relaunched Sjel"
        )
        self.assertEqual(self.lines("quit requested"), ["quit requested"])
        self.assertEqual(read_id(self.destination), read_id(self.artifact))
        self.assertEqual(self.lines("opened "), [f"opened {self.destination}"])

    def test_install_refuses_during_a_night(self) -> None:
        marker = (
            self.work
            / "Test Home/Library/Group Containers/52Q4FQ5XN8.io.github.larsboes.sjel/Library/night-active.json"
        )
        marker.parent.mkdir(parents=True)
        ends = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 3600))
        marker.write_text(
            f'{{"kind": "overnight", "phase": "asleep", "device": "Mac", "endsBy": "{ends}"}}'
        )
        result = self.run_build("--install", check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Install refused", result.stderr)
        self.assertEqual(self.lines("build"), [], "A refused install must not build.")
        self.assertFalse(self.destination.exists())

        result = self.run_build("--install", "--allow-during-night")
        self.assertIn("installing anyway", result.stderr)
        self.assertTrue(self.destination.exists())
        self.assertEqual(
            self.run_build("build", "--allow-during-night", check=False).returncode, 2
        )

    def test_a_night_that_starts_during_the_build_stops_the_install(self) -> None:
        ends = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 3600))
        result = self.run_build(
            "--install",
            check=False,
            FIXTURE_NIGHT_DURING_BUILD=f'{{"kind": "overnight", "endsBy": "{ends}"}}',
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("Install refused", result.stderr)
        self.assertEqual(self.lines("build"), ["build"])
        self.assertFalse(self.destination.exists())

    def test_install_refuses_an_unreleased_checkout(self) -> None:
        result = self.run_build("--install", check=False, FIXTURE_RELEASE="")
        self.assertEqual(result.returncode, 1)
        self.assertIn("not a clean tagged release", result.stderr)
        self.assertEqual(self.lines("build"), [], "A refused install must not build.")
        self.run_build("--install", "--unreleased", FIXTURE_RELEASE="")
        self.assertTrue(self.destination.exists())

    def test_release_and_main_checkout_of_a_worktree(self) -> None:
        sys.path.insert(0, str(MAC))
        self.addCleanup(sys.path.remove, str(MAC))
        import build

        def git(folder: Path, *args: str) -> None:
            identity = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
            subprocess.run(
                ["git", "-C", str(folder), *identity, *args],
                check=True,
                capture_output=True,
            )

        repo, linked = self.work / "repo", self.work / "linked"
        repo.mkdir()
        git(repo, "init")
        (repo / "file").write_text("1")
        git(repo, "add", "file")
        git(repo, "commit", "-m", "one")
        git(repo, "worktree", "add", "--detach", str(linked))
        self.addCleanup(setattr, build, "HERE", build.HERE)
        build.HERE = linked
        self.assertEqual(build.main_checkout(), repo)
        self.assertIsNone(build.release_tag(), "A commit without a tag")
        git(repo, "tag", "-a", "v2026.01.02", "-m", "release")
        self.assertEqual(build.release_tag(), "v2026.01.02")
        (linked / "new").write_text("unfinished")
        self.assertIsNone(build.release_tag(), "A checkout with changes")

    def test_quiet_tests_use_one_runner_and_keep_every_suite(self) -> None:
        sys.path.insert(0, str(MAC))
        self.addCleanup(sys.path.remove, str(MAC))
        import build

        def compile_tests(args):
            self.assertEqual(args[-1], "build-for-testing")
            run = self.work / ".build/UnitTestDD/Build/Products/tests.xctestrun"
            run.parent.mkdir(parents=True, exist_ok=True)
            run.touch()
            return 0

        with (
            patch.object(build, "HERE", self.work),
            patch.dict(os.environ, SJEL_FAST="0"),
            patch.object(build, "xcodebuild", compile_tests),
            patch.object(build, "run_tests", return_value=65) as run,
        ):
            self.assertEqual(build.app_tests([]), 65)
            run.assert_called_once()
            self.assertEqual(run.call_args.kwargs["action"], "test-without-building")
            self.assertIn("-derivedDataPath", run.call_args.args[1])
            self.assertEqual(
                run.call_args.args[1][-3:],
                ["-parallel-testing-enabled", "NO", "-only-testing:SjelTests"],
            )
            build.app_tests(["FirstTests"])
            self.assertEqual(
                run.call_args.args[1][-1], "-only-testing:SjelTests/FirstTests"
            )
            (self.work / "Tests").mkdir()
            (self.work / "Tests/First.swift").write_text("final class FirstTests: X {}")
            build.check_classes(["FirstTests"])
            with self.assertRaisesRegex(build.BuildError, "MissingTests"):
                build.check_classes(["FirstTests", "MissingTests"])

    def test_every_build_unregisters_its_copies_only(self) -> None:
        sys.path.insert(0, str(MAC))
        self.addCleanup(sys.path.remove, str(MAC))
        import build

        products = ".build/{}/Build/Products/{}/Sjel.app"
        copies = [
            self.work / products.format("DerivedData", "Release"),
            self.work / products.format("UnitTestDD", "Debug"),
        ]
        for app in [*copies, self.work / "Applications/Sjel.app"]:
            app.mkdir(parents=True)
        tool, calls = self.work / "lsregister", self.work / "calls"
        tool.write_text(f'#!/bin/sh\necho "$@" >> "{calls}"\nexit 1\n')
        tool.chmod(0o755)
        for name, value in (
            ("HERE", self.work),
            ("LSREGISTER", str(tool)),
            ("run_xcodebuild", lambda args: 65),
        ):
            self.addCleanup(setattr, build, name, getattr(build, name))
            setattr(build, name, value)
        self.assertEqual(build.xcodebuild([]), 65, "A failed build stays failed")
        self.assertEqual(
            sorted(calls.read_text().splitlines()),
            sorted(f"-u {app}" for app in copies),
        )

    def test_night_marker_rules(self) -> None:
        sys.path.insert(0, str(MAC))
        self.addCleanup(sys.path.remove, str(MAC))
        import build

        now = time.time()

        def stamp(t: float) -> str:
            return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))

        self.assertIsNone(build.night_marker_blocks(None, now))
        self.assertIn(
            "Mac",
            build.night_marker_blocks(
                f'{{"device": "Mac", "endsBy": "{stamp(now - 60)}"}}', now
            ),
        )
        self.assertIsNone(
            build.night_marker_blocks(
                f'{{"endsBy": "{stamp(now - build.NIGHT_STALE_SECONDS - 60)}"}}', now
            )
        )
        self.assertIn("unreadable", build.night_marker_blocks("{", now))

    def test_usage_rejects_unknown_modes_and_foreign_staging(self) -> None:
        self.assertEqual(self.run_build("--bogus", check=False).returncode, 2)
        self.assertEqual(
            self.run_build(
                "--finish-relaunch", str(self.work), "X", "1", check=False
            ).returncode,
            2,
        )
        self.assertEqual(
            self.run_build(
                "--relaunch-built", "/elsewhere/Sjel.app", "X", "1", check=False
            ).returncode,
            2,
        )


if __name__ == "__main__":
    unittest.main()
