"""shell/gate-log with its own state folder, and the whole gate in a small repository with stand-ins for its tools."""

import contextlib
import fcntl
import importlib.machinery
import importlib.util
import io
import json
import os
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

SHELL = Path(__file__).resolve().parent
loader = importlib.machinery.SourceFileLoader("gate_log", str(SHELL / "gate-log"))
spec = importlib.util.spec_from_loader("gate_log", loader)
gate_log = importlib.util.module_from_spec(spec)
loader.exec_module(gate_log)


class FailedTests(unittest.TestCase):
    def test_each_test_tool_names_its_failed_test(self):
        for line, names in {
            "FAIL: test_a (test_x.Case.test_a)": ["test_a (test_x.Case.test_a)"],
            "ERROR: test_b (test_x.Case.test_b)": ["test_b (test_x.Case.test_b)"],
            "FAILED test_x.py::Case::test_c - OSError: no": ["test_x.py::Case::test_c"],
            '✘ Test "lays out" failed after 2.1 seconds with 1 issue.': ['"lays out"'],
            "✘ Test quick() failed after 2.1 seconds with 1 issue.": ["quick()"],
            "Test Case '-[UI.Flow testAudit]' failed (3.1 seconds).": [
                "-[UI.Flow testAudit]"
            ],
            "(fail) player > starts [5000.12ms]": ["player > starts"],
            "FAILED (failures=1)": [],
        }.items():
            with self.subTest(line):
                self.assertEqual(gate_log.failed_tests(f"x\n{line}\ny"), names)


class LogTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        patcher = mock.patch.object(gate_log, "STATE", Path(folder.name))
        patcher.start()
        self.addCleanup(patcher.stop)

    def save(self, content, status, at=None, **extra):
        check = {"status": status, "seconds": 5}
        run = {"content": content, "load": 3, "checks": {"rail": check}}
        gate_log.save(run | {"at": at or gate_log.since(0)} | extra)

    def shown(self, *args):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            gate_log.main(list(args))
        return output.getvalue()

    def test_only_the_same_known_files_make_a_check_unstable(self):
        for content, status in (("a", 1), ("b", 0), (None, 1), (None, 0)):
            self.save(content, status)
        self.assertIn("same files:\n  none", self.shown())
        self.save("a", 0)
        self.assertIn("rail: failed", self.shown())

    def test_old_runs_go_and_a_damaged_line_does_not_hide_the_others(self):
        self.save("a", 0, at="2020-01-01T00:00:00")
        self.save("b", 0)
        file = gate_log.STATE / "gates.jsonl"
        self.assertEqual(len(file.read_text().splitlines()), 1)
        with file.open("a") as log:
            log.write('{"at": \n')
        self.save("c", 0)
        self.assertIn("2 gate runs", self.shown())

    def test_nested_xcode_time_is_already_in_the_outer_gate(self):
        run = {"at": gate_log.since(0), "ran": 3600, "waited": 0}
        (gate_log.STATE / "log.jsonl").write_text(
            json.dumps(run) + "\n" + json.dumps(run | {"nested": True}) + "\n"
        )
        self.assertIn("1 commands ran 1.0 h", self.shown())

    def test_compare_uses_the_latest_unused_pass_and_names_full_run_failures(self):
        self.save("a", 0, gate_log.since(3), mode="--changed", commit="x", waited=20)
        self.save("a", 0, gate_log.since(2), mode="--changed", commit="x", waited=3)
        self.save(
            "a",
            0,
            gate_log.since(1),
            mode="--all",
            commit="x",
            waited=7,
            checks={"rail": {"status": 1, "seconds": 9}, "ios/flows": {"status": 1}},
        )
        output = self.shown("--compare")
        self.assertIn("Matched pairs 1, unmatched full runs 0", output)
        self.assertIn("--changed  checks 5 s, slot waits 3 s", output)
        self.assertIn("--all  checks 9 s, slot waits 7 s", output)
        self.assertIn("rail (--changed: passed locally)", output)
        self.assertIn("ios/flows (--changed: no local result)", output)
        for _ in range(2):
            self.save("a", 0, mode="--all", commit="x")
        self.assertIn("Matched pairs 2, unmatched full runs 1", self.shown("--compare"))

    def test_compare_needs_a_prior_pass_on_the_same_commit_and_files(self):
        before, now = gate_log.since(1), gate_log.since(0)
        self.save("a", 0, gate_log.since(5), mode="--changed", commit="x")
        self.save("a", 0, before, mode="--release", commit="x")
        self.save("a", 1, before, mode="--changed", commit="x")
        self.save("a", 0, before, mode="--changed", commit="y")
        self.save("b", 0, before, mode="--changed", commit="x")
        self.save("a", 0, now, mode="--changed", commit="x")
        self.save("a", 0, now, mode="--all", commit="x")
        for content in ("", None):
            self.save(content, 0, before, mode="--changed", commit="x")
            self.save(content, 0, now, mode="--all", commit="x")
        self.assertIn(
            "Matched pairs 0, unmatched full runs 3",
            self.shown("--compare", "--days", "4"),
        )


class GateTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.work = Path(folder.name).resolve()
        self.root = self.work / "repo"
        self.bin = self.work / "bin"
        self.state = self.work / "state"
        self.bin.mkdir()
        (self.root / "shell").mkdir(parents=True)
        for name in ("verify-all", "affected", "build-slot", "gate-log", "time-limit"):
            shutil.copy(SHELL / name, self.root / "shell" / name)
        self.script(self.root / "shell/check-readme-index", "")
        self.script(self.root / "web/smoke", "")
        for name in ("mac/Sjel/build.sh", "ios/Sjel/deploy.sh"):
            self.script(
                self.root / name,
                '''if [[ $1 == --ui-test ]]; then
    [[ -z $SJEL_BUILD_SLOT ]] || exit 9
    exec shell/build-slot bash "$0" group
fi
echo "swift slot=$SJEL_BUILD_SLOT" >>"$CALLS"; eval "$DURING_SWIFT"''',
            )
        self.script(self.root / "shell/record-contract", 'echo contract >>"$CALLS"')
        for name in (
            "mac/Sjel/apple-data",
            "mac/Sjel/google-calendar",
            "mac/Sjel/storage-report",
        ):
            self.script(self.root / name, "")
        for name in ("apple-home-probe", "gatherings/node_modules", "rail"):
            (self.root / name).mkdir(parents=True)
        (self.root / "rail/rail.py").write_text("1")
        (self.root / ".gitignore").write_text("node_modules/\n")
        for name in ("uvx", "typos", "shellcheck", "lychee", "bun", "npm", "cargo"):
            self.script(self.bin / name, "")
        for name in ("swift", "xcodebuild", "sw_vers", "taskpolicy"):
            self.script(self.bin / name, "echo 1")
        for name in ("taskpolicy", "sandbox-exec"):
            self.script(self.bin / name, 'shift 2; exec "$@"')
        self.script(
            self.bin / "uv",
            'echo "light slot=$SJEL_BUILD_SLOT" >>"$CALLS"; eval "$DURING_LIGHT"',
        )
        # The scripts in shell/ run for real. Their tests do not.
        self.script(
            self.bin / "python3",
            f'case "$1" in -*) ;; *) exec "{sys.executable}" "$@" ;; esac',
        )
        subprocess.run(["git", "init", "-q", self.root], check=True)
        self.calls = self.work / "calls"
        hidden = (
            "SJEL_BUILD_SLOT",
            "SJEL_BUILD_WAITED",
            "SJEL_FAST",
            "SJEL_GATE_RESULTS",
            "SJEL_RETURN_FLOWS",
        )
        self.env = {k: v for k, v in os.environ.items() if k not in hidden} | {
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "SJEL_BUILD_STATE": str(self.state),
            "CALLS": str(self.calls),
            "TMPDIR": str(self.work),
        }

    def script(self, file, text):
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(f"#!/bin/bash\n{text}\n")
        file.chmod(0o755)

    def gate(self, mode="--release", light="", swift=""):
        self.calls.write_text("")
        run = subprocess.run(
            ["bash", "shell/verify-all", mode],
            cwd=self.root,
            env=self.env | {"DURING_LIGHT": light, "DURING_SWIFT": swift},
            capture_output=True,
            text=True,
        )
        return run, set(self.calls.read_text().splitlines())

    def start_gate(self, *args, light="", inside=False):
        prefix = ["shell/build-slot"] if inside else []
        gate = subprocess.Popen(
            [*prefix, "bash", "shell/verify-all", *args],
            cwd=self.root,
            env=self.env | {"DURING_LIGHT": light},
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        self.addCleanup(gate.communicate)
        self.addCleanup(gate.kill)
        return gate

    def passed(self, gate):
        out, err = gate.communicate(timeout=20)
        self.assertEqual(gate.returncode, 0, out + err)
        return err

    def hold(self, name):
        self.state.mkdir(exist_ok=True)
        lock = (self.state / name).open("a+")
        self.addCleanup(lock.close)
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return lock

    def wait_for(self, pattern):
        for _ in range(200):
            if any(self.work.glob(pattern)):
                return
            time.sleep(0.05)
        self.fail(f"{pattern} did not appear")

    def drop_other_checks(self):
        """Most light checks go from the copied gate, because each costs some processes. `rail` and `travel` stay."""
        file = self.root / "shell/verify-all"
        kept = [
            line
            for line in file.read_text().splitlines(keepends=True)
            if not line.startswith(("run_check ", 'check_tool "'))
            or line.startswith(('run_check "rail" ', 'run_check "travel" '))
        ]
        file.write_text("".join(kept))

    def slots(self):
        log = self.state / "log.jsonl"
        return len(log.read_text().splitlines()) if log.exists() else 0

    def test_a_gate_inside_the_slot_skips_the_light_lock(self):
        self.drop_other_checks()
        self.hold("light")
        self.passed(self.start_gate(inside=True))
        self.assertIn("light slot=1", self.calls.read_text())

    def test_a_killed_gate_frees_the_lock_even_with_a_surviving_helper(self):
        self.drop_other_checks()
        # Start the helper before Python's subprocess machinery closes inherited descriptors.
        self.script(
            self.bin / "taskpolicy",
            '''if [[ $5 == rail && ! -e $CALLS.helper ]]; then
    sleep 60 </dev/null >/dev/null 2>&1 &
    echo $! >"$CALLS.helper"
    exit 0
fi
shift 2
exec "$@"''',
        )
        first = self.start_gate(light="sleep 60")
        self.wait_for("calls.helper")
        helper = int((self.work / "calls.helper").read_text())
        self.addCleanup(os.kill, helper, signal.SIGTERM)
        second = self.start_gate()
        self.assertTrue(select.select([second.stderr], [], [], 10)[0])
        self.assertIn(f"(process {first.pid})", second.stderr.readline())
        first.kill()
        self.assertEqual(first.wait(timeout=5), -signal.SIGKILL)
        self.passed(second)
        os.kill(helper, 0)  # The helper is still alive.

    def test_a_gate_waiting_for_the_slot_has_freed_the_light_lock(self):
        self.drop_other_checks()
        slot = self.hold("slot")
        first = self.start_gate("--release")
        self.wait_for("state/waiting/*_*_*")
        self.passed(self.start_gate())
        slot.close()
        self.passed(first)

    def test_preview_never_runs_checks_takes_locks_or_records_results(self):
        self.drop_other_checks()
        self.hold("slot")
        self.hold("light")
        run, calls = self.gate("--plan")
        self.assertEqual((run.returncode, calls), (0, set()), run.stderr)
        self.assertIn("RUN\trail\n", run.stdout)
        self.assertIn("TEST\tmac/Sjel\n", run.stdout)
        self.assertIn("SKIP\trecord-contract", run.stdout)
        self.assertEqual({p.name for p in self.state.iterdir()}, {"light", "slot"})

    def test_quick_preview_and_repeat_in_a_package(self):
        self.drop_other_checks()

        def git(*args):
            subprocess.run(
                ["git", "-c", "user.name=t", "-c", "user.email=t@example.com", *args],
                cwd=self.root,
                check=True,
                capture_output=True,
            )

        git("add", ".")
        git("commit", "-qm", "base")
        git("update-ref", "refs/remotes/origin/main", "HEAD")
        (self.root / "rooms").mkdir()
        (self.root / "rooms/Room.swift").write_text("one")
        plan = subprocess.run(
            ["bash", "shell/verify-all", "--quick", "--plan"],
            cwd=self.root,
            env=self.env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(
            (plan.returncode, plan.stdout), (0, "TEST\trooms\n"), plan.stderr
        )
        self.assertFalse(self.state.exists())
        first, calls = self.gate("--quick")
        self.assertEqual((first.returncode, calls), (0, set()), first.stderr)
        self.assertRegex(first.stdout, r"PASS  rooms ")
        second, _ = self.gate("--quick")
        self.assertRegex(second.stdout, r"SAME  rooms ")
        self.assertEqual(self.slots(), 1)

    def test_portable_checks_skip_apple_tools_and_the_mac_cache(self):
        run, calls = self.gate("--portable-python", light="[[ $4 != rail ]]")
        self.assertEqual(run.returncode, 1, run.stdout)
        self.assertIn("Failed rail", run.stderr)
        self.assertIn("Checking shell/lane", run.stdout)
        self.assertEqual(calls, {"light slot="})
        self.assertFalse(self.state.exists())
        self.assertNotEqual(self.gate("--portable-web")[0].returncode, 0)
        (self.root / "web/node_modules").mkdir(parents=True)
        self.script(self.bin / "bun", 'echo "$*" >>"$CALLS"')
        run, calls = self.gate("--portable-web")
        self.assertEqual((run.returncode, calls), (0, {"run check", "run test"}))
        self.assertFalse(self.state.exists())

    def test_node_uses_a_commit_and_never_sends_edits(self):
        self.script(self.bin / "ssh", 'echo "$*" >>"$CALLS"; cat >/dev/null; exit 7')

        def git(*args):
            return subprocess.check_output(
                ["git", "-c", "user.name=t", "-c", "user.email=t@example.com", *args],
                cwd=self.root,
                text=True,
            ).strip()

        git("add", ".")
        git("commit", "-qm", "example")
        args = ["bash", "shell/verify-all", "--on-node", "example", "--portable-python"]

        def remote():
            return subprocess.run(
                args, cwd=self.root, env=self.env, capture_output=True
            )

        self.assertEqual(remote().returncode, 7)
        sent = self.calls.read_text()
        self.assertIn(f"bash -s -- {git('rev-parse', 'HEAD')} --portable-python", sent)
        args.append("--agent-shell")
        self.assertEqual(remote().returncode, 7)
        sent = self.calls.read_text()
        self.assertIn('cd "$HOME/Developer/sjel" && exec agent shell -s --', sent)
        args[-1] = "unknown"
        self.assertEqual(remote().returncode, 2)
        self.assertEqual(self.calls.read_text(), sent)
        args.pop()
        (self.root / "rail/rail.py").write_text("local")
        self.assertEqual(remote().returncode, 1)
        args[3] = "-oProxyCommand=example"
        self.assertEqual(remote().returncode, 2)
        self.assertEqual(self.calls.read_text(), sent)

    def test_short_job_can_run_between_two_ui_groups(self):
        self.drop_other_checks()
        self.script(
            self.root / "ios/Sjel/deploy.sh",
            """set -e
[[ $1 == --ui-test ]] || exit 0
[[ -z $SJEL_BUILD_SLOT ]]
shell/build-slot bash -c 'echo first >>"$CALLS.events"; touch "$CALLS.ready"; while [[ ! -e $CALLS.go ]]; do sleep 0.05; done'
shell/build-slot bash -c 'echo second >>"$CALLS.events"'
""",
        )
        gate = self.start_gate("--all")
        self.wait_for("calls.ready")
        job = subprocess.Popen(
            ["shell/build-slot", "bash", "-c", 'echo short >>"$CALLS.events"'],
            env=self.env,
            cwd=self.root,
            stderr=subprocess.DEVNULL,
        )
        self.addCleanup(job.wait)
        self.addCleanup(job.kill)
        self.wait_for("state/waiting/*_*_*")
        (self.work / "calls.go").touch()
        self.assertEqual(job.wait(timeout=10), 0)
        self.passed(gate)
        self.assertEqual(
            (self.work / "calls.events").read_text().split(),
            ["first", "short", "second"],
        )

    def test_a_light_check_runs_again_only_after_a_change_or_for_a_full_run(self):
        self.drop_other_checks()
        self.gate("--changed")
        run, calls = self.gate("--changed")
        self.assertEqual((run.returncode, calls), (0, set()), run.stderr)
        self.assertRegex(run.stdout, r"SAME  rail ")
        self.assertRegex(run.stdout, r"SKIP  ios/flows +\(runs each night")
        (self.root / "rail/rail.py").write_text("2")
        run, calls = self.gate("--changed")
        self.assertEqual((run.returncode, calls), (0, {"light slot="}), run.stderr)
        self.assertRegex(run.stdout, r"PASS  rail ")
        self.assertRegex(run.stdout, r"SAME  travel ")
        run, calls = self.gate("--plan")
        self.assertEqual((run.returncode, calls), (0, set()), run.stderr)
        self.assertIn("SAME\ttravel\n", run.stdout)
        self.assertIn("CACHED\tmac/Sjel\n", run.stdout)
        self.assertNotIn("TEST\tios/flows\n", run.stdout)
        (self.root / "rail/rail.py").write_text("3")
        run, calls = self.gate("--release")
        self.assertEqual((run.returncode, calls), (0, {"light slot="}), run.stderr)
        self.assertRegex(run.stdout, r"SKIP  ios/flows +\(runs each night")
        self.assertRegex(run.stdout, r"SAME  mac/Sjel ")
        self.assertRegex(run.stdout, r"SAME  ios/Sjel ")
        self.assertRegex(run.stdout, r"PASS  rail ")
        self.assertRegex(run.stdout, r"SAME  travel ")
        run, _ = self.gate("--all")
        self.assertRegex(run.stdout, r"PASS  travel ")

    def test_only_swift_suites_take_the_slot_and_only_when_they_must_run(self):
        self.drop_other_checks()
        run, calls = self.gate()
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertEqual(calls, {"light slot=", "swift slot=1"})
        self.assertRegex(run.stdout, r"PASS  rail ")
        self.assertRegex(run.stdout, r"PASS  ios/Sjel ")
        self.assertIn("Slowest: ", run.stdout)
        self.assertEqual(self.slots(), 1)
        run, calls = self.gate()
        self.assertEqual((run.returncode, calls), (0, set()), run.stderr)
        self.assertRegex(run.stdout, r"SAME  rail ")
        self.assertRegex(run.stdout, r"SAME  ios/Sjel ")
        self.assertEqual(self.slots(), 1)

    def test_a_failed_light_check_takes_no_slot_and_a_rerun_names_it(self):
        self.drop_other_checks()
        broken = '[ "$4" != rail ] || { echo "FAIL: test_a (x.Y.test_a)"; exit 1; }'
        run, calls = self.gate(light=broken)
        self.assertEqual((run.returncode, calls), (1, {"light slot="}))
        self.assertRegex(run.stdout, r"FAIL  rail ")
        self.assertRegex(run.stdout, r"SKIP  ios/Sjel .*another check failed")
        self.assertEqual(self.slots(), 0)
        run, _ = self.gate()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertRegex(run.stdout, r"UNSTABLE.*\n  rail: failed .*test_a \(x\.Y")

    def test_a_failed_swift_suite_fails_the_gate(self):
        self.drop_other_checks()
        run, _ = self.gate(swift="exit 3")
        self.assertEqual(run.returncode, 1)
        self.assertRegex(run.stdout, r"FAIL  mac/Sjel ")
        self.assertRegex(run.stdout, r"SKIP  ios/Sjel ")
        self.assertRegex(run.stdout, r"PASS  rail ")

    def test_a_check_that_hangs_ends_at_its_limit_and_has_a_name(self):
        self.drop_other_checks()
        file = self.root / "shell/affected"
        text = file.read_text()
        self.assertIn("\nLIMIT = 900\n", text)
        file.write_text(text.replace("\nLIMIT = 900\n", "\nLIMIT = 1\n"))
        run, _ = self.gate(light='[ "$4" != rail ] || sleep 60')
        self.assertEqual(run.returncode, 1)
        self.assertRegex(run.stdout, r"FAIL  rail .*ended at its time limit")
        self.assertRegex(run.stdout, r"PASS  travel ")
        self.assertIn("TIME LIMIT: rail was ended after 1 s", run.stderr)

    def test_a_change_during_the_light_checks_fails(self):
        self.drop_other_checks()
        run, calls = self.gate(light=f"echo 2 >{self.root}/rail/rail.py")
        self.assertEqual((run.returncode, calls), (1, {"light slot="}))
        self.assertRegex(run.stdout, r"FAIL  files changed .*\n +rail/rail\.py")
        entry = json.loads((self.state / "gates.jsonl").read_text())
        self.assertIsNone(entry["content"])

    def test_a_change_during_the_swift_suites_fails_only_for_their_files(self):
        self.drop_other_checks()
        run, _ = self.gate(swift=f"echo 3 >{self.root}/rail/rail.py")
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertRegex(run.stdout, r"NOTE  files changed .*\n +rail/rail\.py")
        (self.root / "mac/Sjel/Edit.swift").write_text("so that the suite runs again")
        run, _ = self.gate(swift=f"echo 2 >{self.root}/ios/Sjel/New.swift")
        self.assertEqual(run.returncode, 1)
        self.assertRegex(run.stdout, r"FAIL  files changed .*\n +ios/Sjel/New\.swift")


if __name__ == "__main__":
    unittest.main()
