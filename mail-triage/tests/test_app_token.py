"""Exercise the pipe from the Mac app with a stand-in for the Workspace CLI."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest import TestCase

from mail_triage import rules

MARKER = b"invented.session-token_1"
FAKE = """
import json
import os
import sys

token = os.getenv("GWSCLI_OAUTH_TOKEN")
with open("calls", "a") as log:
    print(sys.argv[2], file=log)
choice = sys.stdin.read()
if token != "invented.session-token_1" or token in str(sys.argv):
    sys.exit(4)
if sys.argv[2] == "update_message_labels" and os.getenv("APPROVED"):
    assert sys.argv[5:] == [os.environ["APPROVED"], "INBOX"]
    assert choice == "ALLOW_ONCE\\n"
elif choice:
    sys.exit(6)
if os.getenv("FAIL"):
    sys.exit("invalid_token " + token)
if os.getenv("ECHO"):
    print(json.dumps({"threads": [{"id": token}]}))
elif sys.argv[1:3] == ["gmail", "search_threads"]:
    assert sys.argv[3:] == ["--query", "in:inbox", "--pageSize", "1", "--view", "THREAD_VIEW_IDS_ONLY"]
    print('{"threads":[{"id":"thread"}]}')
elif sys.argv[1:3] == ["gmail", "get_thread"]:
    print(json.dumps({"messages": [{"id": "message", "labelIds": ["INBOX"], "sender": "test@example.org",
                                    "subject": "Lamp", "date": "2026-01-01T10:00:00Z"}]}))
elif sys.argv[2] not in ("update_message_labels", "untrash_message", "trash_message"):
    sys.exit(5)
"""


class AppTokenTests(TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        fake = self.home / "gwscli"
        fake.write_text(f"#!{sys.executable}\n" + FAKE)
        fake.chmod(0o700)
        config = self.home / ".config/sjel/mail-triage.json"
        config.parent.mkdir(parents=True)
        config.write_bytes(rules.EXAMPLE.read_bytes())

    def invoke(self, *args, data=MARKER, code=0, **env):
        done = subprocess.run(
            [
                sys.executable,
                "-c",
                "from mail_triage.cli import main; main()",
                *(["--gmail-token-stdin"] if data is not None else []),
                *args,
            ],
            cwd=self.home,
            env={
                "HOME": str(self.home),
                "PATH": str(self.home),
                "GWSCLI_OAUTH_TOKEN": "unrelated",
                **env,
            },
            input=data,
            capture_output=True,
            timeout=10,
        )
        self.assertNotIn(MARKER, done.stdout + done.stderr)
        self.assertEqual(done.returncode, code, done.stderr)
        path = self.home / "calls"
        calls = path.read_text().splitlines() if path.exists() else []
        path.unlink(missing_ok=True)
        return json.loads(done.stdout) if done.stdout else None, calls

    def test_check_does_not_consult_the_local_account(self):
        answer, calls = self.invoke("connection", "--check", data=MARKER + b"\n")
        self.assertEqual(answer, {"state": "connected", "account": None})
        self.assertEqual(calls, ["search_threads"])

    def test_token_reaches_workers_and_checked_writes(self):
        result, calls = self.invoke("queue", "--from-gmail", "1")
        self.assertEqual(calls, ["search_threads", "get_thread"])
        self.assertEqual(result["mails"][0]["subject"], "Lamp")
        result, calls = self.invoke(
            "apply", "archive", "--thread", "thread", "--message", "message"
        )
        self.assertEqual(calls, ["get_thread", "update_message_labels"])
        self.assertEqual(result["changed"], ["message"])

    def test_one_choice_per_explicit_inbox_change(self):
        target = ["--thread", "thread", "--message", "message", "--message", "message"]
        self.assertEqual(
            self.invoke(
                "apply", "archive", *target, "--approve-inbox-once", data=None, code=2
            ),
            (None, []),
        )
        for action, flag in (
            ("archive", "--removeLabelIds"),
            ("inbox", "--addLabelIds"),
        ):
            result, calls = self.invoke(
                "apply", action, *target, "--approve-inbox-once", APPROVED=flag
            )
            self.assertEqual(result, {"changed": ["message"], "error": None})
            self.assertEqual(calls.count("update_message_labels"), 1)
        for action in ("trash", "untrash"):
            self.assertEqual(
                self.invoke("apply", action, *target, "--approve-inbox-once", code=2),
                (None, []),
            )
            result, _ = self.invoke("apply", action, *target)
            self.assertEqual(result["changed"], ["message"])

    def test_errors_never_retry_under_the_cached_account(self):
        for mode, state in [("FAIL", "access"), ("ECHO", "failed")]:
            answer, calls = self.invoke("connection", "--check", **{mode: "1"})
            self.assertEqual(answer["state"], state)
            self.assertEqual(calls, ["search_threads"])

    def test_only_one_bounded_token_for_live_calls(self):
        for data in (
            b"",
            MARKER + b"\nother",
            MARKER + b" ",
            MARKER + b"\xff",
            MARKER * 400,
        ):
            answer, calls = self.invoke("connection", "--check", data=data, code=3)
            self.assertEqual(answer["error"]["kind"], "access")
            self.assertFalse(calls)
        for command in ("queue", "connection", "record"):
            self.assertEqual(self.invoke(command, code=2), (None, []))
