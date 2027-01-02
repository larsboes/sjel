"""web/push-activity with stand-ins for its commands, and a local server for the app and the nodes. Everything is invented."""

import json
import subprocess
import sys
import tempfile
import threading
import unittest
from contextlib import redirect_stderr, redirect_stdout
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from io import StringIO
from pathlib import Path
from unittest import mock

from test_trips import load

NOW = 1_900_000_000_000
MINUTE = 60_000
COMMIT = "a" * 40
# The first words of every command that the sender may run. Each one only reads.
READS = [
    ("agent-sessions", "--json", "--minutes"),
    ("launchctl", "list"),
    ("gh", "api", "--method", "GET"),
]
GIT_READS = {
    ("branch", "--show-current"),
    ("for-each-ref", "--sort=-creatordate"),
    ("log", "-1"),
    ("remote", "get-url"),
    ("rev-list", "--count"),
    ("rev-parse", "--path-format=absolute"),
    ("status", "--porcelain"),
    ("symbolic-ref", "--quiet"),
}


def only_reads(command):
    if command[:3] == ["git", "--no-optional-locks", "-C"]:
        return tuple(command[4:6]) in GIT_READS
    return any(tuple(command[: len(read)]) == read for read in READS)


class ActivityTests(unittest.TestCase):
    def setUp(self):
        self.tool = load("push-activity")
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.dev = self.root / "dev"
        for name in ("own/auto", "own/pond"):
            (self.dev / name / ".git").mkdir(parents=True)
        (self.root / "jobs").mkdir()
        (self.root / "schedules").mkdir()
        (self.root / "schedules/local.example.one.plist").touch()
        for name, value in {
            "DEFAULT_DEV_ROOT": self.dev,
            "APPS": self.root / "apps.json",
            "LAUNCH_AGENTS": self.root / "jobs",
            "SCHEDULES": self.root / "schedules",
            "STATE": self.root / "state/activity.json",
        }.items():
            self.enterContext(mock.patch.object(self.tool, name, value))
        self.enterContext(
            mock.patch.object(self.tool.time, "time", lambda: self.now / 1000)
        )
        self.now = NOW
        self.commands = []
        self.sessions = []
        self.git = {
            name: {
                "remote": "git@github.com:example/auto.git",
                "sha": COMMIT,
                "made": NOW - 60 * MINUTE,
                "changed": " M a\n?? b\n",
                "tags": "",
            }
            for name in ("own/auto", "own/pond")
        }
        self.git["own/pond"]["made"] = NOW - 31 * 24 * 60 * MINUTE
        self.runs = [self.check("success")]
        self.statuses = []
        self.releases = []
        self.broken = set()
        self.jobs = "PID\tStatus\tLabel\n-\t0\tcom.example.other\n"
        self.enterContext(mock.patch.object(self.tool.subprocess, "run", self.fake_run))
        # Each test has its own folders, so no answer of another one may stay.
        self.tool.main_repository.cache_clear()

    @staticmethod
    def check(conclusion, status="completed"):
        url = f"https://github.com/example/auto/runs/{conclusion}"
        return {"status": status, "conclusion": conclusion, "url": url}

    def fake_run(self, command, **options):
        self.commands.append(command)
        self.assertIs(options["stdin"], subprocess.DEVNULL)
        self.assertTrue(options["timeout"])
        name = next(
            (one for one in ("gh", "launchctl", "agent-sessions") if one == command[0]),
            "git",
        )
        answer = (
            None if name in self.broken else getattr(self, f"run_{name[:2]}")(command)
        )
        if answer is None:
            raise subprocess.CalledProcessError(1, command)
        return subprocess.CompletedProcess(command, 0, answer, "")

    def run_ag(self, _):
        return json.dumps(self.sessions)

    def run_la(self, _):
        return self.jobs

    def run_gh(self, command):
        path = next(part for part in command if part.startswith("repos/"))
        if "/releases" in path:
            return json.dumps(self.releases)
        rows = self.runs if "/check-runs" in path else self.statuses
        return "\n".join(json.dumps(row) for row in rows)

    def run_gi(self, command):
        folder, what, args = Path(command[3]), command[4], command[5:]
        if what == "rev-parse":
            # A worktree knows the .git of its main checkout.
            name = folder.name.removesuffix("-lane")
            return str(self.dev / "own" / name / ".git") + "\n"
        repo = self.git[folder.relative_to(self.dev).as_posix()]
        if what == "log":
            made = repo["made"] // 1000
            full = "%H" in args[1]
            return f"{repo['sha']}\0{made}\0Invented\n" if full else f"{made}\n"
        return {
            "symbolic-ref": "refs/remotes/origin/main\n" if repo["remote"] else None,
            "remote": repo["remote"] or None,
            "status": repo["changed"],
            "rev-list": "2\n",
            "branch": "main\n",
            "for-each-ref": repo["tags"],
        }[what]

    def session(self, **more):
        at = self.tool.datetime.fromtimestamp(NOW / 1000).astimezone().isoformat()
        return {
            "agent": "claude",
            "title": "Invented",
            "turn": "agent",
            "last_at": at,
            "live": True,
            "works_in": None,
        } | more

    def collect(self, state=None):
        return self.tool.collect({} if state is None else state, self.now)

    def asked(self):
        return sum(command[0] == "gh" for command in self.commands)

    def test_only_commands_that_read_are_run(self):
        self.sessions = [
            {"repo": str(self.dev / "own/auto"), "sessions": [self.session()]}
        ]
        self.collect()
        self.assertEqual([c for c in self.commands if not only_reads(c)], [])
        self.assertEqual(
            {command[0] for command in self.commands},
            {"agent-sessions", "gh", "git", "launchctl"},
        )
        for wrong in (
            ["git", "--no-optional-locks", "-C", "/x", "fetch", "origin"],
            ["git", "-C", "/x", "status", "--porcelain"],
            ["gh", "api", "--method", "POST", "repos/example/auto"],
            ["launchctl", "bootout", "gui/1/local.example.one"],
        ):
            self.assertFalse(only_reads(wrong))

    def test_a_repository_in_the_agreed_form(self):
        self.git["own/auto"]["tags"] = "1899990000 backup-2030-01\n1899980000 v1.2\n"
        body = self.collect()
        self.assertEqual(body["schema_version"], 1)
        self.assertEqual(body["problems"], [])
        # Nobody committed in own/pond for a month, and no agent is there.
        self.assertEqual(
            body["repos"],
            [
                {
                    "path": "own/auto",
                    "branch": "main",
                    "commit": {
                        "id": "aaaaaaa",
                        "subject": "Invented",
                        "at": NOW - 60 * MINUTE,
                    },
                    "changed": 2,
                    "ahead": 2,
                    "agents": [],
                    "checks": {
                        "state": "passed",
                        "commit": "aaaaaaa",
                        "at": NOW,
                        "url": f"https://github.com/example/auto/commit/{COMMIT}/checks",
                    },
                    "release": {
                        "name": "v1.2",
                        "at": 1_899_980_000_000,
                        "url": "https://github.com/example/auto/releases/tag/v1.2",
                    },
                }
            ],
        )

    def test_the_checks_are_asked_for_the_exact_commit(self):
        self.collect()
        paths = [
            c[4] if "--paginate" not in c else c[5]
            for c in self.commands
            if c[0] == "gh"
        ]
        self.assertTrue(all(COMMIT in path or "/releases" in path for path in paths))

    def test_a_newer_release_wins_over_a_tag(self):
        self.git["own/auto"]["tags"] = "1899980000 v1.2\n"
        self.releases = [
            {"name": "v1.3", "at": "2030-03-17T13:00:00Z", "url": "https://x.invalid"}
        ]
        self.assertEqual(self.collect()["repos"][0]["release"]["name"], "v1.3")

    def test_a_check_that_did_not_end_well_is_never_a_pass(self):
        for results, state in (
            (["success", "skipped", "neutral"], "passed"),
            (["success", "failure", "running"], "failed"),
            (["success", "running"], "running"),
            (["success", "cancelled"], "missing"),
            (["success", "stale"], "missing"),
            (["success", "something-new"], "missing"),
            (["skipped"], "missing"),
            ([], "missing"),
        ):
            with self.subTest(results):
                self.assertEqual(self.tool.verdict(results), state)

    def test_a_failure_links_to_the_run_and_a_status_counts_too(self):
        self.runs.append(self.check("failure"))
        checks = self.collect()["repos"][0]["checks"]
        self.assertEqual(checks["state"], "failed")
        self.assertTrue(checks["url"].endswith("/runs/failure"))
        self.runs.pop()
        self.statuses = [{"state": "pending", "url": None}]
        self.assertEqual(self.collect()["repos"][0]["checks"]["state"], "running")

    def test_github_is_asked_again_only_when_the_answer_can_differ(self):
        state = {}
        self.collect(state)
        first = self.asked()
        self.now += 29 * MINUTE
        self.collect(state)
        self.assertEqual(self.asked(), first)
        self.now += 2 * MINUTE
        self.collect(state)
        self.assertEqual(self.asked(), 2 * first)
        self.git["own/auto"]["sha"] = "b" * 40
        self.runs = [self.check(None, "in_progress")]
        for times in (3, 4):  # A check that runs is asked about at each run.
            self.assertEqual(
                self.collect(state)["repos"][0]["checks"]["state"], "running"
            )
            self.assertEqual(self.asked(), times * first)
        # Shortly after a push, GitHub has no checks yet.
        self.git["own/auto"] |= {"sha": "c" * 40, "made": self.now}
        self.runs = []
        self.collect(state)
        self.collect(state)
        self.assertEqual(self.asked(), 6 * first)

    def test_without_github_the_last_answer_stays_with_its_time_and_commit(self):
        state = {}
        self.collect(state)
        self.broken = {"gh"}
        self.now += 40 * MINUTE
        self.git["own/auto"]["sha"] = "b" * 40
        body = self.collect(state)
        self.assertEqual(body["problems"], ["GitHub: no answer for own/auto"])
        repo = body["repos"][0]
        self.assertEqual(repo["commit"]["id"], "bbbbbbb")
        self.assertEqual(
            (repo["checks"]["commit"], repo["checks"]["at"]), ("aaaaaaa", NOW)
        )

    def test_a_repository_elsewhere_has_no_checks_and_asks_nobody(self):
        self.git["own/auto"]["remote"] = ""
        repo = self.collect()["repos"][0]
        self.assertEqual((repo["checks"], repo["ahead"]), (None, 0))
        self.assertEqual(self.asked(), 0)

    def test_agents_in_a_worktree_belong_to_the_main_repository(self):
        lane = self.root / "auto-lane"
        lane.mkdir()
        self.sessions = [
            {
                "repo": str(lane),
                "sessions": [
                    self.session(title="  Two\n lines "),
                    self.session(turn=None),
                ],
            },
            {
                "repo": str(self.dev / "own/auto"),
                "sessions": [
                    self.session(
                        agent="pi", turn="yours", works_in=str(self.dev / "own/pond")
                    )
                ],
            },
        ]
        auto, pond = self.collect()["repos"]
        self.assertEqual(
            auto["agents"],
            [
                {
                    "agent": "claude",
                    "title": "Two lines",
                    "turn": "agent",
                    "live": True,
                    "at": NOW,
                }
            ],
        )
        # An agent shows a repository that nobody committed to for a month.
        self.assertEqual([one["agent"] for one in pond["agents"]], ["pi"])

    def test_each_source_fails_alone(self):
        self.broken = {"agent-sessions", "launchctl"}
        body = self.collect()
        self.assertEqual(len(body["problems"]), 2)
        self.assertEqual(body["repos"][0]["checks"]["state"], "passed")
        self.broken = {"git"}
        self.assertEqual(self.collect()["repos"], [])

    def test_jobs_have_short_names_and_their_last_result(self):
        for label in ("one", "gone", "self"):
            (self.root / f"jobs/local.example.{label}.plist").touch()
        (self.root / "jobs/com.example.other.plist").touch()
        self.jobs += (
            "-\t0\tlocal.example.one\n-\t-9\tlocal.example.two\n"
            "41\t0\tlocal.example.three\n42\t1\tlocal.example.self\n"
        )
        with mock.patch.dict(
            self.tool.os.environ, {"XPC_SERVICE_NAME": "local.example.self"}
        ):
            jobs = self.collect()["jobs"]
        self.assertEqual(
            [(one["name"], one["state"], one["exit"]) for one in jobs],
            [
                ("gone", "missing", None),
                ("one", "ok", 0),
                ("self", "failed", 1),
                ("three", "running", None),
                ("two", "failed", -9),
            ],
        )

    def serve(self, answers):
        """A local server. A path without an answer gives 404. It keeps what is sent to it."""
        sent = []

        class Handler(BaseHTTPRequestHandler):
            def reply(self, code, body=b"{}"):
                self.send_response(code)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                found = answers.get(self.path)
                self.reply(200 if found else 404, json.dumps(found or {}).encode())

            def do_PUT(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                sent.append((self.path, json.loads(body)))
                self.reply(answers.get("code", 200))

            def log_message(self, *args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, args=(0.01,), daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return f"http://127.0.0.1:{server.server_port}", sent

    def test_a_node_without_an_answer_is_off_only_on_demand(self):
        answers = {}
        url, _ = self.serve(answers)
        answers["/nodes.json"] = {
            "nodes": [
                {"name": "a", "status_url": f"{url}/a/status.json"},
                {"name": "b", "status_url": f"{url}/b/status.json"},
                {"name": "pc", "status_url": f"{url}/pc.json", "on_demand": True},
                {"name": "odd", "status_url": "file:///etc/hosts"},
            ]
        }
        answers["/a/status.json"] = {
            "generated": NOW // 1000,
            "alerts": [{"level": "warning", "text": "Warm"}],
            "failed_units": [],
            "services": [{"name": "web", "state": "active", "more": 1}],
        }
        node = {"name": "a", "status_url": f"{url}/status.json"}
        self.tool.APPS.write_text(json.dumps({"homelab": {"node": node}}))
        state = {}
        nodes = self.collect(state)["nodes"]
        self.assertEqual(
            nodes[0],
            {
                "name": "a",
                "state": "on",
                "on_demand": False,
                "generated": NOW,
                "alerts": 1,
                "failed": 0,
                "services": [{"name": "web", "state": "active"}],
            },
        )
        self.assertEqual(
            [n["state"] for n in nodes], ["on", "unknown", "off", "unknown"]
        )
        # Without the list, the last one still names every node.
        del answers["/nodes.json"]
        body = self.collect(state)
        self.assertEqual(body["problems"], ["Nodes: no list of the nodes"])
        self.assertEqual([n["name"] for n in body["nodes"]], ["a", "b", "pc", "odd"])

    def main(self, *args):
        with redirect_stdout(StringIO()) as out, redirect_stderr(StringIO()) as err:
            code = self.tool.main(list(args))
        return code, out.getvalue(), err.getvalue()

    def test_a_change_is_sent_at_once_and_the_same_only_after_a_while(self):
        answers = {}
        url, sent = self.serve(answers)
        self.main(url)
        self.now += 3 * MINUTE
        self.main(url)
        self.assertEqual([path for path, _ in sent], ["/api/snapshots/activity"])
        self.git["own/auto"]["changed"] = ""
        self.main(url)
        self.assertEqual(len(sent), 2)
        self.now += 10 * MINUTE
        self.main(url)
        self.assertEqual(len(sent), 3)
        # A refused one is not remembered as sent.
        answers["code"] = 503
        self.git["own/auto"]["changed"] = " M a\n"
        code, _, err = self.main(url)
        self.assertEqual((code, len(sent)), (1, 4))
        self.assertIn("activity: the app answered 503", err)
        answers["code"] = 200
        self.assertEqual(self.main(url)[0], 0)
        self.assertEqual(len(sent), 5)

    def test_print_sends_nothing(self):
        with mock.patch.object(self.tool.push, "send_new") as send:
            code, out, _ = self.main("--print")
        send.assert_not_called()
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["repos"][0]["path"], "own/auto")


if __name__ == "__main__":
    sys.exit(unittest.main())
