"""Unit tests for security/hardware_guard.py."""

from __future__ import annotations

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import io
import json
import signal
import tempfile
import threading
import unittest
from contextlib import redirect_stdout
from http.client import HTTPConnection
from pathlib import Path
from unittest.mock import patch

import hardware_guard as guard
import hardware_sample as sample
from services import ProcessRow

NOW = 1_000_000.0
SHELL = (
    "/bin/zsh -c source /Users/x/.claude/shell-snapshots/snapshot-zsh-1.sh && bun test"
)


def row(pid: int, ppid: int, args: str, age: int = 600) -> ProcessRow:
    exe = args.split()[0]
    return ProcessRow(
        pid=pid, ppid=ppid, rss_kb=0, cpu=0.0, age_seconds=age, exe=exe, args=args
    )


def table() -> dict[int, ProcessRow]:
    rows = [
        row(1, 0, "/sbin/launchd"),
        row(10, 1, "/Applications/Ollama.app/Contents/Resources/ollama serve"),
        row(
            11,
            10,
            "/Applications/Ollama.app/Contents/Resources/ollama runner --model x",
        ),
        row(20, 1, "/usr/bin/python3 /Users/x/Developer/sjel/music/music queue work"),
        row(21, 20, "/opt/homebrew/bin/yt-dlp https://example.invalid"),
        row(30, 1, "/usr/local/bin/claude"),
        row(31, 30, SHELL),
        row(32, 31, "/opt/homebrew/bin/bun test"),
        row(33, 31, "/System/Library/Frameworks/foo"),
        row(40, 1, "/Applications/Sjel.app/Contents/MacOS/Sjel"),
        row(41, 40, "/usr/bin/python3 hardware_guard.py reconcile"),
    ]
    return {r.pid: r for r in rows}


class Recorder:
    def __init__(self) -> None:
        self.calls: list[tuple[int, int]] = []

    def __call__(self, pid: int, sig: int) -> None:
        self.calls.append((pid, sig))

    def pids(self, sig: int) -> set[int]:
        return {p for p, s in self.calls if s == sig}


def run(battery=False, charge=100, state=None, rows=None, self_pid=41):
    send = Recorder()
    new_state, report = guard.reconcile(
        rows or table(), battery, charge, state or {}, self_pid, NOW, send
    )
    return new_state, report, send


class SampleTest(unittest.TestCase):
    def test_summary_handles_zero_partial_and_missing_readings(self):
        rows = [
            {
                "temp": {"cpu_temp_avg": n},
                "fans": [{"name": "left", "rpm": 0}],
                "cpu_active_ratio": 0.125,
                "memory": {"swap_usage": 2**20},
            }
            for n in (45, 55)
        ]
        rows[0]["gpu_active_ratio"] = 0.5
        result = sample.summarize(rows)
        self.assertEqual(result["cpu_c"], {"mean": 50, "peak": 55})
        self.assertEqual(result["cpu_active_pct"]["mean"], 12.5)
        self.assertEqual(result["swap_mib"]["mean"], 1)
        self.assertEqual(result["peak_fan_rpm"], {"left": 0})
        self.assertIsNone(result["gpu_active_pct"])
        self.assertIsNone(sample.summarize([])["cpu_c"])

    def test_endpoint_never_collects_processes_or_exposes_raw_fields(self):
        with (
            patch.object(
                sample,
                "readings",
                return_value=[
                    {
                        "temp": {"cpu_temp_avg": 54},
                        "command": "private",
                        "fans": [{"name": "private", "rpm": 1000}],
                    }
                ],
            ),
            patch.object(sample, "thermal_state", return_value="nominal"),
            patch.object(sample, "busiest", side_effect=AssertionError),
        ):
            data = sample.public_sample()
        self.assertEqual(data["cpu_c"], 54)
        self.assertEqual(data["fan_rpm"], [1000])
        self.assertNotIn("private", str(data))
        self.assertNotIn("busiest", data)

    def test_loopback_only_serves_the_reading_and_reuses_it(self):
        with (
            sample.HTTPServer(("127.0.0.1", 0), sample.MacHealth) as server,
            patch.object(sample.MacHealth, "expires", 0),
            patch.object(sample.MacHealth, "cached", b""),
            patch.object(
                sample, "public_sample", return_value={"thermal": "nominal"}
            ) as read,
        ):
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                for method, route, status in [
                    ("GET", "/", 404),
                    ("POST", "/mac.json", 501),
                    ("GET", "/mac.json", 200),
                    ("GET", "/mac.json", 200),
                ]:
                    connection = HTTPConnection(*server.server_address, timeout=3)
                    try:
                        connection.request(method, route)
                        response = connection.getresponse()
                        self.assertEqual(response.status, status)
                        if status == 200:
                            self.assertEqual(
                                json.loads(response.read()), {"thermal": "nominal"}
                            )
                    finally:
                        connection.close()
                read.assert_called_once()
            finally:
                server.shutdown()
                thread.join()

    def test_sample_does_not_read_guard_state_or_signal(self):
        with (
            patch.object(guard, "_load_state", side_effect=AssertionError),
            patch.object(guard, "_signal", side_effect=AssertionError),
            patch.object(sample, "readings", return_value=[]),
            patch.object(sample, "thermal_state", return_value="unknown"),
            patch.object(sample, "busiest", return_value=[]),
            patch("builtins.print") as output,
        ):
            self.assertEqual(guard.main(["sample"]), 0)
            self.assertIn("No sensor readings", output.call_args.args[0])

    def test_busiest_batches_cwd_lookup_into_one_call(self):
        rows = {
            pid: ProcessRow(
                pid=pid,
                ppid=1,
                rss_kb=100,
                cpu=float(pid),
                age_seconds=60,
                exe="/opt/homebrew/bin/bun",
                args="bun",
            )
            for pid in (10, 20, 30, 40, 50, 60)
        }
        dev = sample.Path.home() / "Developer"
        with (
            patch.object(sample.services, "live_process_rows", return_value=rows),
            patch.object(
                sample.services,
                "_process_cwds",
                return_value={60: str(dev / "own/app"), 50: "/tmp"},
            ) as batch,
            patch.object(sample.services, "_process_cwd", side_effect=AssertionError),
        ):
            top = sample.busiest()
        batch.assert_called_once_with([60, 50, 40, 30, 20])
        self.assertEqual(len(top), 5)
        self.assertEqual(top[0]["developer_dir"], "own/app")
        self.assertIsNone(top[1]["developer_dir"])

    def test_thermal_state_uses_objc_without_osascript_and_falls_back(self):
        with (
            patch.object(sample, "_thermal_state_objc", return_value="nominal"),
            patch.object(sample.services, "_run", side_effect=AssertionError),
        ):
            self.assertEqual(sample.thermal_state(), "nominal")

        class FakeProc:
            stdout = "2\n"

        with (
            patch.object(sample, "_thermal_state_objc", return_value=None),
            patch.object(sample.services, "_run", return_value=FakeProc()) as run_mock,
        ):
            self.assertEqual(sample.thermal_state(), "serious")
            run_mock.assert_called_once()


class DecideTest(unittest.TestCase):
    def test_on_ac_pauses_nothing(self) -> None:
        self.assertEqual(guard.decide(False, 100, {}).groups, set())

    def test_on_battery_pauses_heavy_only(self) -> None:
        self.assertEqual(guard.decide(True, 80, {}).groups, {"heavy"})

    def test_low_battery_pauses_everything_with_hysteresis(self) -> None:
        self.assertEqual(guard.decide(True, 29, {}).groups, {"heavy", "agent"})
        self.assertTrue(guard.decide(True, 33, {"low": True}).low)
        self.assertFalse(guard.decide(True, 35, {"low": True}).low)
        self.assertFalse(guard.decide(False, 10, {"low": True}).low)


class ReconcileTest(unittest.TestCase):
    def test_battery_pauses_llm_runner_and_music_tree(self) -> None:
        state, report, send = run(battery=True, charge=80)
        self.assertEqual(send.pids(signal.SIGSTOP), {11, 20, 21})
        self.assertEqual(report["newly_paused"], 3)
        self.assertEqual({p["pid"] for p in state["paused"]}, {11, 20, 21})

    def test_low_battery_pauses_agent_tree_but_not_macos_or_sjel_or_callers(
        self,
    ) -> None:
        _, _, send = run(battery=True, charge=20)
        stopped = send.pids(signal.SIGSTOP)
        self.assertTrue({31, 32}.issubset(stopped))
        self.assertNotIn(33, stopped)  # macOS program
        self.assertNotIn(40, stopped)  # Sjel itself
        self.assertNotIn(41, stopped)  # the guard

    def test_guard_never_pauses_its_own_agent_shell(self) -> None:
        _, _, send = run(battery=True, charge=20, self_pid=32)
        stopped = send.pids(signal.SIGSTOP)
        self.assertNotIn(31, stopped)
        self.assertNotIn(32, stopped)

    def test_second_run_does_not_signal_again(self) -> None:
        state, _, _ = run(battery=True, charge=80)
        _, report, send = run(battery=True, charge=80, state=state)
        self.assertEqual(send.calls, [])
        self.assertEqual(report["paused"], 3)

    def test_back_on_ac_resumes_what_it_paused(self) -> None:
        state, _, _ = run(battery=True, charge=80)
        new_state, report, send = run(state=state)
        self.assertEqual(send.pids(signal.SIGCONT), {11, 20, 21})
        self.assertEqual(new_state["paused"], [])
        self.assertEqual(report["resumed"], 3)

    def test_ac_resumes_a_heat_pause_of_an_earlier_version(self) -> None:
        state, _, _ = run(battery=True, charge=20)
        new_state, _, send = run(state={**state, "hot": True, "low": False})
        self.assertTrue({31, 32}.issubset(send.pids(signal.SIGCONT)))
        self.assertEqual(new_state["paused"], [])

    def test_heat_from_an_older_app_pauses_nothing(self) -> None:
        with (
            tempfile.TemporaryDirectory() as folder,
            patch.object(guard.services, "live_process_rows", return_value=table()),
            patch.object(guard.os, "kill") as kill,
            redirect_stdout(io.StringIO()) as out,
        ):
            command = "reconcile --thermal critical --power ac --charge 100"
            state = str(Path(folder) / "state.json")
            self.assertEqual(guard.main(["--state", state, *command.split()]), 0)
        kill.assert_not_called()
        self.assertEqual(json.loads(out.getvalue())["paused"], 0)

    def test_reused_pid_is_not_resumed(self) -> None:
        state, _, _ = run(battery=True, charge=80)
        rows = table()
        rows[11] = row(11, 1, "/usr/bin/vim", age=5)  # PID 11 now names another process
        _, _, send = run(state=state, rows=rows)
        self.assertNotIn(11, send.pids(signal.SIGCONT))

    def test_release_resumes_everything(self) -> None:
        state, _, _ = run(battery=True, charge=20)
        send = Recorder()
        report = guard.release(table(), state, NOW, send)
        self.assertEqual(send.pids(signal.SIGCONT), {p["pid"] for p in state["paused"]})
        self.assertEqual(report["resumed"], len(state["paused"]))


if __name__ == "__main__":
    unittest.main()
