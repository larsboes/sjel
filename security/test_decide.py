"""Tests for security/decide and for the rules that settle a notice of the autopilot."""

from __future__ import annotations

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import contextlib
import importlib.util
import io
import json
import sys
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path
from unittest import mock

import autopilot

LOADER = SourceFileLoader("decide", str(Path(__file__).with_name("decide")))
decide = importlib.util.module_from_spec(
    importlib.util.spec_from_loader("decide", LOADER)
)
sys.dont_write_bytecode = True
LOADER.exec_module(decide)

RULE = {"target": "lamp", "package": "dom", "vuln": "CVE-1", "expires_at": "2999-01-01"}


def notice(key, **more):
    return {
        **autopilot.event(key, "watch", "action", key, "", "lamp"),
        "time": "2026-01-01T08:00:00",
        "seen": False,
        **more,
    }


class WatchRulesTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        update = {"kind": "security", "package": "dom", "current": "1", "latest": "2"}
        update |= {"severity": "high", "vuln": "CVE-1"}
        self.overview = {
            "projects": [
                {"name": "lamp", "path": folder.name, "policy": "watch"}
                | {"updates": [update]}
            ]
        }

    def watch(self, rules, alerts, checked=None):
        with mock.patch.multiple(
            autopilot,
            load_decision_memory=lambda: rules,
            dependabot_alerts=lambda _slug: alerts,
            _upstream_lockfile_changes=lambda *_a: ("", []),
            _github_slug=lambda _repo: "someone/lamp",
        ):
            events = autopilot.run_watch(self.overview, offline=False, checked=checked)
        return [e["key"] for e in events]

    @staticmethod
    def alert(cve, ghsa="GHSA-1"):
        return {"ghsa": ghsa, "cve": cve, "package": "dom", "severity": "high"}

    def test_a_rule_hides_the_advisory_from_both_sources(self):
        self.assertEqual(self.watch([RULE], [self.alert("CVE-1")]), [])

    def test_one_advisory_gives_one_notice(self):
        self.assertEqual(
            self.watch([], [self.alert("CVE-1"), self.alert("CVE-2", "GHSA-2")]),
            ["watch-vuln:lamp:dom:CVE-1", "watch-dependabot:lamp:GHSA-2"],
        )

    def test_an_expired_or_other_rule_hides_nothing(self):
        for rule in ({**RULE, "expires_at": "2020-01-01"}, {**RULE, "target": "desk"}):
            self.assertEqual(len(self.watch([rule], [])), 1)

    def test_only_a_complete_answer_resolves_an_old_notice(self):
        old = [notice("watch-vuln:lamp:x:CVE-9"), notice("watch-dependabot:lamp:G-9")]
        for alerts, left in ((None, ["watch-dependabot:lamp:G-9"]), ([], [])):
            checked: set[str] = set()
            self.watch([RULE], alerts, checked)
            state = {"events": list(old)}
            autopilot.merge_events(state, [], "2026-01-02T08:00:00", checked=checked)
            self.assertEqual([e["key"] for e in state["events"]], left)

    def test_an_old_notice_gets_a_new_field_and_keeps_its_state(self):
        old = notice("watch-vuln:lamp:dom:CVE-1", seen=True)
        new = {**autopilot.event(old["key"], "watch", "action", "t", "", "lamp")}
        state = {"events": [old], "reported": {old["key"]: old["time"]}}
        now = "2026-01-02T08:00:00"
        autopilot.merge_events(state, [{**new, "advisory": "CVE-1"}], now)
        self.assertEqual(state["events"], [{**old, "advisory": "CVE-1"}])


class DecideTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        scan = {
            "scanned": "2026-01-01",
            "action_items": [
                {"title": "Secret", "target": "lamp", "kind": "secret"}
                | {"hard_gate": True, "action_command": "security/review audit lamp"},
                {"title": "New agent", "target": "a.plist", "kind": "agent"}
                | {"id": "one", "evidence": "e", "answers": [{"id": "confirm"}]},
            ],
            "projects": [
                {
                    "name": "lamp",
                    "updates": [
                        {"route": "you", "package": "p", "latest": "2"},
                        {"route": "report", "package": "q", "latest": "2"},
                    ],
                }
            ],
        }
        notices = [
            notice("advisory", package="dom", advisory="CVE-1"),
            notice("read", seen=True),
            notice("quiet", severity="info"),
        ]
        (self.folder / "decisions.json").write_text(json.dumps(scan))
        (self.folder / "autopilot.json").write_text(json.dumps({"events": notices}))

    def run_decide(self, *arguments):
        argv = ["decide", "--security-dir", str(self.folder), *arguments]
        out, problems = io.StringIO(), io.StringIO()
        with mock.patch.object(sys, "argv", argv), contextlib.redirect_stdout(out):
            with contextlib.redirect_stderr(problems):
                code = decide.main()
        return code, out.getvalue() + problems.getvalue()

    def rows(self):
        return {r["title"]: r for r in json.loads(self.run_decide("--json")[1])}

    def test_joins_the_sources_and_puts_urgent_first(self):
        self.assertEqual(
            list(self.rows()), ["Secret", "New agent", "lamp: p None → 2", "advisory"]
        )

    def test_a_secret_offers_only_a_look(self):
        self.assertEqual(self.rows()["Secret"]["ways"], ["security/review audit lamp"])
        code, text = self.run_decide(
            "accept", self.rows()["Secret"]["id"], "--reason", "x", "--apply"
        )
        self.assertEqual((code, "no advisory" in text), (1, True))

    def test_accept_needs_a_reason_and_apply(self):
        short = self.rows()["advisory"]["id"]
        self.assertEqual(self.run_decide("accept", short)[0], 1)
        with (
            mock.patch.object(decide, "add_decision_rule") as rule,
            mock.patch.object(decide.autopilot, "recheck_watch") as recheck,
        ):
            rule.return_value = {"summary": "s"}
            self.run_decide("accept", short, "--reason", "not reachable")
            self.assertFalse(rule.call_args.kwargs["apply"])
            recheck.assert_not_called()
            self.run_decide("accept", short, "--reason", "not reachable", "--apply")
            self.assertEqual(rule.call_args.kwargs["vuln"], "CVE-1")
            recheck.assert_called_once_with(self.folder)

    def test_merge_takes_only_a_ready_pull_request_and_needs_apply(self):
        pull = {"slug": "me/app", "number": 5, "head": "abc"}
        events = [notice("ready", pull=pull), notice("not ready")]
        (self.folder / "autopilot.json").write_text(json.dumps({"events": events}))
        rows = self.rows()
        self.assertEqual(
            self.run_decide("merge", rows["not ready"]["id"], "--apply")[0], 1
        )
        short = rows["ready"]["id"]
        self.assertIn(f"security/decide merge {short}", rows["ready"]["ways"])
        with (
            mock.patch.object(decide.github_alerts, "_gh") as gh,
            mock.patch.object(decide.autopilot, "edit_state"),
            mock.patch.object(decide.autopilot, "write_output"),
        ):
            self.assertIn("Preview", self.run_decide("merge", short)[1])
            gh.assert_not_called()
            self.assertEqual(self.run_decide("merge", short, "--apply")[0], 0)
            self.assertIn("repos/me/app/pulls/5/merge", gh.call_args.args)
            self.assertIn("sha=abc", gh.call_args.args)
            gh.side_effect = RuntimeError("HTTP 409")
            self.assertEqual(self.run_decide("merge", short, "--apply")[0], 1)

    def test_an_answer_carries_the_evidence_of_the_list(self):
        done = {"outcome": "ready", "summary": "confirm a.plist"}
        with mock.patch.object(decide, "answer_decision", return_value=done) as answer:
            self.run_decide("answer", self.rows()["New agent"]["id"], "confirm")
        self.assertEqual(answer.call_args.args, (self.folder, "one", "e", "confirm"))

    def test_a_mistake_in_one_of_several_changes_nothing(self):
        rows = self.rows()
        with mock.patch.object(decide, "add_decision_rule") as rule:
            rule.return_value = {"summary": "s"}
            for second in ("zzz", rows["Secret"]["id"]):
                ids = [rows["advisory"]["id"], second]
                code = self.run_decide("accept", *ids, "--reason", "x", "--apply")[0]
                self.assertEqual(code, 1)
            self.assertFalse(any(c.kwargs["apply"] for c in rule.call_args_list))


if __name__ == "__main__":
    unittest.main()
