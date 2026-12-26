"""shell/queue with a stand-in for the homelab command, and the part of the gate that runs in the guest."""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SHELL = Path(__file__).resolve().parent


class QueueTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.homelab = Path(folder.name)
        node = self.homelab / "scripts/node"
        node.parent.mkdir()
        node.write_text('#!/bin/sh\necho "$@"\nexit 7\n')
        node.chmod(0o755)

    def run_queue(self, *args):
        return subprocess.run(
            [SHELL / "queue", *args],
            env=os.environ | {"SJEL_HOMELAB": str(self.homelab)},
            capture_output=True,
            text=True,
        )

    def test_the_command_and_its_exit_code_pass_through(self):
        repo = f"--repo {SHELL.parent}"
        for args, expected in (
            ([], f"submit sjel {repo}"),
            (["web", "--dry-run"], f"submit sjel sjel-web {repo} --dry-run"),
            (["archive", "/tmp/new.tar"], f"archive sjel /tmp/new.tar {repo}"),
        ):
            with self.subTest(args):
                run = self.run_queue(*args)
                self.assertEqual((run.stdout.strip(), run.returncode), (expected, 7))

    def test_wrong_arguments_send_nothing(self):
        for args in (["other"], ["archive"], ["web", "--force"], ["archive", "--help"]):
            with self.subTest(args):
                run = self.run_queue(*args)
                self.assertEqual((run.stdout, run.returncode), ("", 2))

    def test_a_missing_homelab_checkout_is_named(self):
        shutil.rmtree(self.homelab / "scripts")
        run = self.run_queue()
        self.assertEqual(run.returncode, 1)
        self.assertIn(str(self.homelab), run.stderr)


class GuestGateTests(unittest.TestCase):
    """`verify-all --queue` in a small repository with stand-ins for the guest's programs."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        (self.root / "shell").mkdir()
        shutil.copy(SHELL / "verify-all", self.root / "shell/verify-all")
        (self.root / "web/node_modules").mkdir(parents=True)
        (self.root / "bin").mkdir()
        self.program("nproc", "echo 2")
        self.program(
            "python3", 'echo "$PWD $PYTHONPATH $*" >>"$CALLS"; echo "Ran 3 tests in 1s"'
        )
        self.program("bun", 'echo "bun $*" >>"$CALLS"')
        subprocess.run(["git", "init", "-q"], cwd=self.root, check=True)
        subprocess.run(["git", "add", "shell"], cwd=self.root, check=True)

    def program(self, name, script):
        file = self.root / "bin" / name
        file.write_text(f"#!/bin/sh\n{script}\n")
        file.chmod(0o755)

    def gate(self, part):
        calls = self.root / "calls"
        calls.write_text("")
        run = subprocess.run(
            ["bash", "shell/verify-all", "--queue", part],
            cwd=self.root,
            env=os.environ
            | {"PATH": f"{self.root}/bin:{os.environ['PATH']}", "CALLS": str(calls)},
            capture_output=True,
            text=True,
        )
        return run, calls.read_text()

    def test_web_builds_and_tests_with_a_commit(self):
        run, calls = self.gate("web")
        self.assertEqual(run.returncode, 0, run.stderr)
        for step in ("check", "build", "test"):
            self.assertIn(f"bun run {step}\n", calls)
        skipped = [line for line in run.stdout.splitlines() if "SKIP" in line]
        self.assertEqual(len(skipped), 1, run.stdout)
        self.assertRegex(skipped[0], r"web/smoke .*no browser")
        subprocess.run(
            ["git", "rev-parse", "-q", "--verify", "HEAD"],
            cwd=self.root,
            check=True,
            stdout=subprocess.DEVNULL,
        )

    def test_a_failure_fails_the_gate(self):
        self.program("bun", 'echo broken; [ "$2" != test ]')
        run, _ = self.gate("web")
        self.assertEqual(run.returncode, 1)
        self.assertIn("FAIL  web ", run.stdout)
        self.assertIn("broken", run.stderr)

    def test_tools_get_their_packages_and_each_skip_has_a_reason(self):
        for folder in ("item-records", "rail"):
            (self.root / folder).mkdir()
        run, calls = self.gate("tools")
        records = self.root / "item-records"
        packages = f"{self.root}/python/item-records:{records}/src"
        self.assertIn(f"{records} {packages} -m unittest discover -s .\n", calls)
        self.assertIn(
            f"{self.root}/rail {self.root}/python/rail:{self.root}/rail/src -m pytest -q\n",
            calls,
        )
        self.assertRegex(run.stdout, r"PASS  item-records .*Ran 3 tests")
        skipped = [
            line for line in run.stdout.splitlines() if line.startswith("  SKIP")
        ]
        self.assertTrue(skipped)
        for line in skipped:
            self.assertRegex(line, r"\(not on the queue: .+\)")
        # The other folders are missing here, and a check without them must not pass.
        self.assertEqual(run.returncode, 1)
        self.assertRegex(run.stdout, r"FAIL  music ")


if __name__ == "__main__":
    unittest.main()
