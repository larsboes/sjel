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


def pull(number: int, state: str | None, author: str = "dependabot", **more) -> dict:
    commit = {"committedDate": "2020-01-01T00:00:00Z"}
    commit["statusCheckRollup"] = {"state": state} if state else None
    return {
        "number": number,
        "url": f"https://github.com/me/app/pull/{number}",
        "mergeable": "MERGEABLE",
        "headRefOid": "a" * 40,
        "isCrossRepository": False,
        "author": {"__typename": "Bot", "login": author},
        "commits": {"nodes": [{"commit": commit}]},
    } | more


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
        self.rest: dict[str, list | None] = {}
        self.rules: list[dict] = []
        for target, name, value in (
            (github_alerts, "_gh", self.gh),
            (github_alerts, "load_kev", lambda **_: {"CVE-KEV"}),
            (autopilot, "load_decision_memory", lambda: self.rules),
        ):
            self.enterContext(mock.patch.object(target, name, value))

    def gh(self, *args: str) -> str:
        for path, answer in self.rest.items():
            if any(a.partition("?")[0] == path for a in args):
                if answer is None:
                    raise RuntimeError("gh: Not Found (HTTP 404)")
                return "\n".join(map(json.dumps, answer))
        if args[0] != "graphql":
            self.sent.append(args)
            return ""
        page = {"pageInfo": {"hasNextPage": False}, "nodes": self.nodes}
        return json.dumps({"data": {"viewer": {"repositories": page}}})

    def repository(self, name: str, *alerts: dict, pulls: tuple = (), **more) -> None:
        found = {"pageInfo": {"hasNextPage": False}, "nodes": list(alerts)}
        self.nodes.append(
            {"nameWithOwner": f"me/{name}", "vulnerabilityAlerts": found}
            | {"pullRequests": {"nodes": list(pulls)}}
            | {"visibility": "PRIVATE", "hasVulnerabilityAlertsEnabled": True}
            | more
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
        self.assertIn("is ready to merge", ready["title"])
        self.assertEqual(ready["pull"]["slug"], "me/app")
        self.assertNotIn("pull", running)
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
        self.repository("app", alert(severity="MODERATE"))
        self.assertEqual([e["severity"] for e in self.events(names=())], ["action"])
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

    def test_a_minor_alert_without_a_fix_waits_and_its_fix_counts_as_new(self):
        self.repository("app", alert(severity="MODERATE", fix=""))
        waiting = self.events(names=())
        self.assertEqual([e["severity"] for e in waiting], ["info"])
        self.nodes.clear()
        self.repository("app", alert(severity="MODERATE"))
        fixed = self.events(names=())
        self.assertEqual([e["severity"] for e in fixed], ["action"])
        self.assertNotEqual(waiting[0]["key"], fixed[0]["key"])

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


class TestGoneRepository(GitHubCase):
    def test_the_notices_of_an_archived_repository_go(self) -> None:
        old = ["github-pull:me/gone:5:abc:x", "github-alert:me/gone:dom:CVE-1"]
        for complete, left in ((True, []), (False, old[1:])):
            with self.subTest(complete=complete):
                repo = {"slug": "me/app", "name": "app", "path": "", "public": False}
                repo |= dict.fromkeys(("alerts", "pulls", "secrets", "code", "off"), [])
                checked: set[str] = set()
                autopilot.run_github(
                    [repo | {"complete": complete}], {"projects": []}, checked=checked
                )
                kept = [k for k in old if not k.startswith(tuple(checked))]
                self.assertEqual(kept, left)

    def test_no_answer_from_github_clears_nothing(self) -> None:
        checked: set[str] = set()
        autopilot.run_github([], {"projects": []}, checked=checked)
        self.assertEqual(checked, set())


class TestSettle(GitHubCase):
    """Notices close between two full runs, and a light read never adds one."""

    def settled(self, *keys: str, project: str = "") -> set[str]:
        events = [
            autopilot.event(k, "watch", "action", k, project=project) for k in keys
        ]
        overview = {"projects": [{"name": "app", "policy": "auto", "path": ""}]}
        return autopilot.settled_keys(events, self.refresh(), overview)

    def test_a_fixed_alert_closes_and_an_open_one_stays(self) -> None:
        self.repository("app", alert(), alert(2, state="FIXED", package="old"))
        self.assertEqual(
            self.settled(
                "github-alert:me/app:Dom_Utils:CVE-1", "github-alert:me/app:old:CVE-1"
            ),
            {"github-alert:me/app:old:CVE-1"},
        )

    def test_a_pull_request_stays_while_it_is_open_whatever_its_checks_say(
        self,
    ) -> None:
        self.repository("app", pulls=(pull(5, "PENDING"),))
        head = "a" * 12
        self.assertEqual(
            self.settled(
                f"github-pull:me/app:5:{head}:is ready to merge",
                f"github-pull:me/app:4:{head}:is ready to merge",
            ),
            {f"github-pull:me/app:4:{head}:is ready to merge"},
        )

    def test_a_branch_notice_closes_after_the_merge(self) -> None:
        self.repository("app")
        repo = self.checkout("app")

        def git(*args: str) -> None:
            identity = ("-c", "user.name=x", "-c", "user.email=x@example.com")
            subprocess.run(["git", "-C", str(repo), *identity, *args], check=True)

        git("remote", "remove", "origin")
        git("checkout", "-q", "-b", "main")
        git("commit", "-q", "--allow-empty", "-m", "start")
        git("checkout", "-q", "-b", autopilot.DEPS_BRANCH)
        git("commit", "-q", "--allow-empty", "-m", "update")
        git("checkout", "-q", "main")
        notice = "auto-branch:app:abc"
        self.assertEqual(self.settled(notice, project=str(repo)), set())
        git("merge", "-q", "--ff-only", autopilot.DEPS_BRANCH)
        self.assertEqual(self.settled(notice, project=str(repo)), {notice})

    def test_other_notices_and_no_answer_change_nothing(self) -> None:
        self.assertEqual(
            self.settled("eol:python:3.9", "github-alert:me/app:dom:CVE-1"), set()
        )


class TestFeatures(GitHubCase):
    def public(
        self,
        settings: str = "enabled",
        code: list | None = None,
        analyzed: str = "2999-01-01T00:00:00Z",
    ) -> None:
        self.repository("app", visibility="PUBLIC")
        status = {"status": settings}
        self.rest = {
            "repos/me/app": [
                {"secret_scanning": status, "secret_scanning_push_protection": status}
            ],
            "repos/me/app/secret-scanning/alerts": [],
            "repos/me/app/code-scanning/alerts": code,
            "repos/me/app/code-scanning/analyses": code and [{"created_at": analyzed}],
        }

    def test_secrets_and_serious_code_findings_ask(self):
        finding = {"rule": "py/x", "text": "Injection", "url": "u", "number": 1}
        self.public(
            code=[
                finding | {"severity": "high", "file": "a.py"},
                finding | {"severity": "high", "file": "b.py"},
                finding | {"severity": "medium", "file": "c.py", "rule": "py/y"},
            ]
        )
        self.rest["repos/me/app/secret-scanning/alerts"] = [
            {"number": 3, "kind": "Token", "url": "u"}
        ]
        secret, code = self.events(names=())
        self.assertEqual(secret["severity"], "urgent")
        self.assertEqual(code["title"], "app: Injection (2 places)")

    def test_findings_of_an_old_analysis_do_not_count(self):
        finding = {"rule": "x", "text": "t", "url": "u", "number": 1, "file": "gone.py"}
        self.public(
            code=[finding | {"severity": "high"}], analyzed="2020-01-01T00:00:00Z"
        )
        (off,) = self.events(names=())
        self.assertIn("app: code scanning", off["detail"])

    def test_features_that_are_off_give_one_notice(self):
        self.public("disabled")
        self.repository("old", hasVulnerabilityAlertsEnabled=False)
        self.repository("here", hasVulnerabilityAlertsEnabled=False)
        self.checkout("here")
        (off,) = self.events(names=())
        self.assertIn(
            "app: secret scanning, push protection, code scanning", off["detail"]
        )
        self.assertIn("here: Dependabot alerts", off["detail"])
        self.assertNotIn("old", off["detail"])

    def test_a_network_error_is_not_a_feature_that_is_off(self):
        self.public()
        with (
            mock.patch.object(
                github_alerts, "_gh", side_effect=RuntimeError("HTTP 502")
            ),
            self.assertRaises(RuntimeError),
        ):
            github_alerts.public_features("me/app")


class TestPulls(GitHubCase):
    """Real git: a checkout, its `origin`, and pull request heads under refs/pull."""

    def setUp(self) -> None:
        super().setUp()
        self.remote = self.root / "remote.git"
        subprocess.run(
            ["git", "init", "-q", "--bare", "-b", "main", str(self.remote)], check=True
        )
        self.repo = self.dev / "app"
        self.repo.mkdir()
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.email", "t@example.invalid")
        self.git("config", "user.name", "t")
        self.lock("3.2.2")
        (self.repo / "pyproject.toml").write_text("")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "init")
        self.git("remote", "add", "origin", str(self.remote))
        self.git("push", "-q", "-u", "origin", "main")
        self.checks: list[str] = []
        self.passes = True

        def smoke(_cmd, folder):
            self.checks.append((Path(folder) / "uv.lock").read_text())
            (Path(folder) / "pyproject.toml").write_text("changed by the check")
            subprocess.run(
                ["git", "-C", str(folder), "checkout", "-q", "."], check=True
            )
            return self.passes, "", set()

        for name, value in (
            ("GUEST_WORKTREE_DIR", self.root / "worktrees"),
            ("PULL_CHECKS", self.root / "pull-checks.json"),
            ("detect_smoke_test_command", lambda *_: ["check"]),
            ("_run_smoke_test", smoke),
            ("release_time", lambda *_a, **_k: None),
        ):
            self.enterContext(mock.patch.object(autopilot, name, value))

    def git(self, *args: str) -> str:
        done = subprocess.run(
            ["git", "-C", str(self.repo), *args],
            check=True,
            capture_output=True,
            text=True,
        )
        return done.stdout.strip()

    def lock(self, version: str) -> None:
        (self.repo / "uv.lock").write_text(LOCK.replace("3.2.2", version))

    def propose(
        self, number: int = 5, version: str = "3.3.0", files: tuple = (), **more
    ):
        self.git("checkout", "-q", "-b", f"pr-{number}")
        self.lock(version)
        for name in files:
            (self.repo / name).write_text("x")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "bump")
        head = self.git("rev-parse", "HEAD")
        self.git("push", "-q", "origin", f"HEAD:refs/pull/{number}/head")
        self.git("checkout", "-q", "main")
        self.git("branch", "-q", "-D", f"pr-{number}")
        checks = more.pop("checks", "SUCCESS")
        node = pull(number, checks, headRefOid=head, **more)
        found = {
            "slug": "me/app",
            "name": "app",
            "path": str(self.repo),
            "pulls": [github_alerts._pull(node)],
        }
        return (
            found
            | {"alerts": [], "secrets": [], "code": [], "off": [], "complete": True}
            | {"public": False}
        )

    def run_pulls(self, repo: dict, apply: bool = True) -> tuple[dict, dict]:
        update = {
            "package": "dom-utils",
            "latest": "3.3.0",
            "owner_path": str(self.repo),
        }
        self.overview = {
            "projects": [
                {"name": "app", "path": str(self.repo), "policy": "auto"}
                | {"updates": [update | {"route": "automatic", "risk": "review"}]}
            ]
        }
        autopilot.run_pulls([repo], self.overview, apply=apply)
        (event,) = autopilot.run_github([repo], self.overview)
        return event, self.overview["projects"][0]["updates"][0]

    def test_a_checked_pull_request_replaces_the_update_of_the_autopilot(self):
        before = self.git("rev-parse", "HEAD"), self.git("status", "--porcelain")
        repo = self.propose()
        event, update = self.run_pulls(repo)
        self.assertIn("is ready to merge", event["title"])
        self.assertIn(
            "dom-utils 3.3.0. It passed the project check here", event["detail"]
        )
        self.assertTrue(update["snoozed"])
        self.assertIn("3.3.0", self.checks[0])
        self.assertEqual(
            (self.git("rev-parse", "HEAD"), self.git("status", "--porcelain")), before
        )
        # The same commits are not checked twice. A dry run shows the last answer.
        self.run_pulls(repo)
        self.assertIn("ready", self.run_pulls(repo, apply=False)[0]["title"])
        self.assertEqual(len(self.checks), 1)

    def test_after_a_failed_check_the_autopilot_tries_its_own(self):
        self.passes = False
        event, update = self.run_pulls(self.propose())
        self.assertIn("fails the project check here", event["title"])
        self.assertNotIn("pull", event)
        self.assertNotIn("snoozed", update)

    def test_the_check_runs_on_the_result_of_the_merge(self):
        repo = self.propose()
        (self.repo / "pyproject.toml").write_text("moved")
        self.git("commit", "-qam", "main moved")
        self.git("push", "-q", "origin", "main")
        self.assertIn("ready", self.run_pulls(repo)[0]["title"])
        self.assertEqual(len(self.checks), 1)

    def test_code_of_a_new_release_does_not_run(self):
        repo = self.propose()
        repo["pulls"][0]["committed"] = "2999-01-01T00:00:00Z"
        event, update = self.run_pulls(repo)
        self.assertEqual((event["severity"], self.checks), ("info", []))
        self.assertTrue(update["snoozed"])
        with mock.patch.object(
            autopilot, "release_time", lambda *_a, **_k: "2020-01-01T00:00:00Z"
        ):
            self.assertIn("ready", self.run_pulls(repo)[0]["title"])

    def test_a_pull_request_that_changes_code_never_runs_here(self):
        event, _ = self.run_pulls(self.propose(files=("evil.py",)))
        self.assertEqual(self.checks, [])
        self.assertIn("more than dependency files", event["detail"])

    def test_only_the_app_itself_inside_the_repository_counts(self):
        person = {"__typename": "User", "login": "dependabot"}
        for more in ({"author": person}, {"isCrossRepository": True}):
            with self.subTest(more=more):
                node = pull(1, "SUCCESS") | more
                self.assertFalse(github_alerts._is_dependabot(node))

    def test_what_the_update_branch_has_is_only_a_note(self):
        repo = self.propose()
        self.git("checkout", "-q", "-b", "autopilot/deps")
        self.lock("3.4.0")
        self.git("commit", "-qam", "deps")
        self.git("checkout", "-q", "main")
        event, _ = self.run_pulls(repo)
        self.assertEqual(event["severity"], "info")
        self.assertIn("already on autopilot/deps", event["title"])
        self.assertEqual(self.checks, [])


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
