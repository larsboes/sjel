"""web/release against a temporary folder with stand-ins for the node's commands, web/push-snapshots and
web/load-trips against a local server, and web/smoke without its browser. Nothing here contacts a node."""

import http.server
import importlib.machinery
import importlib.util
import json
import os
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
WEB = Path(__file__).resolve().parent.parent


def load(name):
    loader = importlib.machinery.SourceFileLoader(
        name.replace("-", "_"), str(WEB / name)
    )
    module = importlib.util.module_from_spec(
        importlib.util.spec_from_loader(loader.name, loader)
    )
    loader.exec_module(module)
    return module


STAND_INS = {
    # ssh -o BatchMode=yes <node> <command>
    "ssh": 'echo "$3" >> "$LOG"\nexec sh -c "$4"',
    "sudo": 'exec "$@"',
    "mountpoint": 'test ! -e "$LOCKED"',
    "systemctl": 'if [ "$1" = cat ]; then exec test -e "$RAIL_UNIT"; fi\necho "systemctl $*" >> "$LOG"\n'
    'test "$2" != sjel-rail.service || test ! -e "$APP/current/rail/broken"',
    "sleep": "exit 0",
    # A release answers with its own name, unless it holds the file `broken`.
    "curl": 'case "$*" in *sjel-rail*) exec test ! -e "$APP/current/rail/broken" ;; esac\n'
    'cd "$APP/current" && test ! -e broken && echo "{\\"commit\\":\\"$(basename "$(pwd -P)")\\"}"',
    # macOS has no `mv -T`.
    "mv": 'exec python3 -c "import os, sys; os.rename(*sys.argv[2:])" "$@"',
}


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name).resolve()
        self.app, self.log, self.locked = root / "app", root / "log", root / "locked"
        self.rail_unit = root / "rail-unit"
        (self.app / "releases").mkdir(parents=True)
        self.log.touch()
        self.build = root / "build"
        (self.build / "client").mkdir(parents=True)
        (self.build / "index.js").write_text("app")
        (self.build / "index.js").chmod(0o600)
        tools = root / "bin"
        tools.mkdir()
        for name, body in STAND_INS.items():
            (tools / name).write_text(f"#!/bin/sh\n{body}\n")
            (tools / name).chmod(0o755)
        self.release = load("release")
        for name in ("UPLOAD", "START", "CLEAN"):
            script = getattr(self.release, name).replace(
                "/var/lib/sjel-web", str(self.app)
            )
            self.patch(self.release, name, script)
        self.patch(self.release, "BUILD", self.build)
        self.steps = self.release.STEPS
        self.patch(self.release, "STEPS", ())
        # A stand-in, so that no test depends on the checks of today.
        self.affected, self.passed = root / "affected", root / "passed"
        self.affected.write_text(
            f'#!/bin/sh\ncase ":$PATH:" in *":{Path(sys.executable).parent}:"*) exit 1 ;; esac\n'
            f'[ "$*" = "--passed web" ] && [ -e "{self.passed}" ]\n'
        )
        self.affected.chmod(0o755)
        self.patch(self.release, "AFFECTED", self.affected)
        # A stand-in, so that no test reads the running app.
        self.live, self.fault = root / "check-live", root / "fault"
        self.live.write_text(
            f'#!/bin/sh\necho "check-live $*" >> "$LOG"\n[ ! -e "{self.fault}" ]\n'
        )
        self.live.chmod(0o755)
        self.patch(self.release, "LIVE", self.live)
        self.commit, self.changes = "", ""
        self.asked = []
        self.patch(
            self.release,
            "git",
            lambda *args: (
                self.asked.append(args)
                or (self.changes if args[0] == "status" else self.commit)
            ),
        )
        environment = {
            "PATH": f"{tools}:{os.environ['PATH']}",
            "LOG": str(self.log),
            "LOCKED": str(self.locked),
            "RAIL_UNIT": str(self.rail_unit),
            "APP": str(self.app),
        }
        change = mock.patch.dict(os.environ, environment)
        change.start()
        self.addCleanup(change.stop)

    def patch(self, target, name, value):
        change = mock.patch.object(target, name, value)
        change.start()
        self.addCleanup(change.stop)

    def run_release(self, *args, commit=""):
        self.commit = commit
        with redirect_stdout(StringIO()) as out, redirect_stderr(StringIO()) as err:
            code = self.release.main(["node", *args])
        return code, out.getvalue() + err.getvalue()

    def link(self, name):
        path = self.app / name
        return os.readlink(path) if path.is_symlink() else None

    def test_release_and_rollback_move_the_links(self):
        self.assertEqual(self.run_release(commit="one")[0], 0)
        self.assertEqual(
            (self.link("current"), self.link("previous")), ("releases/one", None)
        )
        # The account of the service can read it.
        file = self.app / "releases/one/index.js"
        self.assertEqual(stat.S_IMODE(file.stat().st_mode) & 0o444, 0o444)
        self.assertEqual(stat.S_IMODE(file.parent.stat().st_mode) & 0o555, 0o555)
        # There is no older one to go back to.
        self.assertEqual(self.run_release("--rollback")[0], 1)
        self.assertEqual(self.link("current"), "releases/one")
        self.assertEqual(self.run_release(commit="two")[0], 0)
        self.assertEqual(
            (self.link("current"), self.link("previous")),
            ("releases/two", "releases/one"),
        )
        self.assertEqual(self.run_release("--rollback")[0], 0)
        self.assertEqual(
            (self.link("current"), self.link("previous")),
            ("releases/one", "releases/two"),
        )
        self.assertEqual(
            self.log.read_text().count("systemctl restart sjel-web.service"), 3
        )
        self.assertEqual(
            sorted(p.name for p in (self.app / "releases").iterdir()), ["one", "two"]
        )

    def test_tests_that_passed_today_are_not_repeated_but_the_build_and_its_pages_are(
        self,
    ):
        self.patch(self.release, "STEPS", self.steps)
        self.assertEqual(self.release.steps(), self.steps)
        self.passed.touch()
        with redirect_stdout(StringIO()):
            steps = self.release.steps()
        self.assertEqual(
            steps[:3],
            (
                ("bun", "install", "--frozen-lockfile"),
                ("bun", "run", "build"),
                ("./smoke",),
            ),
        )
        self.assertEqual(steps[3:], self.steps[4:])

    def test_a_problem_of_the_running_app_is_reported_and_keeps_every_release(self):
        self.patch(self.release, "OTHERS_KEPT", 0)
        for commit in ("a" * 40, "b" * 40):
            self.assertEqual(self.run_release(commit=commit)[0], 0)
        self.assertIn(f"check-live --commit {'b' * 40}", self.log.read_text())
        self.fault.touch()
        code, text = self.run_release(commit="c" * 40)
        self.assertEqual((code, "web/release node --rollback" in text), (1, True))
        self.assertEqual(self.link("current"), f"releases/{'c' * 40}")
        self.assertEqual(len(list((self.app / "releases").iterdir())), 3)

    def test_a_release_that_does_not_answer_is_taken_back(self):
        self.run_release(commit="one")
        (self.build / "broken").touch()
        self.assertEqual(self.run_release(commit="two")[0], 1)
        self.assertEqual(
            (self.link("current"), self.link("previous")), ("releases/one", None)
        )

    def test_a_locked_storage_changes_no_link(self):
        self.locked.touch()
        self.assertEqual(self.run_release(commit="one")[0], 1)
        self.assertIsNone(self.link("current"))
        self.assertNotIn("systemctl", self.log.read_text())

    def test_uncommitted_changes_stop_a_release(self):
        self.changes = "?? web/x"
        self.assertEqual(self.run_release(commit="one")[0], 1)
        self.assertEqual(self.log.read_text(), "")
        self.assertEqual(self.asked[0][-2:], (".", "../rail"))

    def restarts(self):
        """The units that were restarted since the last call, in their order."""
        lines = self.log.read_text().splitlines()
        self.log.write_text("")
        return [line.split()[-1] for line in lines if line.startswith("systemctl")]

    def test_the_train_search_restarts_with_the_app_where_its_unit_exists(self):
        self.assertEqual(self.run_release(commit="one")[0], 0)
        self.assertEqual(self.restarts(), ["sjel-web.service"])
        self.rail_unit.touch()
        both = ["sjel-rail.service", "sjel-web.service"]
        self.assertEqual(self.run_release(commit="two")[0], 0)
        self.assertEqual(self.restarts(), both)
        self.assertEqual(self.run_release("--rollback")[0], 0)
        self.assertEqual(self.restarts(), both)
        (self.build / "broken").touch()
        self.assertEqual(self.run_release(commit="three")[0], 1)
        self.assertEqual(self.restarts(), both * 2)
        self.assertEqual(self.link("current"), "releases/one")

    def test_a_broken_train_search_does_not_stop_a_release(self):
        self.rail_unit.touch()
        script = self.release.UPLOAD.replace(
            "test -f", 'touch ".new-$1/rail/broken"\ntest -f', 1
        )
        self.patch(self.release, "UPLOAD", script)
        self.assertEqual(self.run_release(commit="one")[0], 0)
        self.assertEqual(self.link("current"), "releases/one")

    def test_the_train_search_starts_from_the_files_of_a_release(self):
        self.run_release(commit="one")
        folder = self.app / "releases/one/rail"
        self.assertEqual(stat.S_IMODE(folder.stat().st_mode) & 0o555, 0o555)
        # Without an argument the service prints its usage, after all its imports.
        started = subprocess.run(
            [sys.executable, "-E", "-s", "-B", str(folder / "service.py")],
            capture_output=True,
            text=True,
        )
        self.assertEqual(started.returncode, 2, started.stderr)
        self.assertIn("Usage", started.stderr)

    def old_release(self, digit, age, prefix=""):
        """A release on the node with a commit of one digit, made `age` hours ago."""
        folder = self.app / "releases" / (prefix + digit * 40)
        folder.mkdir()
        (folder / "index.js").write_text("old")
        then = time.time() - age * 3600
        os.utime(folder, (then, then))
        return folder

    def on_node(self):
        return sorted(p.name for p in (self.app / "releases").iterdir())

    def test_a_release_deletes_the_oldest_others(self):
        for age, digit in enumerate("123456", start=1):
            self.old_release(digit, age)
        # The oldest one is the release before this one.
        (self.app / "current").symlink_to("releases/" + "6" * 40)
        self.assertEqual(self.run_release(commit="a" * 40)[0], 0)
        self.assertEqual(self.on_node(), [d * 40 for d in "1236a"])
        self.assertEqual(self.run_release("--rollback")[0], 0)
        self.assertEqual(self.link("current"), "releases/" + "6" * 40)
        self.assertEqual(self.link("previous"), "releases/" + "a" * 40)

    def test_the_cleanup_keeps_absolute_links_other_names_and_what_a_link_names(self):
        self.patch(self.release, "OTHERS_KEPT", 0)
        outside = self.app / "outside"
        outside.mkdir()
        (outside / "file").touch()
        releases = self.app / "releases"
        (releases / ("b" * 40)).symlink_to(outside)
        (releases / (".new-" + "b" * 40)).symlink_to(outside)
        for name in ("c" * 39, "c" * 41, "C" * 40, "notes", ".new-notes", "d" * 40):
            (releases / name).mkdir(exist_ok=True)
        (releases / ("d" * 40) / "out").symlink_to(outside)
        before = self.old_release("e", 9)
        (self.app / "current").symlink_to(before)
        kept = set(self.on_node()) - {"d" * 40}
        self.assertEqual(self.run_release(commit="a" * 40)[0], 0)
        self.assertEqual(set(self.on_node()), kept | {"a" * 40})
        self.assertTrue((outside / "file").exists())

    def test_the_cleanup_leaves_a_folder_that_is_a_link(self):
        self.patch(self.release, "OTHERS_KEPT", 0)
        self.old_release("b", 5)
        (self.app / "releases").rename(self.app / "elsewhere")
        (self.app / "releases").symlink_to("elsewhere")
        self.assertEqual(self.run_release(commit="a" * 40)[0], 0)
        self.assertEqual(self.on_node(), ["a" * 40, "b" * 40])

    def test_the_cleanup_deletes_only_quiet_uploads(self):
        self.old_release("b", 0, prefix=".new-")
        self.run_release(commit="a" * 40)
        self.assertIn(".new-" + "b" * 40, self.on_node())
        # Nothing can set the change time of a file back, so `find` sees each file as old.
        find = Path(os.environ["PATH"].split(":")[0]) / "find"
        find.write_text("#!/bin/sh\nexit 0\n")
        find.chmod(0o755)
        self.run_release(commit="a" * 40)
        self.assertEqual(self.on_node(), ["a" * 40])

    def test_a_failed_start_deletes_nothing(self):
        self.patch(self.release, "OTHERS_KEPT", 0)
        self.run_release(commit="a" * 40)
        self.old_release("b", 5)
        (self.build / "broken").touch()
        self.assertEqual(self.run_release(commit="c" * 40)[0], 1)
        self.assertEqual(self.on_node(), [d * 40 for d in "abc"])

    def test_a_failed_cleanup_does_not_fail_the_release(self):
        self.patch(self.release, "CLEAN", "exit 7")
        code, out = self.run_release(commit="a" * 40)
        self.assertEqual((code, self.link("current")), (0, "releases/" + "a" * 40))
        self.assertIn("Old releases were not deleted", out)

    def test_dry_run_runs_nothing(self):
        for args in (["--dry-run"], ["--rollback", "--dry-run"]):
            code, out = self.run_release(*args, commit="one")
            self.assertEqual(code, 0)
            self.assertIn("ssh -o BatchMode=yes node", out)
        self.assertEqual(self.log.read_text(), "")
        self.assertEqual(list((self.app / "releases").iterdir()), [])


class SmokeTests(unittest.TestCase):
    def setUp(self):
        self.smoke = load("smoke")
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.web = Path(folder.name)

    def page(self, route):
        file = self.web / "src/routes" / route / "+page.svelte"
        file.parent.mkdir(parents=True, exist_ok=True)
        file.touch()

    def test_every_route_with_a_page_is_opened(self):
        for route in ("", "gear", "(plain)/about", "gear/[id]"):
            self.page(route)
        (self.web / "src/routes/api").mkdir()
        routes = self.web / "src/routes"
        examples = {"/gear/[id]": ["/gear/one"], "/gear": ["/gear?view=grid"]}
        self.assertEqual(
            self.smoke.find_pages(routes, examples),
            ["/", "/about", "/gear", "/gear?view=grid", "/gear/one"],
        )
        with self.assertRaisesRegex(self.smoke.Failed, r"address for /gear/\[id\]"):
            self.smoke.find_pages(routes, {})
        with self.assertRaisesRegex(self.smoke.Failed, "no page for: /gone"):
            self.smoke.find_pages(routes, examples | {"/gone": ["/gone"]})

    def test_focus_includes_variants_and_children_but_not_siblings(self):
        for path in ("/life", "/life?year=1", "/life/board"):
            self.assertTrue(self.smoke.page_matches(path, "/life"))
        self.assertFalse(self.smoke.page_matches("/lifeboat", "/life"))
        self.assertFalse(self.smoke.page_matches("/life", "/"))

    def test_no_matching_flows_does_not_pass_or_run_the_layout_suite(self):
        with (
            mock.patch.object(self.smoke.shutil, "which", lambda _: "browser"),
            mock.patch.object(self.smoke, "check_build"),
            mock.patch.object(
                self.smoke, "use", return_value={"count": 0, "problems": []}
            ) as use,
            mock.patch.object(self.smoke, "open_pages") as pages,
            mock.patch.object(sys, "argv", ["smoke", "--flow", "unknown"]),
            redirect_stderr(StringIO()) as err,
        ):
            self.assertEqual(self.smoke.main(), 2)
        self.assertEqual(use.call_count, 2)
        pages.assert_not_called()
        self.assertIn("No phone flow", err.getvalue())

    def test_an_old_or_missing_build_is_not_checked(self):
        self.page("")
        (self.web / "vite.config.ts").touch()
        with mock.patch.object(self.smoke, "WEB", self.web):
            with self.assertRaisesRegex(self.smoke.Failed, "no build"):
                self.smoke.check_build()
            (self.web / "build").mkdir()
            (self.web / "build/index.js").touch()
            self.smoke.check_build()
            later = time.time() + 60
            os.utime(self.web / "src/routes/+page.svelte", (later, later))
            with self.assertRaisesRegex(self.smoke.Failed, "newer than the build"):
                self.smoke.check_build()

    def test_without_the_browser_it_fails(self):
        with (
            mock.patch.object(self.smoke.shutil, "which", lambda _: None),
            mock.patch.object(sys, "argv", ["smoke"]),
            redirect_stderr(StringIO()) as err,
        ):
            self.assertEqual(self.smoke.main(), 2)
        self.assertIn("playwright-cli is not installed", err.getvalue())

    def test_a_problem_is_one_line_with_its_views(self):
        found = [{"path": "/", "view": v, "problem": "wide"} for v in ("b", "a", "b")]
        self.assertEqual(self.smoke.describe(found), "/: wide (a, b)")


class PushTests(unittest.TestCase):
    def setUp(self):
        self.push = load("push-snapshots")
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.file = Path(folder.name) / "stack.json"
        self.file.write_text('{"schema_version": 1}')
        self.requests = requests = []
        self.answer = answer = {"code": 200, "headers": {}, "body": b"{}"}
        self.waiting = waiting = []
        self.steps = steps = []
        self.texts = texts = []
        self.entries = entries = []

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_PUT(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                requests.append((self.path, self.headers["X-Sjel"], body))
                self.send_response(answer["code"])
                for name, value in answer["headers"].items():
                    self.send_header(name, value)
                self.send_header("Content-Length", str(len(answer["body"])))
                self.end_headers()
                self.wfile.write(answer["body"])

            do_POST = do_PUT

            def do_GET(self):
                body = json.dumps(
                    {"requests": []}
                    if self.path == "/api/reading/metadata"
                    else {
                        "schema": 1,
                        "answers": waiting,
                        "steps": steps,
                        "texts": texts,
                        "entries": entries,
                    }
                ).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, args=(0.01,), daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.url = f"http://127.0.0.1:{server.server_port}"

    def test_reading_only_requests_the_public_repository_by_name(self):
        key = "github:example/alpha"
        with mock.patch.object(self.push.urllib.request, "build_opener") as build:
            for bad in [
                "github:example/..",
                key + "?token=a",
                key + "/file",
                "url:https://example.org",
            ]:
                self.assertIsNone(self.push.repository_details(bad))
            build.assert_not_called()
            opened = build.return_value.open
            read = opened.return_value.__enter__.return_value.read
            data = {
                "full_name": "Example/Alpha",
                "private": False,
                "archived": False,
                "language": "Rust",
            }
            read.return_value = json.dumps(data).encode()
            self.assertEqual(self.push.repository_details(key)["language"], "Rust")
            build.assert_called_once_with(self.push.NoRedirect)
            self.assertEqual(
                opened.call_args.args[0].full_url,
                "https://api.github.com/repos/example/alpha",
            )
            read.assert_called_once_with(256 * 1024)
            for change in [{"private": True}, {"full_name": "example/beta"}]:
                read.return_value = json.dumps(data | change).encode()
                self.assertIsNone(self.push.repository_details(key))
            opened.side_effect = TimeoutError()
            item = {"key": key, "request": "requested"}
            with mock.patch.object(
                self.push,
                "ask",
                side_effect=[(json.dumps({"requests": [item]}), ""), (b"", "")],
            ) as ask:
                self.assertEqual(self.push.main([self.url, "--reading"]), 0)
                self.assertEqual(
                    json.loads(ask.call_args.args[2]), item | {"info": None}
                )

    def test_the_file_is_sent_unchanged_with_the_write_header(self):
        self.assertEqual(self.push.push(self.url, "stack", self.file), "")
        self.assertEqual(
            self.requests, [("/api/snapshots/stack", "1", self.file.read_bytes())]
        )

    def test_a_refusal_and_a_missing_file_are_errors(self):
        self.answer.update(code=422, body=json.dumps({"error": "wrong shape"}).encode())
        self.assertIn("422: wrong shape", self.push.push(self.url, "stack", self.file))
        missing = self.file.with_name("none.json")
        self.assertIn("cannot read", self.push.push(self.url, "stack", missing))

    def answers_of(self, **outputs):
        """Stands in for the tools: each output belongs to a command that contains its key."""

        def run(command, **_):
            line = " ".join(command)
            found = next(v for k, v in outputs.items() if k in line)
            return mock.Mock(stdout=json.dumps(found).encode())

        return mock.patch.object(self.push.subprocess, "run", run)

    def test_storage_sends_names_and_sizes_without_paths(self):
        report = {
            "items": [
                {
                    "name": "Caches",
                    "bytes": 5,
                    "kind": "Rebuildable",
                    "path": "/secret",
                },
                {"name": "Photos", "bytes": 3, "kind": "Personal data", "path": "/p"},
            ],
            "changes": {"entries": [{"name": "Caches", "bytes": 2, "path": "/secret"}]},
            "volumeFree": 10,
            "volumeCapacity": 20,
        }
        with self.answers_of(storage=report):
            self.assertEqual(self.push.push_storage(self.url), "")
        path, _, body = self.requests[0]
        sent = json.loads(body)
        self.assertEqual(path, "/api/snapshots/storage")
        self.assertEqual(
            [(r["label"], r["bytes"], r["delta_bytes"]) for r in sent["rows"]],
            [("Caches", 5, 2), ("Photos", 3, None)],
        )
        self.assertEqual((sent["free_bytes"], sent["total_bytes"]), (10, 20))
        self.assertNotIn(b"/secret", body)

    def test_machine_leaves_out_commands_paths_and_process_ids(self):
        service = {"title": "Job", "label": "x.job", "command": "/secret", "pid": 4711}
        port = {"title": "Dev", "endpoints": ["127.0.0.1:1"], "path": "/secret"}
        with self.answers_of(
            services={"ports": [port], "services": [service]},
            brew={"formulae": [], "casks": []},
        ):
            self.assertEqual(self.push.push_machine(self.url), "")
        body = self.requests[0][2]
        self.assertEqual(json.loads(body)["services"][0]["label"], "x.job")
        for private in (b"/secret", b"4711"):
            self.assertNotIn(private, body)

    def test_finance_is_sent_only_when_asked(self):
        (self.file.parent / "web-url").write_text(f"{self.url}\n")
        self.assertEqual(self.run_main()[0], 0)
        self.assertNotIn("/api/snapshots/finance", [r[0] for r in self.requests])

    def test_finance_is_sent_again_only_after_a_change(self):
        figures = {"total_eur": "1.00"}

        def run(command, **_):
            if figures["total_eur"] is None and "plan" in command:
                raise OSError
            if "broker-returns" in command:
                return mock.Mock(stdout=b'{"points":[]}')
            if "targets" in command:
                report = {
                    "as_of": "2030-01-02",
                    "securities_eur": "120",
                    "unmapped_pct": "0",
                    "drift_pp": "2",
                    "classes": [
                        dict.fromkeys(("name", "target_pct", "actual_pct", "drift_pp"))
                        | {"name": "Funds", "extra": "omit"}
                    ],
                    "cost": dict.fromkeys(
                        ("known_pct", "known_annual_eur", "weighted_pct")
                    ),
                    "depends": dict.fromkeys(
                        ("sector", "region", "currency"),
                        {
                            "unknown_pct": "0.0",
                            "rows": [
                                {
                                    "name": "x",
                                    "exposure_pct": "9",
                                    "isins": ["XX1"],
                                    "more": "omit",
                                }
                            ],
                        },
                    ),
                    "holdings": ["omit"],
                }
                return mock.Mock(stdout=json.dumps(report).encode())
            if "--months" in command:
                month = dict.fromkeys(self.push.YEAR, 1) | {"salary": "omit"}
                report = {"cash_flow": {"months": [month]}}
                return mock.Mock(stdout=json.dumps(report).encode())
            return mock.Mock(stdout=json.dumps(figures).encode())

        sent = self.file.parent / "state/sent"
        with (
            mock.patch.object(self.push.subprocess, "run", run),
            mock.patch.object(self.push, "FINANCE_SENT", sent),
        ):
            check = lambda: self.push.push_finance(self.url, always=False)  # noqa: E731
            self.assertEqual(check(), ("sent", ""))
            body = self.requests[-1][2]
            self.assertEqual(json.loads(body)["allocation"]["drift_pp"], "2")
            self.assertEqual(json.loads(body)["broker_returns"], {"points": []})
            self.assertEqual(
                json.loads(body)["allocation"]["depends"]["region"]["rows"],
                [{"name": "x", "exposure_pct": "9", "isins": ["XX1"]}],
            )
            for part in ("rules", "month", "sales", "themes"):
                self.assertEqual(json.loads(body)[part], figures)
            self.assertEqual(
                json.loads(body)["year"], [dict.fromkeys(self.push.YEAR, 1)]
            )
            self.assertNotIn(b"omit", body)
            self.assertEqual(check(), ("unchanged", ""))
            figures["total_eur"] = "2.00"
            self.answer.update(code=500)
            self.assertIn("500", check()[1])
            self.answer.update(code=200)
            self.assertEqual(check(), ("sent", ""), "a failed upload is tried again")
            self.assertEqual(self.push.push_finance(self.url), ("sent", ""))
            requests = len(self.requests)
            figures["total_eur"] = None
            self.assertIn("cannot read plan", check()[1])
            self.assertEqual(len(self.requests), requests, "a gap replaces nothing")

    def test_a_price_service_that_fails_stops_no_upload(self):
        self.file.with_name("web-url").write_text(self.url)
        self.file.with_name("finance-on-web").touch()
        for error in (OSError, self.push.subprocess.TimeoutExpired("x", 1)):
            with mock.patch.object(
                self.push, "push_finance", return_value=("sent", "")
            ) as send:
                with mock.patch.object(self.push.subprocess, "run", side_effect=error):
                    self.push.refresh_themes()
                self.assertEqual(self.run_main(self.url, "--refresh")[0], 0)
                send.assert_called_once()

    def test_a_redirect_is_not_followed(self):
        self.answer.update(code=307, headers={"Location": f"{self.url}/other"})
        self.assertIn("307", self.push.push(self.url, "stack", self.file))
        self.assertEqual(len(self.requests), 1)

    def test_only_https_or_localhost(self):
        self.assertEqual(
            self.push.base_url("https://node.example:8443/"),
            "https://node.example:8443",
        )
        for url in ("http://node.example", "node.example", "ftp://127.0.0.1"):
            with self.assertRaises(self.push.argparse.ArgumentTypeError):
                self.push.base_url(url)

    def run_main(self, *args, runs=None):
        """Runs the command with one folder for all three files. `runs` stands in for the tools."""
        for name in ("decisions", "stack", "stars"):
            (self.file.parent / f"{name}.json").write_text("{}")
        with (
            mock.patch.object(self.push, "DEFAULT_SECURITY_DIR", self.file.parent),
            mock.patch.object(self.push, "STATE", self.file.parent),
            mock.patch.object(self.push, "GATES", self.file.parent / "gates.jsonl"),
            mock.patch.object(self.push, "URL_FILE", self.file.parent / "web-url"),
            mock.patch.object(self.push, "WEB_BACKUP", self.file.parent / "web-backup"),
            mock.patch.object(
                self.push, "VAULT_BACKUP", self.file.parent / "vault-backup"
            ),
            mock.patch.object(
                self.push, "ATLAS_SETTING", self.file.parent / "atlas-folder"
            ),
            mock.patch.object(
                self.push, "TEMPLATES", self.file.parent / "templates.toml"
            ),
            mock.patch.object(
                self.push, "PROJECTS_SETTING", self.file.parent / "project-folders"
            ),
            mock.patch.object(
                self.push, "JOURNAL_SETTING", self.file.parent / "journal-folder"
            ),
            mock.patch.object(
                self.push, "STUDIO_SETTING", self.file.parent / "studio-folder"
            ),
            mock.patch.object(
                self.push, "FINANCE_SETTING", self.file.parent / "finance-on-web"
            ),
            mock.patch.object(self.push.subprocess, "run", runs or mock.Mock()),
            redirect_stdout(StringIO()),
            redirect_stderr(StringIO()) as err,
        ):
            return self.push.main(list(args)), err.getvalue()

    def test_daily_capture_is_local_and_separately_opted_in(self):
        self.file.with_name("web-url").write_text(self.url)
        with mock.patch.object(
            self.push, "capture_finance", return_value=""
        ) as capture:
            self.assertEqual(self.run_main("--refresh"), (0, ""))
            self.file.with_name("finance-daily").touch()
            self.assertEqual(self.run_main(self.url, "--refresh"), (0, ""))
            self.assertEqual(self.run_main(), (0, ""))
            capture.assert_not_called()
            self.assertEqual(self.run_main("--refresh"), (0, ""))
            capture.assert_called_once_with()
        self.assertNotIn("/api/snapshots/finance", [r[0] for r in self.requests])

    def test_daily_capture_fails_only_when_the_mac_needs_a_look(self):
        for state, code, error in (
            ("saved", 0, ""),
            ("waiting", 0, ""),
            ("check", 1, "Check finance/finance broker-daily on the Mac."),
            ("login", 1, "Run sc login --local-read-only in your terminal."),
        ):
            run = mock.Mock(returncode=code, stdout=json.dumps({"state": state}))
            with mock.patch.object(self.push.subprocess, "run", return_value=run):
                self.assertEqual(self.push.capture_finance(), error)

    def test_films_only_on_opted_in_refresh_to_the_configured_server(self):
        self.file.with_name("web-url").write_text(self.url)
        with mock.patch.object(self.push, "push_films", return_value="") as send:
            self.assertEqual(self.run_main("--refresh"), (0, ""))
            self.file.with_name("film-on-web").touch()
            self.assertEqual(self.run_main(self.url, "--refresh"), (0, ""))
            self.assertEqual(self.run_main(), (0, ""))
            send.assert_not_called()
            self.assertEqual(self.run_main("--refresh"), (0, ""))
            send.assert_called_once_with()

    def test_backups_send_only_times_and_leave_out_one_that_does_not_answer(self):
        today = self.push.datetime.now().astimezone().replace(microsecond=0)
        old = today - self.push.timedelta(days=100)
        times = [at.astimezone().isoformat() for at in (old, today)]
        web = {"checked": times[1], "runs": times}

        def run(command, **_):
            if "pull-backup" in command[0]:
                return mock.Mock(stdout=json.dumps(web).encode())
            raise OSError

        for name in ("web-backup", "vault-backup"):
            self.file.with_name(name).touch()
        code, error = self.run_main(
            self.url, "--refresh", runs=mock.Mock(side_effect=run)
        )
        self.assertEqual(code, 1)
        self.assertIn("backups: no answer from Vault\n", error)
        sent = [json.loads(r[2]) for r in self.requests if r[0].endswith("/backups")]
        self.assertEqual(
            sent[0]["backups"],
            [
                {
                    "name": "Web app",
                    "since": times[0],
                    "checked": times[1],
                    "runs": times[1:],
                }
            ],
        )

    def test_nightly_omits_paths_and_test_output_and_skips_partial_runs(self):
        full = {
            "at": "2031-02-01T04:05:06+00:00",
            "mode": "--all",
            "folder": "path",
            "checks": {
                "app": {"status": 0},
                "web": {"status": 1, "tests": ["details"]},
            },
        }
        runs = [full, {**full, "mode": "--changed", "checks": {"web": {"status": 0}}}]
        self.file.with_name("gates.jsonl").write_text("\n".join(map(json.dumps, runs)))
        self.assertEqual(self.run_main(self.url, "--refresh"), (0, ""))
        path, _, body = self.requests[-1]
        self.assertEqual(path, "/api/snapshots/nightly")
        self.assertEqual(
            json.loads(body),
            {
                "schema_version": 1,
                "generated": self.push.datetime.fromisoformat(full["at"])
                .astimezone()
                .isoformat(),
                "failed": ["web"],
            },
        )

    def test_text_without_a_step_also_reaches_the_mac(self):
        (self.file.parent / "project-folders").write_text("Projects = ~/none\n")
        self.texts.append({"note": "Projects/A", "id": "a", "was": "", "body": "Plan"})
        done = mock.Mock(
            stdout=b'{"settled":[],"texts":[{"note":"Projects/A","id":"a"}]}'
        )
        runs = mock.Mock(side_effect=[done, mock.Mock(stdout=b'{"notes":[]}')])
        self.assertEqual(self.run_main(self.url, runs=runs), (0, ""))
        self.assertEqual(
            json.loads(runs.call_args_list[0].kwargs["input"])["texts"], self.texts
        )
        self.assertEqual(
            self.requests[-1], ("/api/projects/next/settle", "1", done.stdout)
        )

    def test_the_journal_is_opt_in_and_an_entry_is_settled_after_the_new_journal(self):
        (self.file.parent / "journal-folder").write_text("~/none\n")
        notes = mock.Mock(stdout=b'{"notes":[1]}')
        idle = mock.Mock(return_value=notes)
        self.assertEqual(self.run_main(self.url, runs=idle), (0, ""))
        self.assertEqual(idle.call_args.args[0][-1], "--sync")
        self.assertEqual(self.requests[-1][0], "/api/snapshots/journal")
        self.entries += [{"id": "a", "text": "Private"}, {"id": "b", "text": "Words"}]
        done = mock.Mock(stdout=b'{"entries":["a"],"texts":[]}')
        runs = mock.Mock(side_effect=[done, notes])
        code, err = self.run_main(self.url, runs=runs)
        self.assertEqual(code, 1)
        self.assertEqual(
            err, "journal: 1 entries not written, the next run tries again\n"
        )
        self.assertEqual(
            json.loads(runs.call_args_list[0].kwargs["input"])["entries"], self.entries
        )
        self.assertEqual(
            [(path, body) for path, _, body in self.requests[-2:]],
            [
                ("/api/snapshots/journal", notes.stdout),
                ("/api/journal/settle", done.stdout),
            ],
        )
        # When the journal does not arrive, the app keeps the entry and the next run settles it.
        self.requests.clear()
        runs.side_effect = [done, OSError()]
        self.assertEqual(self.run_main(self.url, runs=runs)[0], 1)
        self.assertFalse([p for p, _, _ in self.requests if "journal" in p])

    def test_the_studio_is_opt_in_and_a_broken_plan_sends_nothing(self):
        runs = mock.Mock(return_value=mock.Mock(stdout=b'{"next":"x"}'))
        self.assertEqual(self.run_main(self.url, runs=runs), (0, ""))
        self.assertFalse([p for p, _, _ in self.requests if "studio" in p])
        (self.file.parent / "studio-folder").write_text("~/none\n")
        self.assertEqual(self.run_main(self.url, runs=runs), (0, ""))
        self.assertEqual(self.requests[-1][0], "/api/snapshots/studio")
        self.requests.clear()
        code, err = self.run_main(self.url, runs=mock.Mock(side_effect=OSError()))
        self.assertEqual(code, 1)
        self.assertIn("studio: cannot read the plan", err)
        self.assertFalse([p for p, _, _ in self.requests if "studio" in p])

    def test_refresh_makes_the_stack_each_time_and_old_stars_only(self):
        (self.file.parent / "web-url").write_text(f"{self.url}\n")
        runs = mock.Mock()
        self.assertEqual(self.run_main("--refresh", runs=runs), (0, ""))
        made = [call.args[0][-1] for call in runs.call_args_list]
        self.assertEqual(made, ["stack.py"])
        self.assertEqual(len(self.requests), 3)
        stars = self.file.with_name("stars.json")
        os.utime(stars, (0, 0))
        with mock.patch.object(self.push.subprocess, "run", runs):
            self.assertEqual(self.push.refresh("stars", stars), "")
        self.assertEqual(runs.call_args.args[0][-1], "stars.py")

    def test_the_atlas_is_sent_as_text_in_the_order_of_its_files(self):
        folder = self.file.parent / "atlas"
        folder.mkdir()
        (self.file.parent / "atlas-folder").write_text(f"{folder}\n")
        self.assertEqual(self.run_main(self.url)[0], 1)
        (folder / "2.yaml").write_text("flows: []\n")
        (folder / "1.yaml").write_text("things: []\n")
        self.assertEqual(self.run_main(self.url), (0, ""))
        path, _, body = self.requests[-1]
        self.assertEqual(path, "/api/snapshots/atlas")
        files = [(f["name"], f["content"]) for f in json.loads(body)["files"]]
        self.assertEqual(files, [("1.yaml", "things: []\n"), ("2.yaml", "flows: []\n")])

    def test_templates_are_sent_when_the_list_exists(self):
        self.assertEqual(self.run_main(self.url), (0, ""))
        self.assertNotIn("/api/snapshots/templates", [p for p, _, _ in self.requests])
        rows = self.file.with_name("templates.toml")
        rows.write_text('[[template]]\nname = "Site starter"\nuses = ["Beta"]\n')
        self.assertEqual(self.run_main(self.url), (0, ""))
        path, _, body = self.requests[-1]
        self.assertEqual(path, "/api/snapshots/templates")
        sent = [{"name": "Site starter", "uses": ["Beta"]}]
        self.assertEqual(json.loads(body)["templates"], sent)
        # An empty list removes the templates from the app.
        rows.write_text("# none\n")
        self.assertEqual(self.run_main(self.url), (0, ""))
        self.assertEqual(json.loads(self.requests[-1][2])["templates"], [])

    def test_a_wrong_list_of_templates_is_not_sent(self):
        rows = self.file.with_name("templates.toml")
        for content, reason in (
            ("[[template]", "cannot read templates.toml"),
            ('[[templates]]\nname = "A"\n', "can only have [[template]]"),
            ("[[template]]\nname = 2030-01-01\n", "can only have texts"),
        ):
            self.requests.clear()
            rows.write_text(content)
            code, err = self.run_main(self.url)
            self.assertEqual((code, len(self.requests)), (1, 3))
            self.assertIn(reason, err)

    def test_a_new_snapshot_waits_for_the_web_release(self):
        self.answer.update(
            code=404, body=b'{"error": "There is no snapshot \\"templates\\"."}'
        )
        self.assertEqual(self.push.send_new(self.url, "templates", b"{}"), "")
        self.assertIn("404", self.push.send_new(self.url, "other", b"{}"))

    def test_project_notes_are_sent_only_after_a_successful_read(self):
        (self.file.parent / "project-folders").write_text("Projects = ~/none\n")
        runs = mock.Mock(return_value=mock.Mock(stdout=b'{"notes":[]}'))
        self.assertEqual(self.run_main(self.url, runs=runs), (0, ""))
        self.assertEqual(
            self.requests[-1], ("/api/snapshots/notes", "1", b'{"notes":[]}')
        )
        self.requests.clear()
        runs.side_effect = OSError()
        code, err = self.run_main(self.url, runs=runs)
        self.assertEqual((code, len(self.requests)), (1, 3))
        self.assertIn("Run web/notes.ts", err)

    def test_next_steps_are_written_first_and_settled_after_the_new_notes(self):
        (self.file.parent / "project-folders").write_text("Projects = ~/none\n")
        self.steps.append({"note": "Projects/A", "was": "", "next": "Go"})
        done = mock.Mock(stdout=b'{"settled":[{"note":"Projects/A","next":"Go"}]}')
        runs = mock.Mock(side_effect=[done, mock.Mock(stdout=b'{"notes":[]}')])
        self.assertEqual(self.run_main(self.url, runs=runs), (0, ""))
        write = runs.call_args_list[0]
        self.assertEqual(write.args[0][-1], "--write")
        self.assertEqual(json.loads(write.kwargs["input"])["steps"], self.steps)
        self.assertEqual(
            [(path, body) for path, _, body in self.requests[-2:]],
            [
                ("/api/snapshots/notes", b'{"notes":[]}'),
                ("/api/projects/next/settle", done.stdout),
            ],
        )
        # When the notes do not arrive, the app keeps the step and the next run settles it.
        self.requests.clear()
        runs.side_effect = [done, OSError()]
        self.assertEqual(self.run_main(self.url, runs=runs)[0], 1)
        self.assertFalse([p for p, _, _ in self.requests if "settle" in p])

    def test_task_headers_are_opt_in_and_sent_only_after_a_successful_read(self):
        runs = mock.Mock(
            return_value=mock.Mock(stdout=b'{"schema_version":1,"tasks":[]}')
        )
        self.assertEqual(
            self.run_main(self.url, "--tasks-from", str(self.file.parent), runs=runs),
            (0, ""),
        )
        self.assertEqual(
            self.requests[-1], ("/api/snapshots/tasks", "1", runs.return_value.stdout)
        )
        self.requests.clear()
        runs.side_effect = OSError()
        self.assertEqual(
            self.run_main(self.url, "--tasks-from", str(self.file.parent), runs=runs)[
                0
            ],
            1,
        )
        self.assertEqual(len(self.requests), 3)

    def test_answers_are_applied_first_and_settled_after_the_new_list(self):
        given = {"id": "a", "evidence": "e", "answer": "confirm"}
        self.waiting += [given, given | {"id": "b"}, given | {"id": "c"}]
        runs = mock.Mock(
            side_effect=[
                mock.Mock(stdout=b'{"outcome": "applied"}'),
                mock.Mock(stdout=b'{"outcome": "refused", "problem": "It changed."}'),
                self.push.subprocess.TimeoutExpired("uv", 1),
            ]
        )
        code, err = self.run_main(self.url, runs=runs)
        self.assertEqual(code, 1)
        self.assertIn("1 not applied", err)
        self.assertIn("--answer=confirm", runs.call_args_list[0].args[0])
        self.assertEqual(
            [path for path, _, _ in self.requests[:2]],
            ["/api/snapshots/decisions", "/api/decisions/answers/settle"],
        )
        self.assertEqual(
            json.loads(self.requests[1][2])["settled"],
            [
                {"id": "a", "evidence": "e"},
                {"id": "b", "evidence": "e", "problem": "It changed."},
            ],
        )

    def test_nothing_is_settled_when_the_new_list_did_not_arrive(self):
        self.waiting.append({"id": "a", "evidence": "e", "answer": "confirm"})
        self.answer.update(code=422)
        runs = mock.Mock(return_value=mock.Mock(stdout=b'{"outcome": "applied"}'))
        self.assertEqual(self.run_main(self.url, runs=runs)[0], 1)
        self.assertFalse([p for p, _, _ in self.requests if "settle" in p])

    def test_a_failed_refresh_still_sends_the_last_file(self):
        runs = mock.Mock(side_effect=self.push.subprocess.TimeoutExpired("uv", 1))
        code, err = self.run_main(self.url, "--refresh", runs=runs)
        self.assertEqual((code, len(self.requests)), (1, 3))
        self.assertIn("stack: not refreshed (TimeoutExpired)", err)

    def test_without_an_address_it_stops(self):
        with self.assertRaises(SystemExit):
            self.run_main()
        self.assertEqual(self.requests, [])


class LoadTripsTests(unittest.TestCase):
    def setUp(self):
        self.load = load("load-trips")
        self.trips = trips = {}
        self.broken = broken = []

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                trip = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                known = trip["id"] in trips
                code = 422 if broken else 409 if known else 200
                if code == 200 and (self.path, self.headers["X-Sjel"]) == (
                    "/api/trips",
                    "1",
                ):
                    trips[trip["id"]] = trip
                body = b'{"error": "no"}'
                self.send_response(code)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, args=(0.01,), daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.url = f"http://127.0.0.1:{server.server_port}"

    def run_main(self, *args):
        with redirect_stdout(StringIO()) as out, redirect_stderr(StringIO()) as err:
            return self.load.main([self.url, *args]), out.getvalue(), err.getvalue()

    def test_the_samples_load_once(self):
        self.assertEqual(self.run_main()[0], 0)
        self.assertEqual(
            [trip["title"] for trip in self.trips.values()],
            ["China", "Kyrgyzstan", "Copenhagen"],
        )
        for trip in self.trips.values():
            self.assertIsNone(trip["start"])
            self.assertTrue(trip["operations"][0]["changes"]["sample"])
        before = dict(self.trips)
        code, out, _ = self.run_main()
        self.assertEqual((code, out.count("not created")), (0, 3))
        self.assertEqual(self.trips, before)

    def test_a_refusal_is_an_error(self):
        self.broken.append(True)
        code, _, err = self.run_main()
        self.assertEqual((code, err.count("422: no")), (1, 3))

    def test_a_trip_without_an_id_is_not_sent(self):
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "trips.json"
            file.write_text('[{"title": "A"}]')
            with self.assertRaises(SystemExit):
                self.run_main("--file", str(file))
        self.assertEqual(self.trips, {})


if __name__ == "__main__":
    unittest.main()


class FilmIndexTests(unittest.TestCase):
    location = """[[location]]
project = "2030-07 West"
name = "Glass Bay"
lat = 3.14159
lon = 12.987
source = "event"
"""

    def test_only_rounded_locations_and_project_metadata_leave_the_mac(self):
        index = load("send-films")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            name = "2030-06 Harbour"
            folder = root / "2030" / name / "_film"
            folder.mkdir(parents=True)
            with self.assertRaises(ValueError):
                index.catalogue(root, root)
            clips = {
                "private.mov": {"lat": 3.14159, "lon": 12.987},
                "bad": {"lat": 92, "lon": 3},
            }
            (folder / "scan.json").write_text(json.dumps({"clips": clips}))
            first = index.catalogue(root, root)["films"][0]
            self.assertEqual(first["points"], [{"lat": 3.1, "lon": 13.0}])
            self.assertNotIn("private", str(first))
            self.assertEqual(first["status"], "Project")
            (root / (name + ".mp4")).touch()
            last = index.catalogue(root, root)["films"][0]
            self.assertEqual(last["status"], "Delivered")
            self.assertEqual(first["id"], last["id"])

    def test_configured_locations_share_areas_and_keep_evidence_separate(self):
        index = load("send-films")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name in ("2030-07 West", "2030-08 East"):
                (root / name).mkdir()
                (root / (name + ".mp4")).touch()
            path = root / "locations.toml"
            item = self.location
            entries = [
                item,
                item.replace("Glass Bay", "Stone Hill").replace("event", "landmark"),
                item.replace("07 West", "08 East").replace("event", "notes"),
            ]
            path.write_text("".join(entries))
            films = index.catalogue(root, root, locations=path)["films"]
            self.assertEqual([len(f["locations"]) for f in films], [2, 1])
            bay = films[1]["locations"][0]
            self.assertEqual((bay["lat"], bay["lon"]), (3.14, 12.99))
            self.assertIn({**bay, "source": "event"}, films[0]["locations"])
            self.assertEqual(films[0]["points"] + films[0]["maps"], [])
            self.assertNotIn("2030-07 West", str(films))
            path.write_text("".join(reversed(entries)))
            self.assertEqual(
                index.catalogue(root, root, locations=path)["films"], films
            )
            for bad in (
                item.replace("event", "private text"),
                item.replace("2030-07 West", "West"),
                item.replace("3.14159", "nan"),
                item.replace("12.987", "181"),
                item + item,
                item + 'private = "text"',
            ):
                path.write_text(bad)
                with self.assertRaises(ValueError):
                    index.catalogue(root, root, locations=path)

    def test_only_default_folders_and_server_use_locations(self):
        index = load("send-films")
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / "config.toml"
            config.write_text(f'films = "{tmp}"\ndelivery = "{tmp}"')
            with (
                mock.patch.object(index, "SETTINGS", config),
                mock.patch.object(index, "choose_url"),
                mock.patch.object(index, "refresh") as send,
            ):
                for args in ([], [tmp, tmp], ["--url", "https://example.com"]):
                    with mock.patch.object(
                        sys, "argv", ["send-films", "--send", *args]
                    ):
                        index.main()
                    self.assertEqual(
                        send.call_args.args[-1], None if args else index.LOCATIONS
                    )

    def test_scheduled_refresh_detects_location_changes_and_guards_against_loss(self):
        index = load("send-films")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            folder = root / "2030-07 West"
            folder.mkdir()
            (root / (folder.name + ".mp4")).touch()
            path, state = root / "locations.toml", root / "state"
            current = {"nodes": [], "links": []}
            with (
                mock.patch.object(index, "enrich"),
                mock.patch.object(index, "summary"),
                mock.patch.object(index, "call") as call,
                redirect_stdout(StringIO()),
            ):
                for source in ("event", "notes"):
                    path.write_text(self.location.replace("event", source))
                    call.side_effect = [{"trips": []}, current, {}]
                    index.refresh("", root, root, state, True, path)
                    self.assertEqual(call.call_args.args[-1], "PUT")
                    previous = json.loads(state.read_text())
                    current["filmDate"] = previous["sent"]
                call.reset_mock()
                path.unlink()
                with self.assertRaisesRegex(ValueError, "missing"):
                    index.refresh("", root, root, state, True, path)
                call.assert_not_called()
                self.assertEqual(json.loads(state.read_text()), previous)
                from_id, to = previous["locations"][0]
                current["links"] = [
                    {"from": from_id, "to": to, "relation": "destination"}
                ]
                with self.assertRaisesRegex(ValueError, "missing"):
                    index.guard(index.catalogue(root, root), current)

    def test_metadata_cache_and_plan_areas(self):
        index = load("send-films")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            folder = root / "2030-07 West"
            edit = folder / "_film"
            edit.mkdir(parents=True)
            clip = folder / "test.mov"
            clip.touch()
            for v in [1, 2]:
                (edit / f"Edit V{v}.json").write_text(
                    json.dumps({"shots": [], "place": [v, 3]})
                )
            row = {
                "SourceFile": str(clip.resolve()),
                "GPSLatitude": 3.166,
                "GPSLongitude": -0.01,
            }
            cache = {}
            with mock.patch.object(
                index.subprocess,
                "run",
                return_value=mock.Mock(stdout=json.dumps([row])),
            ) as exif:
                for _ in range(2):
                    film = index.catalogue(root, root, cache)["films"][0]
                    self.assertEqual(film["status"], "Footage")
                    self.assertEqual(film["points"], [{"lat": 3.2, "lon": 0}])
                    self.assertEqual(film["maps"], [{"lat": 2, "lon": 3}])
                exif.assert_called_once()
                self.assertNotIn(str(clip), str(cache))
                clip.write_bytes(b"edited")
                index.catalogue(root, root, cache)
                self.assertEqual(exif.call_count, 2)

    def test_scheduled_refresh_only_remembers_completed_uploads(self):
        index = load("send-films")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            state = root / "state"
            folder = root / "2031-02 Coast"
            folder.mkdir()
            (folder / "a.mp4").touch()
            current = {"nodes": [], "links": []}
            with (
                mock.patch.object(index, "metadata", return_value=set()),
                mock.patch.object(index, "enrich"),
                mock.patch.object(index, "summary"),
                mock.patch.object(index, "call") as call,
                redirect_stdout(StringIO()),
            ):
                call.side_effect = [{"trips": []}, current, index.Failed("offline")]
                with self.assertRaises(index.Failed):
                    index.refresh("", root, root, state, True)
                self.assertFalse(state.exists())
                call.side_effect = [{"trips": []}, current, {}]
                index.refresh("", root, root, state, True)
                current["filmDate"] = json.loads(state.read_text())["sent"]
                call.side_effect = [{"trips": []}, current]
                index.refresh("", root, root, state, True)
                current["nodes"] = [
                    {"kind": "film", "id": "film:missing", "status": "Delivered"}
                ]
                with self.assertRaises(ValueError):
                    index.guard(index.catalogue(root, root), current)
                current.update(
                    nodes=[],
                    links=[
                        {
                            "from": "film:" + index.digest(folder.name),
                            "to": "footage:10,5",
                            "relation": "footage",
                        }
                    ],
                )
                with self.assertRaises(ValueError):
                    index.guard(index.catalogue(root, root), current)

    def test_locations_prefer_unambiguous_names_and_separate_nearby_cities(self):
        index = load("send-films")

        def city(i, name, n):
            return dict(
                geonameid=i,
                latitude=i,
                longitude=20,
                name=name,
                countrycode="ZZ",
                population=n,
            )

        cities = [
            city(1, "Port City", 500000),
            city(2, "West", 800000),
            city(3, "West", 600000),
            city(4, "Côté", 60000),
            city(5, "Hills", 30000),
        ]
        matches = index.directory(
            ["Port", "Cote", "West", "Island"],
            [(5, 20)],
            cities,
            [{"name": "Island", "ISO": {"alpha2": "YY"}, "latlng": [5, 8]}],
        )
        self.assertEqual(
            {d["id"]: d["terms"] for d in matches},
            {"1": ["port"], "4": ["cote"], "5": [], "country-YY": ["island"]},
        )
