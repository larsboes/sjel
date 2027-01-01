"""shell/record-contract with a stand-in for bun, so no web app and no Swift test runs."""

import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "record-contract"
STORE = "echo 'Test theWebAppAnswersAsTheStoreExpects() passed'"
PASSED = STORE + " && echo 'Test everyAnswerOfTheWebAppFitsItsReader() passed'"
BUN = f"""#!{sys.executable}
import http.server, json, os, pathlib, sys
if sys.argv[1:] == ["--bun", "run", "build"]:
    pathlib.Path("build/index.js").touch()
if sys.argv[1] == "test/serve.ts":
    if pathlib.Path("broken").exists():
        sys.exit("no database")
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.end_headers()
        def log_message(self, *_): pass
    server = http.server.HTTPServer(("127.0.0.1", int(sys.argv[3])), Handler)
    pathlib.Path("server").write_text(json.dumps([os.getpid(), sorted(os.environ)]))
    server.serve_forever()
"""


class RecordContractTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        (self.root / "shell").mkdir()
        (self.root / "web/build").mkdir(parents=True)
        (self.root / "web/build/index.js").touch()
        self.script = shutil.copy(SCRIPT, self.root / "shell")
        bun = self.root / "bin/bun"
        bun.parent.mkdir()
        bun.write_text(BUN)
        bun.chmod(0o755)

    def start(self, command):
        process = subprocess.Popen(
            [
                self.script,
                *(["sh", "-c", command] if isinstance(command, str) else command),
            ],
            cwd=self.root,
            env=os.environ | {"PATH": f"{self.root}/bin:{os.environ['PATH']}"},
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        return process

    def run_contract(self, command):
        process = self.start(command)
        output = process.communicate(timeout=60)[0]
        return process.returncode, output

    def server(self):
        return json.loads((self.root / "web/server").read_text())

    def assert_stopped(self):
        with self.assertRaises(ProcessLookupError):
            os.kill(self.server()[0], 0)

    def test_the_command_reaches_the_app_which_stops_afterwards(self):
        fetch = "import os, urllib.request as r; r.urlopen(os.environ['SJEL_RECORDS_SERVER'])"
        command = f'"{sys.executable}" -c "{fetch}" && {PASSED}'
        code, output = self.run_contract(command)
        self.assertEqual(code, 0, output)
        self.assert_stopped()
        self.assertNotIn("USER", self.server()[1])

    def test_a_failure_passes_through_and_stops_the_app(self):
        self.assertEqual(self.run_contract("echo why; exit 7"), (7, "why\n"))
        self.assert_stopped()

    def test_a_skipped_test_is_a_failure(self):
        code, output = self.run_contract("echo 'Test run with 0 tests passed'")
        self.assertEqual(code, 1)
        self.assertIn("did not run", output)

    def test_an_app_that_does_not_start_is_a_failure_with_its_output(self):
        (self.root / "web/broken").touch()
        code, output = self.run_contract(PASSED)
        self.assertEqual(code, 1)
        self.assertIn("no database", output)

    def test_passing_only_the_store_cannot_hide_a_skipped_reader(self):
        code, output = self.run_contract(STORE)
        self.assertEqual(code, 1)
        self.assertIn("everyAnswerOfTheWebAppFitsItsReader did not run", output)

    def test_rebuild_web_here_and_reuse_the_swift_bundle(self):
        (self.root / "web/build/index.js").unlink()
        swift = self.root / "bin/swift"
        swift.write_text(f'#!/bin/sh\necho "$@"\n{PASSED}\n')
        swift.chmod(0o755)
        code, output = self.run_contract(["--build-web", "--skip-build"])
        self.assertEqual(code, 0, output)
        self.assertIn("--filter RecordStoreServerTests --skip-build", output)

    def test_an_interrupted_run_stops_the_app(self):
        process = self.start("touch running; sleep 20")
        for _ in range(200):
            if (self.root / "running").exists():
                break
            time.sleep(0.05)
        process.send_signal(signal.SIGTERM)
        self.assertEqual(process.wait(timeout=20), 128 + signal.SIGTERM)
        self.assert_stopped()


if __name__ == "__main__":
    unittest.main()
