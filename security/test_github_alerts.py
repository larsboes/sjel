"""Alerts and Dependabot pull requests of my GitHub repositories, with `gh api` replaced."""

from __future__ import annotations

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import autopilot
import github_alerts
import projects_overview

LOCK = '[[package]]\nname = "dom-utils"\nversion = "3.2.2"\n'


def alert(number: int = 1, **more) -> dict:
    values = {"state": "OPEN", "comment": None, "package": "Dom_Utils", "fix": "4.1.0"}
    values |= {"ghsa": "GHSA-a", "cve": "CVE-1", "severity": "HIGH"} | more
    ids = [{"type": "GHSA", "value": values["ghsa"]}]
    ids += [{"type": "CVE", "value": values["cve"]}] if values["cve"] else []
    return {
        "number": number,
        "state": values["state"],
        "dismissComment": values["comment"],
        "vulnerableManifestPath": "uv.lock",
        "securityAdvisory": {
            "ghsaId": values["ghsa"],
            "classification": more.get("classification", "GENERAL"),
            "identifiers": ids,
        },
        "securityVulnerability": {
            "severity": values["severity"],
            "vulnerableVersionRange": "<= 4.0.2",
            "firstPatchedVersion": {"identifier": values["fix"]}
            if values["fix"]
            else None,
            "package": {"name": values["package"]},
        },
    }


def pull(number: int, state: str | None, author: str = "dependabot") -> dict:
    checks = {"state": state} if state else None
    return {
        "number": number,
        "url": f"https://github.com/me/app/pull/{number}",
        "mergeable": "MERGEABLE",
        "author": {"login": author},
        "commits": {"nodes": [{"commit": {"statusCheckRollup": checks}}]},
    }


class GitHubCase(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.dev, self.out = self.root / "dev", self.root / "out"
        self.out.mkdir()
        self.dev.mkdir()
        self.nodes: list[dict] = []
        self.sent: list[tuple[str, ...]] = []
        self.rules: list[dict] = []
        for target, name, value in (
            (github_alerts, "_gh", self.gh),
            (github_alerts, "load_kev", lambda **_: {"CVE-KEV"}),
            (autopilot, "load_decision_memory", lambda: self.rules),
        ):
            self.enterContext(mock.patch.object(target, name, value))

    def gh(self, *args: str) -> str:
        if args[0] != "graphql":
            self.sent.append(args)
            return ""
        page = {"pageInfo": {"hasNextPage": False}, "nodes": self.nodes}
        return json.dumps({"data": {"viewer": {"repositories": page}}})

    def repository(self, name: str, *alerts: dict, pulls: tuple = ()) -> None:
        found = {"pageInfo": {"hasNextPage": False}, "nodes": list(alerts)}
        self.nodes.append(
            {"nameWithOwner": f"me/{name}", "vulnerabilityAlerts": found}
            | {"pullRequests": {"nodes": list(pulls)}}
        )

    def checkout(self, name: str, owner: str = "me", lock: str = LOCK) -> Path:
        path = self.dev / name
        path.mkdir()
        (path / "uv.lock").write_text(lock)
        (path / "pyproject.toml").write_text('[project]\nname = "x"\n')
        for args in (
            ("init", "-q"),
            ("remote", "add", "origin", f"git@github.com:{owner}/{name}.git"),
        ):
            subprocess.run(["git", "-C", str(path), *args], check=True)
        return path

    def refresh(self) -> list[dict]:
        return github_alerts.refresh(self.out, self.dev)

    def findings(self) -> list[dict]:
        return json.loads((self.out / projects_overview.ALERTS_FILE).read_text())[
            "findings"
        ]

    def events(self, policy: str = "auto", names: tuple = ("app",)) -> list[dict]:
        projects = [{"name": n, "policy": policy, "path": ""} for n in names]
        return autopilot.run_github(self.refresh(), {"projects": projects})


class TestReport(GitHubCase):
    def test_a_repository_without_a_checkout_shows_its_alerts_and_pull_requests(self):
        self.repository(
            "app",
            alert(),
            alert(2, ghsa="GHSA-a"),
            pulls=(pull(5, "SUCCESS"), pull(6, "PENDING"), pull(7, None, "me")),
        )
        advisory, ready, running = self.events(names=())
        self.assertEqual(advisory["severity"], "action")
        self.assertEqual(
            (advisory["package"], advisory["advisory"]), ("Dom_Utils", "CVE-1")
        )
        self.assertIn("its checks passed", ready["title"])
        self.assertEqual((ready["severity"], running["severity"]), ("action", "info"))

    def test_an_accepted_alert_is_quiet_but_a_rule_for_a_whole_target_is_not_enough(
        self,
    ):
        self.repository("app", alert())
        self.rules = [{"target": "app"}]
        self.assertEqual(len(self.events(names=())), 1)
        self.rules = [{"target": "app", "vuln": "CVE-1"}]
        self.assertEqual(self.events(names=()), [])

    def test_no_verdict_hides_malware_or_a_known_exploited_advisory(self):
        self.repository(
            "app",
            alert(classification="MALWARE"),
            alert(2, cve="CVE-KEV", ghsa="GHSA-k"),
        )
        self.rules = [{"target": "app", "package": "Dom_Utils"}]
        self.assertEqual([e["severity"] for e in self.events(names=())], ["urgent"] * 2)

    def test_an_ignored_project_stays_quiet(self):
        self.checkout("app")
        self.repository("app", alert(fix=""), pulls=(pull(5, "SUCCESS"),))
        self.assertEqual(self.events("ignore"), [])
        self.assertEqual(len(self.events()), 2)

    def test_a_repository_never_takes_the_name_of_another_owners_checkout(self):
        self.checkout("app", owner="client")
        self.repository("app", alert())
        (repo,) = self.refresh()
        self.assertEqual((repo["name"], repo["path"]), ("me/app", ""))


class TestSecondDetector(GitHubCase):
    def test_an_alert_that_the_scan_missed_becomes_an_automatic_update(self):
        self.checkout("app")
        self.repository("app", alert())
        self.refresh()
        with mock.patch.object(projects_overview, "own_github_owner", lambda: "me"):
            overview = projects_overview.build_projects_overview(
                dev_root=self.dev,
                security_dir=self.out,
                groups_config=self.root / "none",
                pins_path=self.root / "none",
                policy_config=self.root / "none",
                cache_sizes_path=None,
            )
        (update,) = overview["projects"][0]["updates"]
        # 3 → 4 is a new release line, so the risk tier still applies as for the scan.
        self.assertEqual((update["package"], update["current"]), ("dom-utils", "3.2.2"))
        self.assertEqual((update["latest"], update["route"]), ("4.1.0", "automatic"))
        self.assertEqual(update["risk"], "breaking")
        # The autopilot takes a fix on the release line. It leaves a new line to me.
        for risk, waiting in (("breaking", 1), ("review", 0)):
            with self.subTest(risk=risk):
                project = overview["projects"][0] | {
                    "updates": [update | {"risk": risk}]
                }
                events = autopilot.run_github(self.refresh(), {"projects": [project]})
                self.assertEqual(len(events), waiting)

    def test_a_minor_alert_asks_only_without_a_checkout(self):
        self.repository("app", alert(severity="MODERATE", fix=""))
        self.assertEqual(len(self.events(names=())), 1)
        self.checkout("app")
        self.assertEqual(self.events(), [])

    def test_what_the_scan_found_is_not_added_twice(self):
        self.checkout("app")
        self.repository("app", alert())
        (self.out / "findings.csv").write_text(
            "target,vuln,aliases\napp,GHSA-other,CVE-1\n"
        )
        self.assertEqual(self.events(), [])
        self.assertEqual(self.findings(), [])

    def test_a_lockfile_that_is_fixed_here_asks_nothing(self):
        self.checkout("app", lock=LOCK.replace("3.2.2", "4.1.0"))
        self.repository("app", alert())
        self.assertEqual(self.events(), [])
        self.assertEqual(self.findings(), [])

    def test_an_alert_that_nobody_can_fix_is_reported(self):
        self.checkout("app")
        self.repository("app", alert(fix=""))
        self.assertIn("no fix yet", self.events()[0]["detail"])

    def test_without_an_answer_the_last_file_stays(self):
        self.repository("app", alert())
        self.refresh()
        with (
            mock.patch.object(
                github_alerts, "_gh", side_effect=RuntimeError("offline")
            ),
            self.assertRaises(RuntimeError),
        ):
            self.refresh()
        self.assertEqual(github_alerts.known_names(self.out), {"app"})

    def test_ranges(self):
        for version, wanted, inside in (
            ("3.2.2", ">= 2.8.0, <= 4.0.2", True),
            ("4.0.3", ">= 2.8.0, <= 4.0.2", False),
            ("2.7.9", ">= 2.8.0, <= 4.0.2", False),
            ("1.0.0", "= 1.0.0", True),
            ("1.0.0", "< 1.0.0", False),
            ("main", "< 1.0.0", True),
        ):
            with self.subTest(version=version, wanted=wanted):
                self.assertEqual(github_alerts.in_range(version, wanted), inside)


class TestVerdicts(GitHubCase):
    RULE = {
        "target": "app",
        "package": "Dom_Utils",
        "vuln": "CVE-1",
        "reason": "private",
    }

    def test_an_accepted_alert_is_dismissed_without_my_reason(self):
        self.repository("app", alert(), alert(2, cve="CVE-2", ghsa="GHSA-b"))
        self.rules = [self.RULE]
        repos = self.refresh()
        self.assertIn(
            "would be", autopilot.run_verdicts(repos, apply=False)[0]["title"]
        )
        self.assertEqual(self.sent, [])
        (done,) = autopilot.run_verdicts(repos, apply=True)
        ((*_, path, _, state, _, reason, _, comment),) = self.sent
        self.assertEqual(path, "repos/me/app/dependabot/alerts/1")
        self.assertEqual(state, "state=dismissed")
        self.assertEqual(reason, "dismissed_reason=tolerable_risk")
        self.assertNotIn("private", comment)
        self.assertEqual(done["severity"], "info")
        # The second run has nothing left to change.
        self.assertEqual(autopilot.run_verdicts(repos, apply=True), [])

    def test_only_what_sjel_dismissed_opens_again(self):
        self.repository(
            "app",
            alert(1, state="DISMISSED", comment=github_alerts.DISMISSED_BY),
            alert(2, state="DISMISSED", comment="By hand"),
        )
        autopilot.run_verdicts(self.refresh(), apply=True)
        self.assertEqual(
            [args[3] for args in self.sent], ["repos/me/app/dependabot/alerts/1"]
        )
        self.assertEqual(self.sent[0][-1], "state=open")

    def test_an_expired_verdict_opens_the_alert(self):
        self.repository(
            "app", alert(1, state="DISMISSED", comment=github_alerts.DISMISSED_BY)
        )
        self.rules = [self.RULE | {"expires_at": "2020-01-01"}]
        autopilot.run_verdicts(self.refresh(), apply=True)
        self.assertEqual(len(self.sent), 1)


if __name__ == "__main__":
    unittest.main()
