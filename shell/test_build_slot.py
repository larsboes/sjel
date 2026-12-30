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
import threading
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

    def fake_heat(self, readings):
        """A notifyutil that gives one reading per call and then repeats the last one."""
        tools = self.work / "tools"
        tools.mkdir()
        (self.work / "heat").write_text("".join(f"{number}\n" for number in readings))
        fake = tools / "notifyutil"
        fake.write_text(
            f"""#!/bin/sh
cd "{self.work}"
echo "level $(head -1 heat)"
[ "$(wc -l < heat)" -lt 2 ] || {{ tail -n +2 heat > next; mv next heat; }}
"""
        )
        fake.chmod(0o755)
        return f"{tools}:{os.environ['PATH']}"

    def test_no_command_starts_while_the_mac_is_hot(self):
        readings = iter([2, 0])
        notices = io.StringIO()
        sleeps = []
        with (
            mock.patch.object(build_slot, "heat", lambda: next(readings)),
            mock.patch.object(build_slot.time, "sleep", sleeps.append),
            contextlib.redirect_stderr(notices),
        ):
            build_slot.wait_until_cool()
        self.assertIn("cooler", notices.getvalue())
        self.assertEqual(sleeps, [5])

    def test_a_warm_chip_stops_the_compilers_until_it_is_cool(self):
        tools = self.work / "tools"
        tools.mkdir()
        meter = tools / "macmon"  # Warm while the file `warm` exists.
        meter.write_text(
            f"""#!/bin/sh
while sleep 0.03; do
    [ -e "{self.work}/warm" ] && t=60 || t=40
    echo '{{"temp":{{"cpu_temp_avg":'$t',"gpu_temp_avg":null}}}}'
done
"""
        )
        meter.chmod(0o755)
        ticks = self.work / "ticks"
        ticks.touch()
        # Bash stands for a compiler that a helper of the command started.
        work = f"while sleep 0.02; do echo >> {ticks}; done"
        command = subprocess.Popen(
            ["sh", "-c", "/bin/bash -c \"$0\" & trap 'kill %1' TERM; wait", work]
        )
        self.addCleanup(command.wait)
        self.addCleanup(command.terminate)

        def reach(works):
            for _ in range(40):
                before = ticks.stat().st_size
                time.sleep(0.1)
                if (ticks.stat().st_size > before) is works:
                    return
            self.fail(f"Not reached: the compiler works = {works}")

        with (
            mock.patch.dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}"),
            mock.patch.object(build_slot, "COMPILERS", {"bash"}),
        ):
            cooler = build_slot.Cooler(command.pid)
            self.addCleanup(cooler.close)
            reach(True)
            (self.work / "warm").touch()
            reach(False)
            (self.work / "warm").unlink()
            reach(True)
            self.assertEqual(cooler.highest, 60)
            (self.work / "warm").touch()
            reach(False)
            cooler.close()  # No compiler stays behind in a pause.
            reach(True)

    def test_a_sensor_without_a_value_is_no_reading(self):
        def line(cpu, gpu):
            return json.dumps({"temp": {"cpu_temp_avg": cpu, "gpu_temp_avg": gpu}})

        self.assertEqual(build_slot.degrees(line(41.5, None)), 41.5)
        self.assertEqual(build_slot.degrees(line(40, 55)), 55)
        self.assertIsNone(build_slot.degrees(line(None, 0)))
        self.assertIsNone(build_slot.degrees("no"))

    def working(self, readings):
        """How many of four compilers work after each reading, one reading per second, and the seconds of standstill."""
        cooler = build_slot.Cooler.__new__(build_slot.Cooler)
        with mock.patch.object(build_slot.shutil, "which", return_value=None):
            cooler.__init__(1)
        found = []
        with (
            mock.patch.object(build_slot, "compilers_below", lambda _: {1, 2, 3, 4}),
            mock.patch.object(build_slot.Cooler, "send"),
        ):
            for second, warmth in enumerate(readings):
                cooler.update(warmth, second)
                found.append(4 - len(cooler.stopped))
        return found, cooler.paused

    def test_a_stopped_compiler_that_becomes_another_program_goes_on(self):
        cooler = build_slot.Cooler.__new__(build_slot.Cooler)
        cooler.root, cooler.lock, cooler.stopped = 1, threading.Lock(), {7, 8}
        with (
            mock.patch.object(build_slot, "compilers_below", lambda _: {8}),
            mock.patch.object(build_slot.Cooler, "send") as send,
        ):
            cooler.hold(0)
        send.assert_called_once_with(7, signal.SIGCONT)
        self.assertEqual(cooler.stopped, {8})

    def test_a_chip_that_another_app_keeps_warm_does_not_stop_the_work(self):
        low, high = build_slot.RESUME_DEGREES, build_slot.PAUSE_DEGREES
        steady, few = build_slot.STEADY_SECONDS, build_slot.FEW
        self.assertEqual(self.working([high - 1, high, low]), ([4, 0, 4], 1))
        # A little warm: all go on. Warmer: only a few, until it is cool.
        found, _ = self.working([high, *[low + 2] * (steady + 1)])
        self.assertEqual(found, [0] * (steady + 1) + [4])
        found, paused = self.working([*[high + 3] * 60, low])
        self.assertEqual(found, [0] * steady + [few] * (60 - steady) + [4])
        self.assertEqual(paused, steady)
        # It still cools, or it is too warm: nothing works, and after PAUSE_SECONDS a few for a moment.
        self.assertEqual(set(self.working(range(high + 20, high, -1))[0]), {0})
        hot = build_slot.FEW_DEGREES
        found, _ = self.working([hot] * (build_slot.PAUSE_SECONDS + 20))
        self.assertEqual(set(found[: build_slot.PAUSE_SECONDS]), {0})
        self.assertEqual(found.count(few), steady + 1)
        # The few make it too warm: all stop again.
        found, _ = self.working([*[high + 3] * 20, *[hot] * 2])
        self.assertEqual(found[-3:], [few, 0, 0])

    def test_only_the_tests_of_an_app_wait_for_a_cool_chip(self):
        asked = []

        def read(*_, **__):
            asked.append(1)
            warmth = 60 if len(asked) < 3 else 40
            line = json.dumps({"temp": {"cpu_temp_avg": warmth}})
            return subprocess.CompletedProcess([], 0, stdout=line)

        with (
            mock.patch.object(build_slot, "meter", return_value="macmon"),
            mock.patch.object(build_slot.subprocess, "run", read),
            mock.patch.object(build_slot.time, "sleep"),
        ):
            for command in (["swift", "test"], ["xcodebuild", "build-for-testing"]):
                build_slot.wait_for_a_cool_start(command)
            self.assertEqual(asked, [])
            build_slot.wait_for_a_cool_start(
                ["xcodebuild", "-quiet", "test-without-building"]
            )
            self.assertEqual(len(asked), 3)

    def test_simulator_priority_depends_on_temperature_after_waiting(self):
        for reading, priority in [
            (build_slot.RESUME_DEGREES, "normal"),
            (build_slot.START_DEGREES, "background"),
        ]:
            with (
                mock.patch.object(build_slot, "meter", return_value="macmon"),
                mock.patch.object(build_slot.subprocess, "run") as read,
                mock.patch.object(build_slot.time, "sleep"),
                mock.patch.object(
                    build_slot.time, "monotonic", side_effect=[0, 0, 0, 6, 6]
                ),
                contextlib.redirect_stdout(io.StringIO()) as output,
            ):
                read.return_value.stdout = json.dumps(
                    {"temp": {"cpu_temp_avg": reading}}
                )
                self.assertTrue(
                    build_slot.wait_for_a_cool_start(["--before-simulator"])
                )
                self.assertEqual(output.getvalue().strip(), priority)

    def test_simulator_needs_more_headroom_than_a_running_test(self):
        with (
            contextlib.redirect_stdout(io.StringIO()) as output,
            mock.patch.object(build_slot, "meter", return_value="macmon"),
            mock.patch.object(build_slot.subprocess, "run") as read,
            mock.patch.object(build_slot.time, "sleep"),
            mock.patch.object(
                build_slot.time, "monotonic", side_effect=[0, 0, 0, 22, 22, 23, 23]
            ),
        ):
            warm = json.dumps({"temp": {"cpu_temp_avg": build_slot.MAX_START_DEGREES}})
            cool = json.dumps({"temp": {"cpu_temp_avg": build_slot.RESUME_DEGREES}})
            read.side_effect = [
                subprocess.CompletedProcess([], 0, stdout=line)
                for line in (warm, warm, cool)
            ]
            self.assertTrue(build_slot.wait_for_a_cool_start(["--before-simulator"]))
            self.assertEqual(read.call_count, 3)
            self.assertEqual(output.getvalue().strip(), "normal")

    def seconds_until_a_cool_start(self, warmth):
        """How long a test run waits when the chip has warmth(second)."""
        clock = [0]

        def read(*_, **__):
            line = json.dumps({"temp": {"cpu_temp_avg": warmth(clock[0])}})
            return subprocess.CompletedProcess([], 0, stdout=line)

        def sleep(seconds):
            clock[0] += seconds

        with (
            mock.patch.object(build_slot, "meter", return_value="macmon"),
            mock.patch.object(build_slot.subprocess, "run", read),
            mock.patch.object(build_slot.time, "sleep", sleep),
            mock.patch.object(build_slot.time, "monotonic", lambda: clock[0]),
        ):
            build_slot.wait_for_a_cool_start(["xcodebuild", "test"])
        return clock[0]

    def test_a_test_run_waits_only_while_the_chip_gets_cooler(self):
        warm = build_slot.START_DEGREES + 5
        wait = self.seconds_until_a_cool_start
        self.assertEqual(wait(lambda _: build_slot.RESUME_DEGREES), 0)
        self.assertEqual(
            wait(lambda _: build_slot.START_DEGREES), build_slot.STEADY_SECONDS
        )
        self.assertEqual(wait(lambda _: warm), build_slot.SETTLED_SECONDS)
        # One degree less every 10 seconds still helps, up to the longest wait.
        self.assertEqual(
            wait(lambda now: build_slot.STOP_TEST_DEGREES - 1 - now // 10),
            build_slot.START_SECONDS,
        )

    def test_a_hot_plateau_or_failed_meter_does_not_start_xcode_tests(self):
        test = ["xcodebuild", "test-without-building"]
        with (
            mock.patch.object(build_slot, "meter", return_value="macmon"),
            mock.patch.object(build_slot.subprocess, "run") as read,
        ):
            read.return_value.stdout = json.dumps(
                {"temp": {"cpu_temp_avg": build_slot.STOP_TEST_DEGREES}}
            )
            self.assertFalse(build_slot.wait_for_a_cool_start(test))
            read.assert_called_once()
        with (
            mock.patch.object(build_slot, "meter", return_value="macmon"),
            mock.patch.object(build_slot, "START_SECONDS", 0),
        ):
            self.assertFalse(build_slot.wait_for_a_cool_start(test))
        with mock.patch.object(build_slot, "meter", return_value=None):
            self.assertFalse(build_slot.wait_for_a_cool_start(test))

    def test_simulator_can_cool_after_a_short_boot_spike_but_never_starts_hot(self):
        test = [
            "xcodebuild",
            "-destination",
            "platform=iOS Simulator,name=Example",
            "test-without-building",
        ]
        warm = build_slot.STOP_TEST_DEGREES + 1
        cool = build_slot.RESUME_DEGREES
        steady = build_slot.STEADY_SECONDS
        for readings, expected in [
            ([warm, warm, cool], True),
            ([warm] * (steady + 1), False),
            ([build_slot.STOP_SETUP_DEGREES], False),
            ([warm, None], False),
        ]:
            with (
                self.subTest(readings=readings),
                mock.patch.object(build_slot, "meter", return_value="macmon"),
                mock.patch.object(build_slot.subprocess, "run") as read,
                mock.patch.object(build_slot.time, "sleep") as sleep,
                mock.patch.object(
                    build_slot.time, "monotonic", lambda: sleep.call_count
                ),
            ):
                read.side_effect = [
                    subprocess.CompletedProcess(
                        [], 0, stdout=json.dumps({"temp": {"cpu_temp_avg": reading}})
                    )
                    for reading in readings
                ]
                self.assertEqual(build_slot.wait_for_a_cool_start(test), expected)
                self.assertEqual(read.call_count, len(readings))

    def test_test_cutoff_ends_only_the_test_wrapper_once_and_records_peak_time(self):
        with (
            mock.patch.object(build_slot, "meter", return_value=None),
            mock.patch.object(build_slot.Cooler, "send") as send,
            contextlib.redirect_stderr(io.StringIO()),
        ):
            guard = build_slot.Cooler(123, test=True, compile=False)
            guard.update(60, guard.started + 1)
            send.assert_not_called()
            guard.update(build_slot.STOP_TEST_DEGREES, guard.started + 2)
            guard.update(build_slot.STOP_TEST_DEGREES + 1, guard.started + 3)
            send.assert_called_once_with(123, signal.SIGTERM)
            self.assertTrue(guard.aborted)
            self.assertEqual(guard.peak_after, 3)

    def test_fast_ignores_heat_and_the_limit_of_processes(self):
        path = self.fake_heat([2])
        run = self.start("echo [$SJEL_JOBS] > jobs", PATH=path, SJEL_JOBS="3")
        self.assertEqual(run.wait(), 0)
        self.assertEqual((self.work / "jobs").read_text().strip(), "[]")

    def test_hot_sample_ends_the_nested_test_without_stopping_the_gate(self):
        state = self.work / "state"
        state.mkdir()
        for name, body in {
            "taskpolicy": 'shift 2\nexec "$@"',
            "xcodebuild": "echo $$ > test-pid\nexec sleep 30",
            "macmon": """
if [ "$3" = 1 ]; then
    echo '{"temp":{"cpu_temp_avg":40}}'
    exit
fi
while [ ! -e test-pid ]; do sleep 0.02; done
echo '{"temp":{"cpu_temp_avg":94}}'
while :; do sleep 1; done
""",
        }.items():
            path = self.work / name
            path.write_text("#!/bin/sh\n" + body + "\n")
            path.chmod(0o755)
        env = self.variables | {
            "PATH": f"{self.work}:{os.environ['PATH']}",
            "SJEL_FAST": "",
            "SJEL_BUILD_SLOT": "1",
            "RUNNER_ENVIRONMENT": "",
        }
        run = subprocess.run(
            [SLOT, "xcodebuild", "test-without-building", "PRIVATE=value"],
            cwd=self.work,
            env=env,
            capture_output=True,
            text=True,
            timeout=15,
        )
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("Stopping this test", run.stderr)
        with self.assertRaises(ProcessLookupError):
            os.kill(int((self.work / "test-pid").read_text()), 0)
        record = json.loads((state / "log.jsonl").read_text())
        self.assertEqual(record["degrees"], 94)
        self.assertNotIn("PRIVATE", record["command"])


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

    def test_a_missing_heat_reading_stops_nothing(self):
        with mock.patch.object(build_slot, "HEAT", ["/no/such/tool"]):
            self.assertEqual(build_slot.heat(), 0)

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

    def test_does_not_compile_skips_test_without_building(self):
        self.assertTrue(
            build_slot.does_not_compile(
                ["xcodebuild", "-quiet", "-xctestrun", "x", "test-without-building"]
            )
        )
        self.assertFalse(
            build_slot.does_not_compile(["xcodebuild", "-scheme", "Sjel", "build"])
        )
        self.assertFalse(build_slot.does_not_compile(["swift", "test"]))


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
            self.assertEqual(
                build_slot.expected_seconds(["new"]), build_slot.UNKNOWN_SECONDS
            )


if __name__ == "__main__":
    unittest.main()
