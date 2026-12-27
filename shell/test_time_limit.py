"""shell/time-limit with short commands."""

import os
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

LIMIT = Path(__file__).resolve().parent / "time-limit"
# A process, one below it that ignores SIGTERM, and one in a group of its own.
FAMILY = """
echo $$ >>pids
bash -c 'trap "" TERM; echo $$ >>pids; while :; do sleep 0.1; done' &
python3 -c 'import os, time; os.setpgid(0, 0); open("pids", "a").write(f"{os.getpid()}\\n"); time.sleep(60)' &
wait
"""


class TimeLimitTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.work = Path(folder.name)
        self.script = self.work / "time-limit"
        # A test does not wait for the real time to end.
        self.script.write_text(
            LIMIT.read_text().replace("GRACE_SECONDS = 10", "GRACE_SECONDS = 1")
        )
        self.script.chmod(0o755)

    def start(self, seconds, command, own_group=False, **env):
        process = subprocess.Popen(
            [self.script, str(seconds), "mac/Sjel", "bash", "-c", command],
            cwd=self.work,
            env=os.environ | env,
            stderr=subprocess.PIPE,
            text=True,
            process_group=0 if own_group else None,
        )
        self.addCleanup(process.communicate)
        return process

    def family(self):
        """The processes of FAMILY, when all three run."""
        file = self.work / "pids"
        end = time.monotonic() + 20
        while time.monotonic() < end:
            if file.exists() and len(found := file.read_text().split()) == 3:
                return [int(pid) for pid in found]
            time.sleep(0.05)
        self.fail("the processes did not start")

    def assert_gone(self, processes):
        for process in processes:
            with self.assertRaises(ProcessLookupError, msg=str(process)):
                os.kill(process, 0)

    def test_a_command_keeps_its_status(self):
        for command, status in {
            "exit 0": 0,
            "exit 3": 3,
            "kill -9 $$": 128 + signal.SIGKILL,
        }.items():
            self.assertEqual(self.start(20, command).wait(), status, command)

    def test_the_limit_ends_every_process_and_names_the_check(self):
        process = self.start(3, FAMILY)
        family = self.family()
        self.assertEqual(process.wait(timeout=20), 124)
        self.assertIn("TIME LIMIT: mac/Sjel was ended after 3 s", process.stderr.read())
        self.assert_gone(family)

    def test_a_signal_ends_every_process(self):
        process = self.start(60, FAMILY)
        family = self.family()
        process.terminate()
        self.assertEqual(process.wait(timeout=20), 128 + signal.SIGTERM)
        self.assert_gone(family)

    def test_a_killed_process_group_leaves_nothing(self):
        process = self.start(60, FAMILY, own_group=True)
        family = self.family()
        os.killpg(process.pid, signal.SIGKILL)
        process.wait(timeout=20)
        end = time.monotonic() + 20
        while time.monotonic() < end and any(map(self.is_running, family)):
            time.sleep(0.05)
        self.assert_gone(family)

    @staticmethod
    def is_running(process):
        try:
            os.kill(process, 0)
        except ProcessLookupError:
            return False
        return True

    def test_the_end_of_the_gate_ends_every_process(self):
        gate = subprocess.Popen(["sleep", "60"])
        self.addCleanup(gate.wait)
        self.addCleanup(gate.kill)
        process = self.start(60, FAMILY, SJEL_GATE_PROCESS=str(gate.pid))
        family = self.family()
        gate.kill()
        gate.wait()
        self.assertEqual(process.wait(timeout=20), 128 + signal.SIGHUP)
        self.assert_gone(family)


if __name__ == "__main__":
    unittest.main()
