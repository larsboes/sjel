"""Tests for `stack.py`. All notes, projects and findings are invented and live in a temporary folder."""

import _test_home  # noqa: F401  isolates HOME before the tool modules load

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import stack

OVERVIEW = """---
type: moc
---

# Technologies

### Tools

| For this job | Use | Because | Instead of | Where and status |
|---|---|---|---|---|
| shape clay | [[Potter]] | It is quick. | hands | adopt. Everywhere |
| fire clay | [Kiln](https://example.com/kiln) | It is hot. | an open fire, Sun (inferred) | In use: `alpha` |

### Paint

| For this job | Use | Because | Instead of | Where and status |
|---|---|---|---|---|
| glaze clay | Glaze | It shines. | none | Nowhere |

## Names

| Technology | Connects to | Packages |
|---|---|---|
| Kiln | [[Potter]], Glaze (inferred) | `pypi:Kiln_Kit`, `brew:kiln` |
| Glaze | none | `file:glaze.toml` |
"""

POTTER = """---
type: concept
radar: adopt
summary: "Potter shapes \\"clay\\"."
sources:
  - "https://example.com/potter"
  - "http://example.com/plain"
---

# Potter

## At a glance

| Field | Value |
|---|---|
| Area | Tools |
| Use it for | shape clay |
| Instead of | hands |
| Connects to | [[Kiln\\|the kiln]] |
| Packages | `npm:potter`, `npm:@potter/kit`, `cargo:potter` |
| Verdict | Proposed by an agent. Not confirmed. |
"""

TARGETS = """name,kind,path,version
own/alpha,repo,/x,
own/mono,repo,/x,
brew/kiln,brew,/x,3.1.0
Potter,app,/x,9.0
"""

FINDINGS = """target,package,version,vuln,severity,fixed_in,url,priority,location
own/alpha,potter,1.2.0,CVE-1,medium,1.2.1,https://example.com/1,review,bun.lock
own/alpha,potter,1.2.0,CVE-1,medium,1.2.1,https://example.com/1,review,web/bun.lock
own/alpha,potter,1.2.0,CVE-2,high,,,urgent,bun.lock
own/alpha,potter,4.0,CVE-3,high,,,urgent,uv.lock
own/alpha,stdlib,1.0,CVE-4,low,,,low,node_modules/@potter/kit/bin/tool
own/mono,kiln-kit,2.0,CVE-5,low,,,low,packages/oven/uv.lock
brew/kiln,stdlib,1.0,CVE-6,high,,,urgent,bin/kiln
Potter,stdlib,1.0,CVE-7,high,,,urgent,Contents/x
"""


class StackTestCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="sjel-stack-")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.notes = self.root / "vault" / "Knowledge" / "Technologies"
        self.dev = self.root / "dev"
        self.scan = self.root / "scan"
        self.write(self.notes / "Technologies.md", OVERVIEW)
        self.write(self.notes / "Potter.md", POTTER)
        self.write(self.scan / "targets.csv", TARGETS)
        self.write(self.scan / "findings.csv", FINDINGS)
        self.write(self.scan / "scan.json", '{"scanned": "2026-12-20T09:00:00"}')
        self.dev.mkdir()

    def write(self, path: Path, text: str) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def repo(self, name: str, files: dict[str, str]) -> None:
        (self.dev / name / ".git").mkdir(parents=True)
        for path, text in files.items():
            self.write(self.dev / name / path, text)

    def build(self) -> dict:
        return stack.build_stack(
            notes_dir=self.notes, dev_root=self.dev, security_dir=self.scan
        )

    def tech(self, data: dict, name: str) -> dict:
        return next(t for t in data["technologies"] if t["name"] == name)


class NoteTests(StackTestCase):
    def problems(self) -> list[tuple[str, str]]:
        _, _, problems = stack.read_technologies(self.notes)
        return [(p["note"], p["message"]) for p in problems]

    def test_reads_a_note_and_the_rows_without_one(self):
        technologies, areas, problems = stack.read_technologies(self.notes)
        self.assertEqual(problems, [])
        self.assertEqual(areas, ["Tools", "Paint"])
        found = {t["name"]: t for t in technologies}
        potter = found["Potter"]
        self.assertEqual(potter["because"], 'Potter shapes "clay".')
        self.assertEqual((potter["verdict"], potter["proposed"]), ("adopt", True))
        self.assertEqual(potter["links"], ["https://example.com/potter"])
        self.assertEqual(potter["connects_to"], [{"name": "Kiln", "inferred": False}])
        self.assertEqual(potter["note"], "Knowledge/Technologies/Potter")
        kiln = found["Kiln"]
        self.assertFalse(kiln["has_note"])
        self.assertEqual(kiln["use"], "fire clay")
        self.assertEqual(kiln["verdict"], "", "a table row is no verdict")
        self.assertEqual(kiln["links"], ["https://example.com/kiln"])
        self.assertEqual(kiln["packages"], ["pypi:kiln-kit", "brew:kiln"])
        self.assertEqual(
            kiln["instead_of"],
            [
                {"name": "an open fire", "inferred": False},
                {"name": "Sun", "inferred": True},
            ],
        )

    def test_a_confirmed_verdict_is_not_proposed(self):
        text = POTTER.replace("Proposed by an agent. Not confirmed.", "Confirmed.")
        self.write(self.notes / "Potter.md", text)
        self.assertFalse(stack.read_technologies(self.notes)[0][0]["proposed"])

    def test_a_malformed_note_is_reported_and_stays_in_the_list(self):
        self.write(self.notes / "Bare.md", "# Bare\n")
        self.write(
            self.notes / "Potter.md",
            POTTER.replace("radar: adopt", "radar: maybe")
            .replace("| Instead of | hands |\n", "")
            .replace("`npm:potter`", "`potter`"),
        )
        (self.notes / "Broken.md").write_bytes(b"\xff\xfe\x00")
        found = {t["name"] for t in stack.read_technologies(self.notes)[0]}
        self.assertLessEqual({"Bare", "Broken", "Potter"}, found)
        problems = self.problems()
        for expected in (
            ("Bare", "has no table under `## At a glance`"),
            ("Broken", "cannot be read: UnicodeDecodeError"),
            ("Potter", "`radar:` is not one of adopt, trial, assess, hold"),
            ("Potter", "has no row `Instead of`"),
            ("Potter", "`potter` is not a package identifier"),
            ("Technologies", "does not list Bare"),
        ):
            self.assertIn(expected, problems)

    def test_a_malformed_overview_is_reported(self):
        text = (
            OVERVIEW.replace(
                "| glaze clay | Glaze | It shines. | none | Nowhere |",
                "| glaze clay | Glaze |",
            )
            .replace("| shape clay |", "| bake clay |")
            .replace("| Kiln | [[Potter]]", "| Kiln | [[Wheel]]")
        )
        self.write(self.notes / "Technologies.md", text)
        problems = self.problems()
        for expected in (
            ("Technologies", "a row in `Paint` has 2 cells, not 5: glaze clay"),
            ("Technologies", "the job of Potter differs from its note"),
            (
                "Technologies",
                "the package row of Glaze needs a row without its own note above",
            ),
            ("Kiln", "connects to Wheel, which is not in the list"),
        ):
            self.assertIn(expected, problems)

    def test_a_missing_folder_is_a_problem_and_not_an_empty_list(self):
        _, _, problems = stack.read_technologies(self.root / "gone")
        self.assertEqual(len(problems), 1)

    def test_a_table_in_a_code_block_is_no_table(self):
        text = "```\n| a | b |\n```\n| c | d |\n|---|---|\n"
        self.assertEqual(stack._tables(text), [("", "", [["c", "d"]])])


class MatchTests(StackTestCase):
    def uses(self, name: str) -> dict[str, list]:
        projects = self.tech(self.build(), name)["projects"]
        return {
            p["name"]: [(u["id"], u["folder"], u["versions"]) for u in p["uses"]]
            for p in projects
        }

    def test_npm_versions_come_from_the_lockfile_of_the_workspace(self):
        self.repo(
            "own/alpha",
            {
                "package.json": '{"name": "alpha", "dependencies": {"potter": "^1.0.0", "potter-old": "npm:potter@0.9.0"}}',
                "bun.lock": '{"packages": {"potter": ["potter@1.2.0", "", {}, "x"], "potter-old": ["potter@0.9.0"], "@potter/kit": ["@potter/kit@5.0.0"],}}',
                "web/package.json": '{"name": "web", "devDependencies": {"@potter/kit": "5"}}',
                "node_modules/potter/package.json": '{"dependencies": {"potter": "1"}}',
            },
        )
        self.repo(
            "own/beta",
            {
                "package.json": '{"dependencies": {"potter": "^2"}}',
                "package-lock.json": '{"packages": {"node_modules/potter": {"version": "2.1.0"}, "app/node_modules/potter": {"version": "2.2.0"}}}',
                "app/package.json": '{"dependencies": {"potter": "~2.2"}}',
            },
        )
        self.repo("own/gamma", {"package.json": '{"dependencies": {"potters": "1"}}'})
        self.assertEqual(
            self.uses("Potter"),
            {
                "own/alpha": [
                    ("npm:potter", "", ["1.2.0"]),
                    ("npm:potter", "", ["0.9.0"]),
                    ("npm:@potter/kit", "web", ["5.0.0"]),
                ],
                "own/beta": [
                    ("npm:potter", "", ["2.1.0"]),
                    ("npm:potter", "app", ["2.2.0"]),
                ],
            },
        )

    def test_python_cargo_and_files(self):
        self.repo(
            "own/alpha",
            {
                "pyproject.toml": '[project]\nname = "alpha"\ndependencies = ["kiln.kit[hot]>=2,<3; python_version > \'3\'"]\n[dependency-groups]\ndev = [{include-group = "x"}, "other"]',
                "uv.lock": '[[package]]\nname = "kiln-kit"\nversion = "2.4"\n',
                "engine/Cargo.toml": '[dependencies]\nclay = {package = "potter", version = "0.3"}\nlocal = {path = "../x"}\n',
                "engine/Cargo.lock": '[[package]]\nname = "potter"\nversion = "0.3.1"\n[[package]]\nname = "potter"\nversion = "0.4.0"\n',
                "a/b/glaze.toml": "",
            },
        )
        self.assertEqual(
            self.uses("Kiln"), {"own/alpha": [("pypi:kiln-kit", "", ["2.4"])]}
        )
        self.assertEqual(
            self.uses("Potter"),
            {"own/alpha": [("cargo:potter", "engine", ["0.3.1", "0.4.0"])]},
        )
        self.assertEqual(
            self.uses("Glaze"), {"own/alpha": [("file:glaze.toml", "a/b", [])]}
        )

    def test_a_package_of_a_container_folder_counts_once(self):
        self.repo(
            "own/mono",
            {
                "package.json": "{}",
                "bun.lock": '{"packages": {"potter": ["potter@1.2.0"]}}',
                "packages/oven/package.json": '{"dependencies": {"potter": "1"}}',
            },
        )
        self.assertEqual(
            self.uses("Potter"),
            {"own/mono/packages/oven": [("npm:potter", "", ["1.2.0"])]},
        )

    def test_a_broken_manifest_is_reported_and_the_rest_is_read(self):
        self.repo(
            "own/alpha",
            {
                "package.json": "{",
                "pyproject.toml": '[project]\ndependencies = ["kiln-kit"]',
            },
        )
        data = self.build()
        self.assertEqual(len(self.tech(data, "Kiln")["projects"]), 1)
        self.assertEqual(
            [(p["note"], p["message"]) for p in data["problems"]],
            [
                (
                    "own/alpha",
                    "package.json or its lockfile is malformed: JSONDecodeError",
                )
            ],
        )

    def test_go_lists_only_direct_modules(self):
        self.write(
            self.root / "go.mod",
            "module example.com/x\ngo 1.26\nrequire (\n\texample.com/clay v1.2.3\n\texample.com/dust v0.1.0 // indirect\n)\n",
        )
        self.assertEqual(
            stack._go_uses(self.root, self.root),
            [("go:example.com/clay", "v1.2.3", ["1.2.3"])],
        )

    def test_lists_only_packages_that_several_repositories_use(self):
        shared = {"shared": "1", "potter": "1", "@types/shared": "1"}
        for name in ("a", "b", "c"):
            packages = shared | ({"rare": "1"} if name != "c" else {})
            self.repo(
                f"own/{name}", {"package.json": json.dumps({"dependencies": packages})}
            )
        self.assertEqual(
            self.build()["no_note"],
            [{"package": "npm:shared", "projects": ["own/a", "own/b", "own/c"]}],
        )


class FindingTests(StackTestCase):
    def setUp(self):
        super().setUp()
        self.repo(
            "own/alpha",
            {
                "package.json": '{"dependencies": {"potter": "1", "@potter/kit": "5"}}',
                "node_modules/@potter/kit/package.json": '{"name": "@potter/kit"}',
            },
        )
        self.repo(
            "own/mono",
            {
                "packages/oven/pyproject.toml": '[project]\ndependencies = ["kiln-kit"]',
            },
        )

    def test_findings_join_by_registry_package_and_project(self):
        data = self.build()
        potter = self.tech(data, "Potter")
        # CVE-3 is a Python package of the same name. CVE-4 sits inside the binary of @potter/kit.
        self.assertEqual(
            [f["vuln"] for f in potter["findings"]], ["CVE-2", "CVE-1", "CVE-4"]
        )
        self.assertEqual(
            [f["urgent"] for f in potter["findings"]], [True, False, False]
        )
        self.assertEqual(
            potter["projects"][0]["findings"], 4, "each advisory of the project once"
        )
        kiln = self.tech(data, "Kiln")
        self.assertEqual(kiln["installed"], "3.1.0")
        self.assertEqual(
            [(f["vuln"], f["target"], f["project"]) for f in kiln["findings"]],
            [
                ("CVE-6", "brew/kiln", ""),
                ("CVE-5", "own/mono", "own/mono/packages/oven"),
            ],
        )
        self.assertEqual(
            potter["installed"], "", "an app of the same name is not the package"
        )
        self.assertEqual(data["scanned"], "2026-12-20T09:00:00")

    def test_a_missing_scan_is_reported(self):
        (self.scan / "findings.csv").unlink()
        data = self.build()
        self.assertEqual([p["note"] for p in data["problems"]], ["scan"])
        self.assertEqual(self.tech(data, "Potter")["findings"], [])


class OutputTests(StackTestCase):
    def test_never_writes_to_the_vault(self):
        vault = self.root / "vault"
        with self.assertRaises(ValueError):
            stack.write_stack({}, vault / "Areas" / "stack.json", vault=vault)
        self.assertFalse((vault / "Areas").exists())

    def test_the_command_writes_one_file_and_changes_no_note(self):
        before = {p: p.read_bytes() for p in self.root.rglob("*") if p.is_file()}
        out = self.root / "state" / "stack.json"
        run = subprocess.run(
            [
                sys.executable,
                str(Path(stack.__file__)),
                *("--notes-dir", str(self.notes), "--dev-root", str(self.dev)),
                *("--security-dir", str(self.scan), "--out", str(out)),
            ],
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertIn("- Kiln: fire clay [installed 3.1.0 · 1 finding]", run.stdout)
        self.assertEqual(
            json.loads(out.read_text())["schema_version"], stack.SCHEMA_VERSION
        )
        self.assertEqual([p.name for p in out.parent.iterdir()], ["stack.json"])
        self.assertEqual(before, {p: p.read_bytes() for p in before})


if __name__ == "__main__":
    unittest.main()
