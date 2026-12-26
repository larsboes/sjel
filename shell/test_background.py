"""shell/background with short commands and its own state folder."""

import json
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

TOOL = Path(__file__).resolve().parent / "background"


class BackgroundTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.work = Path(folder.name)
        self.addCleanup(self.call, "stop", "job", check=False)

    def call(self, *args, check=True):
        result = subprocess.run(
            [TOOL, *args],
            cwd=self.work,
            env=os.environ | {"SJEL_BACKGROUND_STATE": str(self.work / "state")},
            capture_output=True,
            text=True,
        )
        if check:
            self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def start(self, script):
        self.call("start", "job", "--title", "Job", "--", "sh", "-c", script)

    def status(self):
        return json.loads(self.call("status", "job").stdout)

    def wait(self, done):
        for _ in range(100):
            state = self.status()
            if done(state):
                return state
            time.sleep(0.05)
        self.fail(f"still {state}")

    def ended(self):
        return self.wait(lambda s: s["status"] != "running")

    def test_reports_progress_and_the_end(self):
        self.start("echo note; echo '@progress 1.5 3 GB Sending files'")
        state = self.ended()
        self.assertEqual(
            [state[k] for k in ("status", "done", "total", "unit", "message")],
            ["done", 1.5, 3, "GB", "Sending files"],
        )
        self.assertEqual(Path(state["log"]).read_text(), "note\n")
        self.assertIsNotNone(state["finished_at"])

    def test_a_failure_keeps_the_last_line(self):
        self.start("echo '@progress 1 2 files'; echo 'No space left' >&2; exit 3")
        state = self.ended()
        self.assertEqual(
            (state["status"], state["message"]), ("failed", "No space left")
        )

    def test_stop_ends_the_children_and_resume_runs_the_command_again(self):
        self.start("echo run >> runs; sleep 60 & echo $! > child; wait")
        self.wait(lambda _: (self.work / "child").exists())
        self.assertNotEqual(self.call("resume", "job", check=False).returncode, 0)
        self.assertNotEqual(self.call("forget", "job", check=False).returncode, 0)
        time.sleep(0.2)
        child = int((self.work / "child").read_text())
        self.call("stop", "job")
        self.assertEqual(self.status()["status"], "stopped")
        with self.assertRaises(ProcessLookupError):
            os.kill(child, 0)
        self.call("resume", "job")
        self.wait(lambda _: (self.work / "runs").read_text() == "run\nrun\n")

    def test_a_killed_worker_does_not_count_as_running(self):
        self.start("sleep 60")
        worker = self.status()["pid"]
        os.killpg(worker, 9)
        self.assertEqual(self.ended()["status"], "stopped")

    def test_start_keeps_an_existing_task_until_it_is_forgotten(self):
        self.start("true")
        self.ended()
        again = self.call("start", "job", "--title", "Job", "--", "true", check=False)
        self.assertNotEqual(again.returncode, 0)
        self.call("forget", "job")
        self.assertEqual(json.loads(self.call("status").stdout), [])


if __name__ == "__main__":
    unittest.main()
