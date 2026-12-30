"""shell/build-slot with short commands and its own state folder."""

import contextlib
import fcntl
import importlib.machinery
import importlib.util
import io
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

SLOT = Path(__file__).resolve().parent / "build-slot"
loader = importlib.machinery.SourceFileLoader("build_slot", str(SLOT))
spec = importlib.util.spec_from_loader("build_slot", loader)
build_slot = importlib.util.module_from_spec(spec)
loader.exec_module(build_slot)

# How the script waited before it had tickets. Other worktrees can still run that version.
OLD_WAITER = """
import fcntl, subprocess, sys, time
with open(sys.argv[1], "a+") as lock:
    while True:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            time.sleep(1)
    sys.exit(subprocess.run(["sh", "-c", sys.argv[2]]).returncode)
"""


class BuildSlotTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.work = Path(folder.name)
        self.variables = {k: v for k, v in os.environ.items() if k != "SJEL_BUILD_SLOT"}
        self.variables |= {
            "SJEL_BUILD_STATE": str(self.work / "state"),
            "SJEL_FAST": "1",
        }

    def start(self, script, **extra):
        process = subprocess.Popen(
            [SLOT, "sh", "-c", script],
            cwd=self.work,
            env=self.variables | extra,
            stderr=subprocess.PIPE,
            text=True,
        )
        self.addCleanup(process.stderr.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        return process

    def wait_for(self, name):
        for _ in range(100):
            if (self.work / name).exists():
                return
            time.sleep(0.05)
        self.fail(f"{name} did not appear")

    def test_busy_reports_the_lock_not_a_leftover_name(self):
        def busy():
            return subprocess.run(
                [SLOT, "--busy"], cwd=self.work, env=self.variables, timeout=5
            ).returncode

        state = self.work / "state"
        self.assertEqual(busy(), 1)
        self.assertFalse(state.exists())
        first = self.start("touch started; while [ ! -e go ]; do sleep 0.05; done")
        self.wait_for("started")
        slot = state / "slot"
        holder = slot.read_text()
        self.assertEqual(busy(), 0)
        self.assertEqual(slot.read_text(), holder)
        self.assertEqual(list((state / "waiting").iterdir()), [])
        (self.work / "go").touch()
        self.assertEqual(first.wait(timeout=5), 0)
        self.assertEqual(busy(), 1)
        self.assertEqual(slot.read_text(), holder)

    def test_a_light_waiter_names_the_holder_once_a_minute(self):
        path = self.work / "light"
        path.write_text("verify-all in another checkout (process 42)\n")
        now = 0
        notices = io.StringIO()
        with (
            path.open() as holder,
            mock.patch.dict(os.environ, SJEL_GATE_PROCESS=str(os.getppid())),
            mock.patch.object(build_slot.time, "monotonic", lambda: now),
            mock.patch.object(build_slot.time, "sleep") as sleep,
            contextlib.redirect_stderr(notices),
        ):
            fcntl.flock(holder, fcntl.LOCK_EX)

            def advance(_):
                nonlocal now
                now += 1
                if now == 61:
                    fcntl.flock(holder, fcntl.LOCK_UN)

            sleep.side_effect = advance
            self.assertEqual(build_slot.lock_light(os.open(path, os.O_RDWR)), 0)
        self.assertEqual(notices.getvalue().count("another checkout (process 42)"), 2)

    def test_two_commands_never_overlap(self):
        script = "mkdir busy || touch overlap; sleep 0.15; rmdir busy"
        processes = [self.start(script) for _ in range(3)]
        self.assertEqual([p.wait() for p in processes], [0, 0, 0])
        self.assertFalse((self.work / "overlap").exists())

    def test_the_waiting_command_names_the_other_one(self):
        first = self.start("touch started; sleep 0.4")
        self.wait_for("started")
        second = self.start("true")
        self.assertIn("touch started", second.communicate()[1])
        self.assertEqual((first.wait(), second.returncode), (0, 0))

    def tickets(self, count):
        """Waits until this many commands wait."""
        folder = self.work / "state/waiting"
        for _ in range(100):
            if folder.is_dir() and len(list(folder.iterdir())) == count:
                return
            time.sleep(0.05)
        self.fail(f"not {count} waiting commands")

    def test_a_short_command_goes_before_a_long_one(self):
        scripts = {"long": "echo long >>order", "short": "echo short >>order"}
        (self.work / "state").mkdir()
        (self.work / "state/log.jsonl").write_text(
            "{damaged\n"
            + "".join(
                json.dumps({"command": f"sh -c {scripts[name]}", "ran": ran}) + "\n"
                for name, ran in (("long", 600), ("short", 3))
            )
        )
        first = self.start("touch started; while [ ! -e go ]; do sleep 0.05; done")
        self.wait_for("started")
        long = self.start(scripts["long"])
        self.tickets(1)
        short = self.start(scripts["short"])
        self.tickets(2)
        time.sleep(0.15)  # Both have seen each other.
        (self.work / "go").touch()
        self.assertEqual([p.wait(timeout=20) for p in (first, long, short)], [0] * 3)
        self.assertEqual((self.work / "order").read_text().split(), ["short", "long"])

    def test_a_waiter_without_tickets_shares_the_lock(self):
        script = "mkdir busy || touch overlap; sleep 0.15; rmdir busy"
        (self.work / "state").mkdir()
        new = [self.start(script) for _ in range(2)]
        for _ in range(2):
            command = [
                sys.executable,
                "-c",
                OLD_WAITER.replace("sleep(1)", "sleep(0.05)"),
                "state/slot",
                script,
            ]
            old = subprocess.Popen(command, cwd=self.work)
            self.addCleanup(old.wait)
            self.addCleanup(old.kill)
            new.append(old)
        self.assertEqual([p.wait(timeout=30) for p in new], [0] * 4)
        self.assertFalse((self.work / "overlap").exists())

    def test_a_dead_waiter_blocks_nobody(self):
        first = self.start("touch started; while [ ! -e go ]; do sleep 0.05; done")
        self.wait_for("started")
        dead = self.start("true")
        self.tickets(1)
        dead.kill()
        dead.wait()
        self.tickets(1)
        (self.work / "go").touch()
        first.wait()
        started = time.monotonic()
        self.assertEqual(self.start("true").wait(timeout=20), 0)
        self.assertLess(time.monotonic() - started, build_slot.TICKET_SECONDS / 2)
        self.tickets(0)

    def test_a_killed_command_frees_the_slot(self):
        first = self.start("touch started; exec sleep 30")
        self.wait_for("started")
        first.send_signal(signal.SIGTERM)
        self.assertEqual(first.wait(timeout=5), 128 + signal.SIGTERM)
        self.assertEqual(self.start("true").wait(timeout=5), 0)

    def test_a_helper_that_stays_does_not_hold_the_slot(self):
        first = self.start("sleep 5 >/dev/null 2>&1 & true")
        self.assertEqual(first.wait(timeout=3), 0)
        self.assertEqual(self.start("true").wait(timeout=3), 0)

    def test_a_command_inside_a_slot_does_not_wait_for_itself(self):
        self.assertEqual(self.start(f'"{SLOT}" true').wait(timeout=5), 0)

    def test_the_exit_status_passes_through(self):
        self.assertEqual(self.start("exit 7").wait(), 7)

    def test_each_run_is_logged_once(self):
        self.start(f'"{SLOT}" true; exit 7').wait()
        lines = (self.work / "state/log.jsonl").read_text().splitlines()
        self.assertEqual([json.loads(line)["status"] for line in lines], [7])

    def test_quiet_is_the_default(self):
        tools = self.work / "tools"
        tools.mkdir()
        fake = tools / "taskpolicy"
        fake.write_text('#!/bin/sh\necho "$1 $2" > level\nshift 2\nexec "$@"\n')
        fake.chmod(0o755)
        path = f"{tools}:{os.environ['PATH']}"
        self.assertEqual(self.start("true", PATH=path).wait(), 0)
        self.assertFalse((self.work / "level").exists())
        self.assertEqual(
            self.start("echo $SJEL_JOBS > jobs", PATH=path, SJEL_FAST="").wait(), 0
        )
        self.assertEqual((self.work / "level").read_text().strip(), "-c utility")
        self.assertEqual((self.work / "jobs").read_text().strip(), str(build_slot.JOBS))

    def test_fast_skips_job_limits_but_still_holds_the_slot(self):
        run = self.start("echo [$SJEL_JOBS] $SJEL_BUILD_SLOT > jobs", SJEL_JOBS="3")
        self.assertEqual(run.wait(), 0)
        self.assertEqual((self.work / "jobs").read_text().strip(), "[] 1")

    def test_build_and_nested_xcode_need_no_temperature_tools(self):
        for name, body in {
            "gate": f'exec "{SLOT}" xcodebuild build-for-testing PRIVATE=value',
            "taskpolicy": 'shift 2\nexec "$@"',
            "xcodebuild": 'echo "$SJEL_BUILD_SLOT $*" >> calls\nexit 7',
            "macmon": "touch sensor-used; exit 1",
            "notifyutil": "touch sensor-used; exit 1",
        }.items():
            path = self.work / name
            path.write_text("#!/bin/sh\n" + body + "\n")
            path.chmod(0o755)
        env = self.variables | {
            "PATH": f"{self.work}:{os.environ['PATH']}",
            "SJEL_FAST": "",
            "RUNNER_ENVIRONMENT": "",
        }
        for args in (
            ["gate"],
            ["xcodebuild", "test-without-building", "PRIVATE=value"],
        ):
            run = subprocess.run([SLOT, *args], cwd=self.work, env=env, timeout=15)
            self.assertEqual(run.returncode, 7)
        self.assertFalse((self.work / "sensor-used").exists())
        build, test = (self.work / "calls").read_text().splitlines()
        self.assertTrue(
            build.startswith(f"1 -jobs {build_slot.JOBS} build-for-testing")
        )
        self.assertIn(f"OTHER_SWIFT_FLAGS=$(inherited) -j{build_slot.JOBS}", build)
        self.assertTrue(
            test.startswith(f"1 -jobs {build_slot.JOBS} test-without-building")
        )
        self.assertNotIn("OTHER_SWIFT_FLAGS", test)
        records = [
            json.loads(line)
            for line in (self.work / "state/log.jsonl").read_text().splitlines()
        ]
        self.assertEqual([entry["status"] for entry in records], [7, 7, 7])
        self.assertEqual(records[0]["command"], "xcodebuild build-for-testing")
        self.assertEqual(records[-1]["command"], "xcodebuild test-without-building")
        for entry in records:
            self.assertNotIn("PRIVATE", entry["command"])
            self.assertFalse({"degrees", "peak_after", "paused"}.intersection(entry))


class LimitTests(unittest.TestCase):
    def test_a_plain_build_command_gets_few_jobs(self):
        few = str(build_slot.JOBS)
        for text, expected in {
            "swift test --package-path rooms": f"swift test -j {few} --package-path rooms",
            "swift build -j 2": "swift build -j 2",
            "swift build --jobs 2": "swift build --jobs 2",
            "xcodebuild -scheme Sjel test": f"xcodebuild -jobs {few} -scheme Sjel test",
            "xcodebuild -jobs 2 test": "xcodebuild -jobs 2 test",
            "bash build.sh": "bash build.sh",
        }.items():
            self.assertEqual(build_slot.few_jobs(text.split()), expected.split())

    def test_only_a_test_run_has_a_limit(self):
        def limit(text):
            command = text.split()
            found = build_slot.limited(command)
            self.assertEqual(found[-len(command) :], command)
            return int(found[1]) if len(found) > len(command) else None

        for text, seconds in {
            "uv run --script ios/Sjel/deploy.py --ui-test testToday": 3000,
            "uv run --script ios/Sjel/deploy.py --test": 1800,
            "uv run --script mac/Sjel/build.py --test-app": 1800,
            "swift test --package-path rooms": 1800,
            "xcodebuild test-without-building -scheme Sjel": 1800,
            "xcodebuild -scheme Sjel build": None,
            "uv run --locked python film.py assemble": None,
            "shell/verify-all --all": None,
        }.items():
            self.assertEqual(limit(text), seconds, text)


class OrderTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    def ticket(self, asked, expected, touched):
        file = self.folder / f"{asked:.3f}_{expected}_{os.getpid()}"
        file.touch()
        os.utime(file, (touched, touched))
        return file

    def test_new_short_commands_cannot_hold_up_a_long_one_forever(self):
        asked, expected = 1_000_000.0, 670
        for waited in range(0, 3600, 10):
            now = asked + waited
            long = self.ticket(asked, expected, now)
            short = self.ticket(now, 1, now)
            with mock.patch.object(build_slot.time, "time", lambda now=now: now):
                if not build_slot.commands_ahead(long):
                    break
            short.unlink()
        self.assertTrue(0 < waited <= expected / build_slot.AGING, waited)

    def test_a_suspended_waiter_blocks_nobody(self):
        now = time.time()
        own = self.ticket(now, 600, now)
        self.ticket(now - 50, 1, now)
        self.assertEqual(build_slot.commands_ahead(own), 1)
        self.ticket(now - 50, 1, now - build_slot.TICKET_SECONDS - 1)
        self.assertEqual(build_slot.commands_ahead(own), 0)

    def test_the_expected_time_is_the_recent_one_of_any_checkout(self):
        runs = [("/a/sjel/.claude/worktrees/one/ios/Sjel/deploy.py", 900)]
        runs += [("/b/sjel/ios/Sjel/deploy.py", 30)] * 5 + [("other", 7)]
        text = "".join(
            json.dumps({"command": f"uv run {c} --test", "ran": r}) + "\n"
            for c, r in runs
        )
        (self.folder / "log.jsonl").write_text(text)
        with mock.patch.object(build_slot, "STATE", self.folder):
            command = ["uv", "run", "/c/worktrees/two/ios/Sjel/deploy.py", "--test"]
            self.assertEqual(build_slot.expected_seconds(command), 30)
            with mock.patch.dict(os.environ, SJEL_RELEASE="1"):
                self.assertEqual(build_slot.expected_seconds(command), 0)
            self.assertEqual(
                build_slot.expected_seconds(["new"]), build_slot.UNKNOWN_SECONDS
            )

    def test_status_uses_scheduler_order_and_hides_arguments(self):
        state = self.folder
        self.folder = state / "waiting"
        self.folder.mkdir()
        self.ticket(99, 60, 100).write_text("secret")
        self.ticket(99, 10, 100).write_text("swift")
        stale = self.ticket(1, 1, 1)
        (state / "slot").write_text("secret (process 42)\n")
        (state / "slot.json").write_text(
            json.dumps(
                {
                    "kind": "verify-all",
                    "started": 90,
                    "expected": 30,
                    "pid": 42,
                }
            )
        )
        output = io.StringIO()
        with (
            mock.patch.object(build_slot, "STATE", state),
            mock.patch.object(build_slot, "slot_busy", return_value=True),
            mock.patch.object(build_slot, "agents", return_value=["lane claude × 1"]),
            mock.patch.object(build_slot.time, "time", return_value=100),
            contextlib.redirect_stdout(output),
        ):
            build_slot.status()
        self.assertIn("1. swift", output.getvalue())
        self.assertIn("starts in ~20s", output.getvalue())
        self.assertIn("2. job", output.getvalue())
        self.assertIn("starts in ~30s", output.getvalue())
        self.assertNotIn("secret", output.getvalue())
        self.assertNotIn("3. ", output.getvalue())
        self.assertTrue(stale.exists())

    def test_agent_inventory_shows_only_live_processes_in_our_worktrees(self):
        trees = mock.Mock(stdout="worktree /project/lane\n")
        listing = mock.Mock(
            stdout=json.dumps(
                [
                    {
                        "repo": "/project/lane",
                        "live": ["claude", "claude"],
                        "sessions": [{"title": "secret"}],
                    },
                    {"repo": "/unrelated", "live": ["pi"]},
                ]
            )
        )
        with mock.patch.object(
            build_slot.subprocess, "run", side_effect=[trees, listing]
        ):
            self.assertEqual(build_slot.agents(), ["lane claude × 2"])
        with mock.patch.object(
            build_slot.subprocess, "run", side_effect=FileNotFoundError
        ):
            self.assertEqual(build_slot.agents(), ["inventory unavailable"])


if __name__ == "__main__":
    unittest.main()
