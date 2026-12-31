"""Tests for `stars.py`. All repositories and packages are invented. GitHub is a function here."""

from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

import packages
import stars

NOTE = """---
radar: adopt
sources:
  - "https://github.com/clay/potter"
  - "https://github.com/other/cited"
---

## At a glance

| Field | Value |
|---|---|
| Area | Tools |
"""

RADAR = """# Tooling radar

| Tool | Category | Status | Replaces | Brew | URL | Notes |
|---|---|---|---|---|---|---|
| Kiln | CLI | watching | — | — | https://github.com/clay/kiln | Hot. |
"""


def starred(name: str) -> dict:
    return {
        "starred_at": "2026-12-01T10:00:00Z",
        "repo": {
            "full_name": name,
            "description": None,
            "language": None,
            "topics": ["clay"],
            "license": None,
            "stargazers_count": 3,
        },
    }


def node(name: str) -> dict:
    return {
        "nameWithOwner": name,
        "repositoryTopics": {"nodes": [{"topic": {"name": "clay"}}]},
    }


class FakeGitHub:
    """Answers like `gh`. `renamed` maps an old name to its current one. `missing` has no answer."""

    def __init__(self, stars_count: int = 0):
        self.pages = [starred(f"many/repo{i}") for i in range(stars_count)]
        self.pages += [starred("Clay/Potter")]
        self.own = [
            {"nameWithOwner": "me/tool", "description": "Mine", "parent": None},
            {
                "nameWithOwner": "me/wheel",
                "parent": {"name": "wheel", "owner": {"login": "clay"}},
            },
        ]
        self.renamed = {"old/glaze": "clay/glaze"}
        self.missing = {"gone/away"}
        self.looked_up: list[str] = []

    def __call__(self, args: list[str]):
        if args == ["api", "user"]:
            return {"login": "me"}
        if args[0] == "repo":
            return self.own
        if args[-1].endswith("community-plugins.json"):
            return [{"id": "glaze-notes", "repo": "clay/glaze"}]
        if args[0] == "search":
            pull = {"repository": {"nameWithOwner": "clay/kiln"}}
            return [pull | {"state": "merged"}, pull | {"state": "closed"}]
        if "user/starred" in args[-1]:
            number = int(args[-1].rsplit("=", 1)[1])
            return self.pages[(number - 1) * stars.PAGE : number * stars.PAGE]
        query = args[-1]
        if "repositoriesContributedTo" in query:
            nodes = [{"nameWithOwner": "team/site"}]
            return {"data": {"viewer": {"repositoriesContributedTo": {"nodes": nodes}}}}
        data = {}
        for part in query.split("repository(owner:")[1:]:
            owner, name = part.split(",name:")[0], part.split(",name:")[1].split(")")[0]
            full = f"{json.loads(owner)}/{json.loads(name)}"
            self.looked_up.append(full)
            data[f"r{len(data)}"] = (
                None if full in self.missing else node(self.renamed.get(full, full))
            )
        return {"data": data}


class StarsTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="sjel-stars-")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.write("notes/Potter.md", NOTE)
        self.write("Tooling-Radar.md", RADAR)
        (self.root / "dev").mkdir()
        (self.root / "home").mkdir()

    def write(self, path: str, text: str) -> None:
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text, encoding="utf-8")

    def project(self, name: str, repository: object) -> None:
        (self.root / "dev" / name / ".git").mkdir(parents=True)
        self.write(f"dev/{name}/package.json", '{"dependencies": {"clay": "^1"}}')
        package = json.dumps({"repository": repository})
        self.write(f"dev/{name}/node_modules/clay/package.json", package)

    def build(
        self, github: FakeGitHub | None = None, brew: dict | None = None
    ) -> dict[str, dict]:
        data = stars.build_stars(
            ask=github or FakeGitHub(),
            brew=lambda: brew or {},
            home=self.root / "home",
            dev_root=self.root / "dev",
            notes_dir=self.root / "notes",
            radar=self.root / "Tooling-Radar.md",
            security_dir=self.root / "scan",
            vault=self.root / "vault",
            applications=self.root / "Applications",
            npm_global=self.root / "npm-global",
            custom_groups={"mill/": "Client work", "far": "Client work"},
        )
        self.groups = data["groups"]
        self.packages = {p["id"]: p for p in data["packages"]}
        return {r["name"]: r for r in data["repositories"]}

    def test_each_project_has_its_group_and_the_settings_name_absent_ones(self):
        self.project("own/kiln", "clay/potter")
        self.project("mill/shop", "clay/potter")
        self.build()
        self.assertEqual(
            self.groups,
            {
                "far": "Client work",
                "mill/": "Client work",
                "mill/shop": "Client work",
                "own/kiln": "Personal & Home",
            },
        )

    def test_names_from_every_form_of_address(self):
        for url in (
            "https://github.com/clay/potter",
            "git+https://github.com/clay/potter.git",
            "git@github.com:clay/potter.git",
            "github:clay/potter",
            "clay/potter",
            "https://github.com/clay/potter/releases/download/v1/potter.zip",
            {"type": "git", "url": "git://github.com/clay/potter.git#main"},
        ):
            self.assertEqual(stars.repo_name(url), "clay/potter", url)
        for url in (
            None,
            "",
            "https://example.com/a/b",
            "https://github.com/sponsors/clay",
        ):
            self.assertIsNone(stars.repo_name(url), url)

    def test_every_page_of_stars_is_read(self):
        found = self.build(FakeGitHub(stars_count=stars.PAGE * stars.PARALLEL + 5))
        count = sum(bool(r["starred_at"]) for r in found.values())
        self.assertEqual(count, stars.PAGE * stars.PARALLEL + 6)

    def test_a_fork_counts_for_the_original(self):
        found = self.build()
        self.assertEqual(found["clay/wheel"]["fork"], "me/wheel")
        self.assertNotIn("me/wheel", found)
        self.assertTrue(found["me/tool"]["own"])

    def test_contributions(self):
        found = self.build()
        self.assertEqual(
            found["clay/kiln"]["contributed"], {"merged": 1, "open": 0, "closed": 1}
        )
        self.assertEqual(
            found["team/site"]["contributed"], {"merged": 0, "open": 0, "closed": 0}
        )
        self.assertIsNone(found["Clay/Potter"]["contributed"])

    def test_verdicts_ignore_a_cited_repository(self):
        found = self.build()
        potter = found["Clay/Potter"]
        self.assertEqual((potter["technology"], potter["verdict"]), ("Potter", "adopt"))
        self.assertEqual(found["clay/kiln"]["radar"], "watching")
        self.assertNotIn("other/cited", found)

    def test_a_project_uses_the_repository_of_its_package(self):
        self.project("own/alpha", "git+https://github.com/CLAY/potter.git")
        self.assertEqual(
            self.build()["Clay/Potter"]["uses"],
            [{"by": "own/alpha", "package": "npm:clay"}],
        )

    def test_the_packages_of_a_fork_are_not_mine(self):
        self.project("forks/beta", "clay/potter")
        self.assertEqual(self.build()["Clay/Potter"]["uses"], [])

    def test_a_renamed_repository_appears_once_and_a_deleted_one_not_at_all(self):
        self.project("own/alpha", "old/glaze")
        self.project("own/beta", "clay/glaze")
        self.project("own/gamma", "gone/away")
        found = self.build()
        self.assertEqual(
            [u["by"] for u in found["clay/glaze"]["uses"]], ["own/alpha", "own/beta"]
        )
        self.assertFalse({"old/glaze", "gone/away"} & set(found))

    def test_homebrew_counts_only_what_was_asked_for(self):
        def formula(name: str, asked: bool) -> dict:
            home = f"https://github.com/brew/{name}"
            return {
                "name": name,
                "homepage": home,
                "installed": [{"installed_on_request": asked}],
            }

        cask = {
            "token": "studio",
            "homepage": "https://x.invalid",
            "url": "https://github.com/brew/studio/a.dmg",
        }
        found = self.build(
            brew={
                "formulae": [formula("bowl", True), formula("mud", False)],
                "casks": [cask],
            }
        )
        self.assertEqual(
            found["brew/bowl"]["uses"], [{"by": "Homebrew", "package": "brew:bowl"}]
        )
        self.assertIn("brew/studio", found)
        self.assertNotIn("brew/mud", found)

    def test_a_python_package_prefers_its_source_link(self):
        self.write(
            "site/Clay_Kit-1.0.dist-info/METADATA",
            "Name: clay-kit\nProject-URL: Docs, https://github.com/clay/docs\n"
            "Project-URL: Source, https://github.com/clay/kit\n\nhttps://github.com/body/text\n",
        )
        facts = packages._pypi(self.root / "site", "clay-kit")
        self.assertEqual(facts["repository"], "clay/kit")

    def test_the_package_list_joins_projects_and_this_mac(self):
        self.project("own/alpha", "clay/potter")
        self.project("own/beta", "clay/potter")
        self.write(
            "npm-global/clay/package.json",
            '{"version": "2.0.0", "description": "Shapes clay"}',
        )
        self.write("npm-global/npm/package.json", '{"version": "11.0.0"}')
        self.build()
        clay = self.packages["npm:clay"]
        self.assertEqual(
            [use["by"] for use in clay["uses"]], ["own/alpha", "own/beta", "This Mac"]
        )
        self.assertEqual(clay["uses"][-1]["version"], "2.0.0")
        self.assertEqual(clay["repository"], "Clay/Potter")
        self.assertEqual(clay["description"], "Shapes clay")
        self.assertEqual((clay["technology"], clay["verdict"]), ("Potter", "adopt"))
        self.assertNotIn("npm:npm", self.packages)

    def test_a_package_without_a_repository_is_listed(self):
        self.write("dev/own/alpha/.git/HEAD", "")
        self.write("dev/own/alpha/package.json", '{"dependencies": {"mud": "^1"}}')
        self.build()
        self.assertEqual(self.packages["npm:mud"]["repository"], "")
        self.assertEqual(self.packages["npm:mud"]["uses"][0]["by"], "own/alpha")

    def test_apps_without_a_cask_and_with_a_broken_property_list(self):
        plist = '<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>3.1</string></dict></plist>'
        self.write("Applications/Oven.app/Contents/Info.plist", plist)
        self.write("Applications/Bad.app/Contents/Info.plist", "<plist><dict>&")
        self.write("Applications/Studio.app/Contents/Info.plist", plist)
        cask = {"token": "studio", "artifacts": [{"app": ["Studio.app"]}]}
        self.build(brew={"casks": [cask]})
        apps = {i: p["uses"][0]["version"] for i, p in self.packages.items()}
        self.assertEqual(apps, {"app:Bad": "", "app:Oven": "3.1", "cask:studio": ""})

    def test_open_findings_reach_the_package_but_not_from_a_fork(self):
        self.project("own/alpha", "clay/potter")
        self.project("forks/beta", "clay/potter")
        self.write(
            "scan/targets.csv", "name,kind,version\nown/alpha,repo,\nforks/beta,repo,\n"
        )
        row = "{},package-lock.json,clay,1.0,{},{},normal\n"
        self.write(
            "scan/findings.csv",
            "target,location,package,version,vuln,severity,priority\n"
            + row.format("own/alpha", "V-1", "Low")
            + row.format("own/alpha", "V-2", "High")
            + row.format("forks/beta", "V-3", "Critical"),
        )
        self.build()
        self.assertEqual(
            self.packages["npm:clay"]["findings"], {"urgent": 0, "low": 1, "high": 1}
        )

    def test_obsidian_plugins_and_cargo_tools_find_their_repository(self):
        self.write(
            "vault/.obsidian/plugins/x/manifest.json",
            '{"id": "glaze-notes", "name": "Glaze Notes", "version": "1.2"}',
        )
        self.write(
            "home/.cargo/.crates2.json",
            '{"installs": {"kiln 0.1.0 (git+https://github.com/clay/kiln#abc)": {}}}',
        )
        found = self.build()
        self.assertEqual(self.packages["obsidian:glaze-notes"]["name"], "Glaze Notes")
        self.assertEqual(
            found["clay/glaze"]["uses"],
            [{"by": "Obsidian", "package": "obsidian:glaze-notes"}],
        )
        self.assertEqual(
            found["clay/kiln"]["uses"], [{"by": "Cargo", "package": "cargo:kiln"}]
        )

    def test_a_failed_answer_is_an_error(self):
        def broken(args: list[str]):
            raise RuntimeError("GitHub: not signed in")

        with self.assertRaisesRegex(RuntimeError, "not signed in"):
            stars.build_stars(ask=broken, home=self.root, dev_root=self.root / "dev")


if __name__ == "__main__":
    unittest.main()
