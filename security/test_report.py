"""End-to-end contracts for the local queue and the rescan gate."""

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import hashlib
import json
import os
import plistlib
import subprocess
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

import autopilot
import checks
import remediate
import report
import report_paths
import scan
import triage


class TestReport(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)

    FIXTURE = Path(__file__).parent / "fixtures/decisions-v2.json"

    def test_opt_in_and_isolated_vault(self):
        setting = self.folder / "security-reports"
        notes = report_paths.SECURITY_NOTES
        self.assertEqual(report_paths.report_folder(setting), notes)
        for invalid in ("", "relative", "/one\n/two"):
            setting.write_text(invalid)
            self.assertEqual(report_paths.report_folder(setting), notes)
        reports = self.folder / "Security reports"
        setting.write_text(f"{reports}\n")
        self.assertEqual(report_paths.report_folder(setting), reports)
        with patch.dict(os.environ, SJEL_VAULT=str(self.folder)):
            self.assertEqual(report_paths.report_folder(setting), notes)

    def fixture_parts(self):
        fixture = report.read_json(self.FIXTURE)
        digest = {k: fixture[k] for k in ("action_items", "actionable_count", "status")}
        summary = {k: fixture[k] for k in ("generation", "scanned", "scope_times")} | {
            "errors": []
        }
        overview = {"groups": fixture["groups"], "projects": fixture["projects"]}
        return fixture, digest, summary, overview

    def test_decisions_match_swift_fixture_and_titles_do_not_define_identity(self):
        fixture, digest, summary, overview = self.fixture_parts()
        expected = digest["action_items"][0].pop("id")
        self.assertTrue(
            report.publish_decisions(
                self.folder, summary, digest=digest, overview=overview
            )
        )
        path = self.folder / report.DECISIONS
        self.assertEqual(report.read_json(path), fixture)
        digest["action_items"][0]["title"] = "One more match"
        report.publish_decisions(self.folder, summary, digest=digest)
        self.assertEqual(report.read_json(path)["action_items"][0]["id"], expected)

    def test_republish_keeps_a_part_only_for_the_same_generation(self):
        fixture, digest, summary, overview = self.fixture_parts()
        path = self.folder / report.DECISIONS
        self.assertFalse(
            report.publish_decisions(self.folder, summary, overview=overview),
            "Projects alone must not create a snapshot without decisions",
        )
        report.publish_decisions(self.folder, summary, digest=digest, overview=overview)
        report.publish_decisions(self.folder, summary, digest=digest)
        self.assertEqual(report.read_json(path)["projects"], fixture["projects"])
        newer = summary | {"generation": "newer"}
        report.publish_decisions(self.folder, newer, digest=digest)
        self.assertIsNone(
            report.read_json(path)["projects"],
            "Projects from another scan must not carry over",
        )
        self.assertFalse(
            report.publish_decisions(self.folder, summary, overview=overview)
        )
        self.assertEqual(report.read_json(path)["generation"], "newer")

    def test_left_out_reasons_are_published_and_kept(self):
        _, digest, summary, overview = self.fixture_parts()
        path = self.folder / report.DECISIONS
        report.publish_decisions(self.folder, summary, digest=digest)
        self.assertNotIn("left_out", report.read_json(path))
        digest["left_out"] = [{"target": "own/a_b", "reason": "No fix yet."}]
        report.publish_decisions(self.folder, summary, digest=digest)
        report.publish_decisions(self.folder, summary, overview=overview)
        self.assertEqual(report.read_json(path)["left_out"], digest["left_out"])

    def test_partial_and_targeted_scans_cannot_rejuvenate_other_scopes(self):
        previous = {"scope_times": {"repos": 1, "apps": 2}}
        with patch("report.time.time", return_value=10):
            partial = report.coverage(previous, "apps", False, [])
            self.assertEqual(partial["scope_times"], {"repos": 1, "apps": 10})
            rows = [
                {"kind": "repo", "name": name, "components": count, "error": error}
                for name, count, error in (
                    ("bad", 1, "failed"),
                    ("empty", 0, ""),
                    ("ok", 1, ""),
                )
            ]
            targeted = report.coverage(partial, "repos", True, rows)
            self.assertEqual(targeted["scope_times"], partial["scope_times"])
            self.assertEqual(targeted["checked_repos"], ["ok"])
            self.assertEqual(
                report.coverage(targeted, None, False, [])["scope_times"],
                dict.fromkeys(report.SCOPES, 10),
            )

    def test_targeted_scan_publishes_one_generation_for_both_readers(self):
        # Use the CLI writer with synthetic scanner results, not a hand-built summary.
        target = scan.Target("demo", "repo", str(self.folder / "demo"), components=2)
        old = {"generation": "before", "scope_times": dict.fromkeys(report.SCOPES, 1)}
        report.publish_json(self.folder / "scan.json", old)
        argv = [
            "scan.py",
            "--offline",
            "--out",
            str(self.folder),
            "--only",
            "repos",
            "--target",
            target.path,
        ]
        with (
            patch("sys.argv", argv),
            patch.multiple(
                scan,
                require=lambda tool: None,
                load_kev=lambda **kwargs: set(),
                _tool_version=lambda *a, **k: "fixture",
                discover_repos=lambda dev_root: [target],
                scan=lambda t, **kwargs: scan.Result(t),
                load_decision_memory=lambda: [],
                brew_outdated_formulae=lambda: set(),
                build_projects_overview=lambda **kwargs: {"projects": []},
            ),
        ):
            scan.main()
        summary = report.read_json(self.folder / "scan.json")
        self.assertNotEqual(summary["generation"], old["generation"])
        self.assertEqual(summary["scope_times"], old["scope_times"])
        self.assertEqual(summary["checked_repos"], ["demo"])
        data = (self.folder / "findings.csv").read_bytes()
        self.assertEqual(summary["findings_sha256"], hashlib.sha256(data).hexdigest())
        document = report.read_json(self.folder / report.DECISIONS)
        self.assertEqual(document["generation"], summary["generation"])
        self.assertEqual(document["schema_version"], report.SCHEMA)
        self.assertEqual(document["scope_times"], old["scope_times"])
        self.assertEqual(document["projects"], [])
        for retired in ("queue.json", "digest.json"):
            self.assertFalse(
                (self.folder / retired).exists(), f"{retired} is no longer written"
            )

    def test_project_cache_excludes_commands_and_snoozed_items(self):
        _, digest, summary, _ = self.fixture_parts()
        report.publish_decisions(
            self.folder,
            summary,
            digest=digest,
            overview={
                "projects": [
                    {
                        "name": "example",
                        "policy": "watch",
                        "smoke_test_command": "test",
                        "updates": [
                            {
                                "package": "example",
                                "kind": "security",
                                "location": "private",
                                "auto_updatable": False,
                                "route": "report",
                                "reason": "r",
                            },
                            {
                                "package": "hidden",
                                "kind": "security",
                                "route": "snoozed",
                                "reason": "",
                            },
                        ],
                    }
                ],
                "groups": [
                    {"name": "Forks", "project_count": 2, "security_updates": 1}
                ],
            },
        )
        decisions = report.read_json(self.folder / report.DECISIONS)
        self.assertEqual(
            decisions["projects"],
            [
                {
                    "name": "example",
                    "policy": "watch",
                    "updates": [
                        {
                            "package": "example",
                            "kind": "security",
                            "auto_updatable": False,
                            "route": "report",
                            "reason": "r",
                        }
                    ],
                }
            ],
        )
        self.assertEqual(decisions["groups"], [{"name": "Forks", "project_count": 2}])

    def test_route_update_names_who_acts(self):
        from projects_overview import ROUTES, route_update

        security = {"kind": "security", "package": "pkg", "latest": "2.0.0"}
        cases = [
            ("auto", security | {"snoozed": True}, "snoozed"),
            ("watch", security, "report"),
            ("ignore", security, "ignored"),
            ("auto", security | {"auto_updatable": True}, "automatic"),
            (
                "auto",
                security | {"kind": "routine", "auto_updatable": False},
                "routine",
            ),
            (
                "auto",
                security
                | {"auto_updatable": False, "blocked_reason": "waits for upstream: x"},
                "upstream",
            ),
            ("auto", security | {"auto_updatable": False}, "you"),
            ("auto", security | {"auto_updatable": False, "package": "stdlib"}, "you"),
        ]
        for policy, update, route in cases:
            with self.subTest(policy=policy, route=route):
                got, reason = route_update(policy, update)
                self.assertEqual(got, route)
                self.assertIn(got, ROUTES)
                self.assertEqual(bool(reason), route in ("report", "upstream", "you"))
        self.assertIn(
            "toolchain",
            route_update(
                "auto", security | {"auto_updatable": False, "package": "stdlib"}
            )[1],
        )

    def test_osv_failure_never_looks_clean(self):
        for code, output in [
            (0, "bad JSON"),
            (1, '{"results":[]}'),
            (2, '{"results":[]}'),
            (128, ""),
        ]:
            with (
                self.subTest(code=code),
                patch("scan.shutil.which", return_value="osv-scanner"),
                patch(
                    "scan.run",
                    return_value=subprocess.CompletedProcess([], code, output),
                ),
            ):
                target = scan.Target("demo", "repo", str(self.folder))
                self.assertEqual(scan.osv_scan(target), [])
                self.assertTrue(target.error)

    def test_rescan_needs_new_generation_matching_bytes_and_target(self):
        commits = [
            {
                "name": "demo",
                "repo": "/example/demo",
                "commit": "abc",
                "fixes": [{"package": "pkg", "vuln": "advisory"}],
            }
        ]
        data = b"target,package,vuln\n"
        (self.folder / "findings.csv").write_bytes(data)
        summary = {
            "generation": "before",
            "checked_repos": ["demo"],
            "findings_sha256": hashlib.sha256(data).hexdigest(),
        }
        path = self.folder / "scan.json"
        report.publish_json(path, summary)

        def publish(generation, **changes):
            path.write_text(
                json.dumps({**summary, "generation": generation, **changes})
            )
            return subprocess.CompletedProcess([], 0)

        def verify():
            return autopilot.rescan_fixes(["scanner"], commits, self.folder)

        with patch("autopilot._run") as run:
            run.return_value = subprocess.CompletedProcess([], 1)
            with self.assertRaisesRegex(RuntimeError, "exited"):
                verify()
            run.return_value = subprocess.CompletedProcess([], 0)
            with self.assertRaisesRegex(RuntimeError, "no new report"):
                verify()
            run.side_effect = lambda *a, **k: publish(
                "mismatch", findings_sha256="wrong"
            )
            with self.assertRaisesRegex(RuntimeError, "do not match"):
                verify()
            run.side_effect = lambda *a, **k: publish("partial", checked_repos=[])
            self.assertTrue(verify()[0]["key"].startswith("verify-incomplete:"))
            run.side_effect = lambda *a, **k: publish("after")
            self.assertTrue(verify()[0]["key"].startswith("verify-fixed:"))
        with self.assertRaises(ValueError):
            autopilot.verify_fixes(commits, data + b"demo,pkg\n", {"demo"})


class TestFailureReason(unittest.TestCase):
    def test_starts_at_the_error_and_drops_decoration(self):
        cargo = "warning: profiles will be ignored\n" * 20 + (
            "\x1b[31merror\x1b[0m: package ID `cookie@0.18.2` did not match any packages\nhelp: similar\n"
        )
        self.assertEqual(
            report.failure_reason(cargo),
            "error: package ID `cookie@0.18.2` did not match any packages\nhelp: similar",
        )
        browser = (
            "▶ studio\n  Error: browserType.launch: Executable doesn't exist\n"
            "  ╔═════╗\n  ║ <3 Playwright Team ║\n  ╚═════╝\n"
            + "    at x\n" * 90
            + 'error: script "test" exited with code 1\n'
        )
        reason = report.failure_reason(browser)
        self.assertTrue(reason.startswith("Error: browserType.launch"), reason)
        self.assertLessEqual(len(reason), 400)
        self.assertNotIn("═", reason)

    def test_keeps_the_end_when_no_line_names_an_error(self):
        output = "\n".join(f"step {n}" for n in range(200)) + "\n^\nstopped"
        reason = report.failure_reason(output, 60)
        self.assertTrue(reason.startswith("step ") and reason.endswith("stopped"))
        self.assertEqual(report.failure_reason(""), "")
        self.assertEqual(
            report.failure_reason('error: script "test" exited with code 1'),
            'error: script "test" exited with code 1',
        )


class TestRewriteDigest(unittest.TestCase):
    """`remediate.py digest --write` replaces the digest of the current scan, or changes nothing."""

    COUNTS = remediate._SNAPSHOT_COUNTS

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        brew = patch.object(remediate, "brew_outdated_formulae", return_value=[])
        brew.start()
        self.addCleanup(brew.stop)
        for name in self.COUNTS:
            (self.folder / f"{name}.csv").write_text("name,version\n")
        (self.folder / "targets.csv").write_text("name,version\nTool,2.0\nOther,2.0\n")
        alerts = [
            {"target": t, "kind": "version-drift", "detail": ""}
            for t in ("Tool", "Other")
        ]
        changes = [{"target": t, "from": "1.0", "to": "2.0"} for t in ("Tool", "Other")]
        self.write("delta.json", {"version_changes": changes, "verdict_alerts": alerts})
        findings = (self.folder / "findings.csv").read_bytes()
        counts = {count: 0 for count in self.COUNTS.values()} | {"targets": 2}
        self.write(
            "scan.json",
            counts
            | {
                "generation": "g",
                "errors": [],
                "findings_sha256": hashlib.sha256(findings).hexdigest(),
            },
        )
        self.write("decisions.json", {"before": True})
        self.verdicts("Tool", "Other")

    def write(self, name, value):
        (self.folder / name).write_text(json.dumps(value))

    def verdicts(self, *targets, revisit="revisit 2999-01-01"):
        table = (
            "## Verdicts\n\n| Target | Verdict | Notes | Revisit |\n|---|---|---|---|\n"
        )
        rows = "".join(f"| {t} | ok | n | {revisit} |\n" for t in targets)
        (self.folder / "Security.md").write_text(table + rows)

    def rewrite(self, renewed=""):
        digest = remediate.build_security_digest(
            self.folder,
            memory_path=self.folder / "memory.json",
            write=True,
            renewed=renewed,
        )
        return {i["target"] for i in digest["action_items"]}

    def test_generated_reports_move_but_verdicts_and_summaries_stay(self):
        notes = self.folder / "notes"
        notes.mkdir()
        (self.folder / "Security.md").rename(notes / "Security.md")
        with patch.multiple(
            report_paths, DEFAULT_SECURITY_DIR=self.folder, SECURITY_NOTES=notes
        ):
            self.assertEqual(self.rewrite(renewed="Tool"), {"Other"})
            autopilot.write_output({}, self.folder)
            self.assertEqual(
                report_paths.notes_for(self.folder / "other"), self.folder / "other"
            )
        for name in ("autopilot.json", "decisions.json"):
            self.assertTrue((self.folder / name).is_file())
            self.assertFalse((notes / name).exists())
        for name in ("autopilot.md", "digest.md"):
            self.assertTrue((notes / name).is_file())
            self.assertFalse((self.folder / name).exists())

    def test_a_renewed_verdict_settles_its_item_for_good(self):
        self.assertEqual(self.rewrite(), {"Tool", "Other"})
        self.assertEqual(self.rewrite(renewed="Tool"), {"Other"})
        self.assertEqual(self.rewrite(renewed="Other"), set())
        self.assertEqual(
            report.read_json(self.folder / "scan.json")["verdict_alerts"], 0
        )
        published = report.read_json(self.folder / "decisions.json")
        self.assertEqual((published["generation"], published["drift_count"]), ("g", 0))

    def test_a_new_revisit_date_replaces_the_alert_of_the_scan(self):
        self.write(
            "delta.json",
            {"verdict_alerts": [{"target": "Tool", "kind": "verdict-expired"}]},
        )
        self.assertEqual(self.rewrite(), set())
        self.verdicts("Tool", revisit="revisit 2020-01-01")
        self.assertEqual(self.rewrite(renewed="Tool"), {"Tool"})

    def test_a_confirmed_background_item_leaves_the_digest(self):
        for name in self.COUNTS:
            if name == "persistence":
                (self.folder / f"{name}.csv").write_text(
                    "scope,label,path,program,sha256\n"
                    "user-agent,mine,/a/mine.plist,/bin/mine run,aaa\n"
                    "user-agent,other,/a/other.plist,/bin/other,bbb\n"
                )
        scan = report.read_json(self.folder / "scan.json")
        self.write("scan.json", scan | {self.COUNTS["persistence"]: 2})
        items = [
            {"scope": "user-agent", "label": label, "path": f"/a/{label}.plist"}
            for label in ("mine", "other")
        ]
        self.write("delta.json", {"new_persistence_items": items})
        # `other` was confirmed with content that is not the scanned one.
        managed = {"/a/mine.plist": "aaa", "/a/other.plist": "ccc"}
        with patch.object(triage, "load_managed_plists", return_value=managed):
            self.assertEqual(self.rewrite(), {"other"})
        published = report.read_json(self.folder / "decisions.json")
        self.assertEqual(published["drift_count"], 1)
        item = published["action_items"][0]
        self.assertIn("/bin/other", item["why"])
        self.assertIn("launchagent-confirm", item["action_command"])

    def answered(self, home, **changes):
        """The published item, and the outcome of its answer."""
        item = report.read_json(self.folder / "decisions.json")["action_items"][0]
        given = {"evidence": item["evidence"], "answer": item["answers"][0]["id"]}
        given |= changes
        return remediate.answer_decision(
            self.folder,
            item["id"],
            given["evidence"],
            given["answer"],
            apply=True,
            memory_path=self.folder / "memory.json",
            store=home / "managed.json",
            home=home,
            log_path=home / "log.jsonl",
        )

    def test_confirming_from_afar_needs_the_scanned_content(self):
        home = (self.folder / "home").resolve()
        plist = home / "Library/LaunchAgents/mine.plist"
        plist.parent.mkdir(parents=True)
        plist.write_bytes(plistlib.dumps({"Label": "mine", "Program": "/bin/mine"}))
        (self.folder / "persistence.csv").write_text(
            "scope,label,path,program,sha256\n"
            f"user-agent,mine,{plist},/bin/mine,{checks.plist_fingerprint(plist.read_bytes())}\n"
        )
        scan = report.read_json(self.folder / "scan.json")
        self.write("scan.json", scan | {self.COUNTS["persistence"]: 1})
        new = {"scope": "user-agent", "label": "mine", "path": str(plist)}
        self.write("delta.json", {"new_persistence_items": [new]})
        load = triage.load_managed_plists
        with patch.object(
            triage, "load_managed_plists", lambda path=None: load(home / "managed.json")
        ):
            self.assertEqual(self.rewrite(), {"mine"})
            self.assertEqual(self.answered(home, evidence="old")["outcome"], "gone")
            self.assertEqual(self.answered(home, answer="other")["outcome"], "refused")
            scanned = plist.read_bytes()
            plist.write_bytes(scanned + b"\n")
            changed = self.answered(home)
            self.assertEqual(changed["outcome"], "refused")
            self.assertIn("changed since the scan", changed["problem"])
            self.assertFalse((home / "managed.json").exists())
            plist.write_bytes(scanned)
            done = self.answered(home)
        self.assertEqual((done["outcome"], done.get("problem")), ("applied", None))
        left = report.read_json(self.folder / "decisions.json")["action_items"]
        self.assertEqual(left, [])
        self.assertIn("launchagent-confirm", (home / "log.jsonl").read_text())

    def test_renewing_keeps_the_reason_and_the_other_conditions(self):
        self.verdicts("Tool", revisit="version 1.0 or revisit 2999-01-01 (sooner if x)")
        self.write("delta.json", {"version_changes": []})
        self.assertEqual(self.rewrite(), {"Tool"})
        done = self.answered(self.folder)
        self.assertEqual((done["outcome"], done.get("problem")), ("applied", None))
        text = (self.folder / "Security.md").read_text()
        self.assertRegex(text, r"\| Tool \| ok \| n Renewed for 2\.0 on [\d-]+\. \|")
        self.assertIn("version 2.0 or revisit 2999-01-01 (sooner if x)", text)
        self.assertEqual(
            report.read_json(self.folder / "decisions.json")["action_items"], []
        )
        remediate.renew_verdict(
            self.folder / "Security.md", "Tool", "3.0", log_path=self.folder / "log"
        )
        self.assertEqual(
            (self.folder / "Security.md").read_text().count("Renewed for"), 1
        )

    def test_incomplete_scan_files_keep_the_published_digest(self):
        for name in [f"{n}.csv" for n in self.COUNTS] + ["delta.json", "scan.json"]:
            with self.subTest(name):
                path = self.folder / name
                before = path.read_bytes()
                path.unlink()
                with self.assertRaises(ValueError):
                    self.rewrite()
                path.write_bytes(before)
        (self.folder / "findings.csv").write_text("name,other\n")
        with self.assertRaises(ValueError):
            self.rewrite()
        self.assertEqual(
            report.read_json(self.folder / "decisions.json"), {"before": True}
        )

    def test_the_rewrite_waits_for_a_scan_that_publishes(self):
        with ThreadPoolExecutor(1) as pool:
            with report.report_lock(self.folder):
                waiting = pool.submit(self.rewrite)
                with self.assertRaises(TimeoutError):
                    waiting.result(timeout=0.3)
                self.assertEqual(
                    report.read_json(self.folder / "decisions.json"), {"before": True}
                )
            self.assertEqual(waiting.result(timeout=10), {"Tool", "Other"})
