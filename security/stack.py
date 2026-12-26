#!/usr/bin/env python3
"""Joins the technology notes of the vault with my projects and the last security scan.

The notes own the judgement: what a technology is for, its alternatives and its verdict. This tool
measures the rest: which project uses it, in which version, and with which open findings. It reads
manifests, lockfiles and the scan reports. It uses no network and never writes to the vault.

Usage:
  uv run --directory security stack.py [--json] [--no-write]
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import functools
import json
import re
import sys
import tempfile
import tomllib
from collections import defaultdict
from pathlib import Path
from typing import Any

from projects_overview import (
    DEFAULT_DEV_ROOT,
    discover_projects,
    iter_subfolders,
    resolve_update_owner,
)
from report import counted, read_json
from report_paths import DEFAULT_SECURITY_DIR, DEFAULT_VAULT

SCHEMA_VERSION = 1
NOTES_PATH = "Knowledge/Technologies"
OVERVIEW = "Technologies"
DEFAULT_NOTES_DIR = DEFAULT_VAULT / NOTES_PATH
# Not beside scan.json: that folder is in the vault, and this file can be made again at any time.
DEFAULT_OUT = Path.home() / ".local/state/sjel/security/stack.json"

NOTE_SECTION = "At a glance"
JOB_COLUMNS = ("for this job", "use", "because", "instead of", "where and status")
PACKAGE_COLUMNS = ("technology", "connects to", "packages")
VERDICTS = ("adopt", "trial", "assess", "hold")
# `file:` names a file that only users of the technology have, such as `file:uv.lock`.
ID_KINDS = ("npm", "pypi", "cargo", "go", "brew", "cask", "app", "obsidian", "file")
INFERRED = "(inferred)"
OTHER_AREA = "Other"

FOLDER_DEPTH = 3
# A package without a note is worth one when this many repositories declare it.
NO_NOTE_MIN_REPOS = 3
NO_NOTE_LIMIT = 10
SEVERITY_ORDER = ("critical", "high", "medium", "low")

_LINK = re.compile(r"\[\[([^\]|#\\]+)(?:#[^\]|\\]*)?(?:\\?\|[^\]]*)?\]\]")
_URL = re.compile(r"\[([^\]]+)\]\((https?://[^)\s]+)\)")
_REQUIREMENT = re.compile(
    r"\s*([A-Za-z0-9][A-Za-z0-9._-]*)\s*(?:\[[^\]]*\])?\s*([^;]*)"
)


# --- Notes ---------------------------------------------------------------------------------------


def split_row(line: str) -> list[str]:
    r"""The cells of a table row. `\|` does not end a cell."""
    return [c.strip() for c in re.split(r"(?<!\\)\|", line.strip().strip("|").strip())]


def _tables(text: str) -> list[tuple[str, str, list[list[str]]]]:
    """Each table with its level 2 and level 3 heading. A code block holds no table."""
    found: list[tuple[str, str, list[list[str]]]] = []
    section = sub = ""
    fenced = open_table = False
    for line in text.splitlines():
        if line.lstrip().startswith(("```", "~~~")):
            fenced = not fenced
        if fenced:
            open_table = False
        elif line.startswith("|"):
            if not open_table:
                found.append((section, sub, []))
            open_table = True
            cells = split_row(line)
            if not all(re.fullmatch(r":?-+:?", c) for c in cells):
                found[-1][2].append(cells)
        else:
            open_table = False
            if line.startswith("## "):
                section, sub = line[3:].strip(), ""
            elif line.startswith("### "):
                sub = line[4:].strip()
    return found


def _frontmatter(text: str) -> dict[str, Any]:
    """The scalars and the string lists of the frontmatter, which is all that the notes use."""
    match = re.match(r"---\n(.*?)\n---(?:\n|$)", text, re.S)
    fields: dict[str, Any] = {}
    key = ""
    for line in (match.group(1) if match else "").splitlines():
        if item := re.match(r"\s+-\s+(.*)", line):
            if isinstance(fields.get(key), list):
                fields[key].append(_unquote(item.group(1)))
        elif pair := re.match(r"([\w-]+):\s*(.*)", line):
            key = pair.group(1)
            fields[key] = _unquote(pair.group(2)) if pair.group(2) else []
    return fields


def _unquote(value: str) -> str:
    value = value.strip()
    if value.startswith('"'):
        try:
            return str(json.loads(value))
        except ValueError:
            pass
    return value.strip("\"'")


def plain(cell: str) -> str:
    """The text of a cell without links and code marks."""
    text = _LINK.sub(lambda m: m.group(1).rsplit("/", 1)[-1], cell)
    text = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", text)
    return text.replace("`", "").replace(r"\|", "|").strip()


def _none(cell: str) -> bool:
    return plain(cell).lower().rstrip(".") in ("", "none", "—", "-")


def names(cell: str) -> list[dict[str, Any]]:
    """A comma-separated list of names. `(inferred)` marks one that no source states."""
    if _none(cell):
        return []
    items = []
    for part in plain(cell).split(","):
        name = part.replace(INFERRED, "").strip()
        if name:
            items.append({"name": name, "inferred": INFERRED in part})
    return items


def identifiers(cell: str) -> tuple[list[str], list[str]]:
    """The valid package identifiers of a cell, normalized, and the parts that are not one."""
    good, bad = [], []
    for part in [] if _none(cell) else plain(cell).split(","):
        kind, _, name = part.strip().partition(":")
        if kind in ID_KINDS and name.strip():
            good.append(f"{kind}:{_package_name(kind, name.strip())}")
        else:
            bad.append(part.strip())
    return good, bad


def _package_name(kind: str, name: str) -> str:
    # PyPI treats `Foo_Bar` and `foo-bar` as one name.
    return re.sub(r"[-_.]+", "-", name).lower() if kind == "pypi" else name


def _technology(name: str, note: str, has_note: bool) -> dict[str, Any]:
    return {
        "name": name,
        "note": note,
        "has_note": has_note,
        "area": OTHER_AREA,
        "use": "",
        "because": "",
        "where": "",
        "verdict": "",
        "proposed": False,
        "instead_of": [],
        "connects_to": [],
        "packages": [],
        "links": [],
    }


def read_note(path: Path) -> tuple[dict[str, Any], list[str]]:
    """One technology note and what is wrong with it. A broken note keeps its readable parts."""
    tech = _technology(path.stem, f"{NOTES_PATH}/{path.stem}", True)
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        return tech, [f"cannot be read: {type(exc).__name__}"]
    problems = []
    fields = _frontmatter(text)
    tech["because"] = str(fields.get("summary") or "")
    sources = fields.get("sources")
    tech["links"] = [s for s in sources or [] if s.startswith("https://")]
    radar = str(fields.get("radar") or "")
    if radar in VERDICTS:
        tech["verdict"] = radar
    else:
        problems.append(f"`radar:` is not one of {', '.join(VERDICTS)}")

    table = next((t for s, _, t in _tables(text) if s == NOTE_SECTION), None)
    if table is None:
        return tech, [*problems, f"has no table under `## {NOTE_SECTION}`"]
    rows = {}
    for cells in table:
        if len(cells) == 2:
            rows[plain(cells[0]).lower()] = cells[1]
        else:
            problems.append(
                f"a row under `{NOTE_SECTION}` has {counted(len(cells), 'cell')}, not 2"
            )
    for row in ("area", "use it for", "instead of", "connects to", "packages"):
        if row not in rows:
            problems.append(f"has no row `{row.capitalize()}`")
    tech["area"] = plain(rows.get("area", "")) or OTHER_AREA
    tech["use"] = plain(rows.get("use it for", ""))
    tech["instead_of"] = names(rows.get("instead of", ""))
    tech["connects_to"] = names(rows.get("connects to", ""))
    tech["packages"], bad = identifiers(rows.get("packages", ""))
    problems += [f"`{b}` is not a package identifier" for b in bad]
    tech["proposed"] = (
        plain(rows.get("verdict", "")).lower().startswith(("proposed", "not confirmed"))
    )
    return tech, problems


def read_technologies(
    notes_dir: Path,
) -> tuple[list[dict[str, Any]], list[str], list[dict[str, str]]]:
    """The technologies, the areas in the order of the overview, and the problems per note."""
    problems: list[dict[str, str]] = []

    def report(note: str, message: str) -> None:
        problems.append({"note": note, "message": message})

    if not notes_dir.is_dir():
        report(OVERVIEW, f"the folder {notes_dir} does not exist")
        return [], [], problems
    found: dict[str, dict[str, Any]] = {}
    for path in sorted(notes_dir.glob("*.md"), key=lambda p: p.stem.lower()):
        if path.stem == OVERVIEW:
            continue
        tech, issues = read_note(path)
        found[path.stem] = tech
        for issue in issues:
            report(path.stem, issue)

    areas: list[str] = []
    listed: set[str] = set()
    try:
        tables = _tables((notes_dir / f"{OVERVIEW}.md").read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError) as exc:
        report(OVERVIEW, f"cannot be read: {type(exc).__name__}")
        return list(found.values()), areas, problems
    packages: list[list[str]] = []
    for _, area, table in tables:
        header = tuple(plain(c).lower() for c in table[0]) if table else ()
        if header == PACKAGE_COLUMNS:
            packages += table[1:]
        if header != JOB_COLUMNS:
            continue
        if area not in areas:
            areas.append(area)
        for cells in table[1:]:
            if len(cells) != len(JOB_COLUMNS):
                report(
                    OVERVIEW,
                    f"a row in `{area}` has {counted(len(cells), 'cell')}, not {len(JOB_COLUMNS)}: {plain(cells[0])}",
                )
                continue
            job, use, because, instead, where = cells
            name = plain(use)
            if not name or not plain(job):
                report(OVERVIEW, f"a row in `{area}` has no job or no name")
                continue
            if name in listed:
                report(OVERVIEW, f"lists {name} twice")
                continue
            listed.add(name)
            if known := found.get(name):
                # The note owns these. A second copy is only useful while it agrees.
                for label, mine, theirs in (
                    ("job", plain(job), known["use"]),
                    ("area", area, known["area"]),
                    ("alternatives", names(instead), known["instead_of"]),
                ):
                    if mine != theirs and known["use"]:
                        report(OVERVIEW, f"the {label} of {name} differs from its note")
                continue
            tech = _technology(name, f"{NOTES_PATH}/{OVERVIEW}", False)
            if link := _LINK.search(use):
                tech["note"] = link.group(1)
            tech |= {
                "area": area,
                "use": plain(job),
                "because": plain(because),
                "where": plain(where),
                "instead_of": names(instead),
                "links": [m.group(2) for m in _URL.finditer(use)],
            }
            found[name] = tech
    for name, tech in found.items():
        if tech["has_note"] and name not in listed:
            report(OVERVIEW, f"does not list {name}")
        if tech["area"] not in areas:
            report(name, f"`{tech['area']}` is not an area of the overview")

    described: set[str] = set()
    for cells in packages:
        name = plain(cells[0])
        if len(cells) != len(PACKAGE_COLUMNS):
            report(OVERVIEW, f"the package row of {name} has the wrong columns")
        elif name not in found or found[name]["has_note"]:
            report(
                OVERVIEW,
                f"the package row of {name} needs a row without its own note above",
            )
        else:
            described.add(name)
            found[name]["connects_to"] = names(cells[1])
            found[name]["packages"], bad = identifiers(cells[2])
            for b in bad:
                report(OVERVIEW, f"`{b}` of {name} is not a package identifier")
    for name, tech in found.items():
        if not tech["has_note"] and name not in described:
            report(OVERVIEW, f"has no package row for {name}")
        for link in tech["connects_to"]:
            if link["name"] not in found:
                report(name, f"connects to {link['name']}, which is not in the list")
    return list(found.values()), areas, problems


# --- Projects ------------------------------------------------------------------------------------


@functools.lru_cache(maxsize=None)
def _load(path: Path) -> dict[str, Any]:
    """A JSON or TOML file. `bun.lock` is JSON with trailing commas. Raises ValueError if broken."""
    text = path.read_text(encoding="utf-8")
    if path.name == "bun.lock":
        text = re.sub(r",(\s*[}\]])", r"\1", text)
    data = (
        json.loads(text)
        if path.suffix == ".json" or path.name == "bun.lock"
        else tomllib.loads(text)
    )
    if not isinstance(data, dict):
        raise ValueError("not an object")
    return data


def _dict(value: Any) -> dict[str, Any]:
    return value if isinstance(value, dict) else {}


def _find_up(folder: Path, root: Path, *file_names: str) -> Path | None:
    """The nearest lockfile. A workspace keeps one lockfile above its packages."""
    for directory in (folder, *folder.parents):
        for name in file_names:
            if (directory / name).is_file():
                return directory / name
        if directory == root:
            return None
    return None


def _npm_version(
    lock: Path | None, folder: Path, alias: str, manifest_name: str
) -> list[str]:
    if lock is None:
        return []
    packages = _dict(_load(lock).get("packages"))
    if lock.name == "bun.lock":
        entry = packages.get(f"{manifest_name}/{alias}") or packages.get(alias)
        return [str(entry[0]).rsplit("@", 1)[-1]] if entry else []
    base = folder.relative_to(lock.parent)
    for directory in (base, *base.parents):
        entry = packages.get((directory / "node_modules" / alias).as_posix())
        if entry and entry.get("version"):
            return [str(entry["version"])]
    return []


def _locked_versions(lock: Path | None, kind: str, name: str) -> list[str]:
    """Every locked version of a package in `uv.lock` or `Cargo.lock`."""
    if lock is None:
        return []
    return sorted(
        {
            str(p.get("version"))
            for p in _load(lock).get("package", [])
            if _package_name(kind, str(p.get("name"))) == name and p.get("version")
        }
    )


def _npm_uses(folder: Path, root: Path) -> list[tuple[str, str, list[str]]]:
    manifest = _load(folder / "package.json")
    lock = _find_up(folder, root, "bun.lock", "package-lock.json")
    uses = []
    for group in ("dependencies", "devDependencies", "optionalDependencies"):
        for alias, spec in _dict(manifest.get(group)).items():
            spec = str(spec)
            if spec.startswith(("workspace:", "file:", "link:")):
                continue
            name = alias
            if spec.startswith("npm:"):  # "typescript-6": "npm:typescript@6.0.3"
                name, _, spec = spec[4:].rpartition("@")
                name, spec = (name, spec) if name else (spec, "")
            version = _npm_version(lock, folder, alias, str(manifest.get("name", "")))
            uses.append((f"npm:{name}", spec, version))
    return uses


def _pypi_uses(folder: Path, root: Path) -> list[tuple[str, str, list[str]]]:
    data = _load(folder / "pyproject.toml")
    project = _dict(data.get("project"))
    own = _package_name("pypi", str(project.get("name", "")))
    declared = list(project.get("dependencies", []))
    for group in (
        *_dict(project.get("optional-dependencies")).values(),
        *_dict(data.get("dependency-groups")).values(),
    ):
        declared += group
    lock = _find_up(folder, root, "uv.lock")
    uses = []
    for requirement in declared:
        match = (
            _REQUIREMENT.match(requirement) if isinstance(requirement, str) else None
        )
        if match and (name := _package_name("pypi", match.group(1))) != own:
            uses.append(
                (
                    f"pypi:{name}",
                    match.group(2).strip(),
                    _locked_versions(lock, "pypi", name),
                )
            )
    return uses


def _cargo_uses(folder: Path, root: Path) -> list[tuple[str, str, list[str]]]:
    data = _load(folder / "Cargo.toml")
    lock = _find_up(folder, root, "Cargo.lock")
    uses = []
    for scope in (
        data,
        _dict(data.get("workspace")),
        *(_dict(t) for t in _dict(data.get("target")).values()),
    ):
        for group in ("dependencies", "dev-dependencies", "build-dependencies"):
            for alias, spec in _dict(scope.get(group)).items():
                details = _dict(spec)
                if "path" in details or details.get("workspace"):
                    continue
                name = str(details.get("package", alias))
                wanted = str(details.get("version", "") if details else spec)
                uses.append(
                    (f"cargo:{name}", wanted, _locked_versions(lock, "cargo", name))
                )
    return uses


def _go_uses(folder: Path, _root: Path) -> list[tuple[str, str, list[str]]]:
    # go.mod names the chosen version itself. `// indirect` marks what others pull in.
    text = (folder / "go.mod").read_text(encoding="utf-8")
    return [
        (f"go:{m.group(1)}", m.group(2), [m.group(2).removeprefix("v")])
        for m in re.finditer(
            r"^\s*(?:require\s+)?([\w.-]+\.\w+/\S+)\s+(v\S+)\s*$", text, re.M
        )
    ]


_MANIFEST_READERS = {
    "package.json": _npm_uses,
    "pyproject.toml": _pypi_uses,
    "Cargo.toml": _cargo_uses,
    "go.mod": _go_uses,
}


def read_projects(
    dev_root: Path, files: set[str]
) -> tuple[list[dict[str, Any]], list[dict[str, str]]]:
    """Each project with its direct packages, and with the `files` that name a technology."""
    discovered = discover_projects(dev_root)
    listed = {path for _, path, _ in discovered}
    projects, problems = [], []
    for name, path, is_sub in discovered:
        repo = path.parent.parent if is_sub else path
        try:
            # A listed subproject counts for itself, not for its repository too.
            folders = [
                path,
                *(
                    d
                    for d in iter_subfolders(path, FOLDER_DEPTH)
                    if not any(
                        p in listed
                        for p in (d, *d.parents)
                        if p != path and p.is_relative_to(path)
                    )
                ),
            ]
        except OSError as exc:
            problems.append(
                {"note": name, "message": f"cannot be read: {type(exc).__name__}"}
            )
            continue
        uses: list[dict[str, Any]] = []
        for folder in folders:
            relative = folder.relative_to(path).as_posix()
            relative = "" if relative == "." else relative
            for file, reader in _MANIFEST_READERS.items():
                if not (folder / file).is_file():
                    continue
                try:
                    found = reader(folder, repo)
                except (OSError, ValueError, TypeError, AttributeError) as exc:
                    problems.append(
                        {
                            "note": name,
                            "message": f"{relative + '/' if relative else ''}{file} or its lockfile is malformed: {type(exc).__name__}",
                        }
                    )
                    continue
                uses += [
                    {"id": i, "folder": relative, "spec": s, "versions": v}
                    for i, s, v in found
                ]
            uses += [
                {"id": f"file:{f}", "folder": relative, "spec": "", "versions": []}
                for f in sorted(files)
                if (folder / f).is_file()
            ]
        projects.append(
            {
                "name": name,
                "repo": repo.relative_to(dev_root).as_posix(),
                "path": path,
                "uses": uses,
            }
        )
    return projects, problems


# --- Findings ------------------------------------------------------------------------------------


def _finding_kind(location: str) -> str:
    """The package registry of a finding. The scan names a file, not a registry."""
    parts = Path(location).parts
    if "node_modules" in parts:
        return "npm"
    if "site-packages" in parts:
        return "pypi"
    return {
        "package.json": "npm",
        "package-lock.json": "npm",
        "bun.lock": "npm",
        "pnpm-lock.yaml": "npm",
        "yarn.lock": "npm",
        "uv.lock": "pypi",
        "Cargo.lock": "cargo",
        "go.mod": "go",
        "go.sum": "go",
    }.get(parts[-1] if parts else "", "")


def _rows(path: Path) -> list[dict[str, str]]:
    with path.open(newline="", encoding="utf-8") as fh:
        return [{k: v or "" for k, v in row.items() if k} for row in csv.DictReader(fh)]


def read_findings(
    security_dir: Path, projects: list[dict[str, Any]]
) -> tuple[
    dict[str, list[dict[str, Any]]],
    dict[str, int],
    dict[str, str],
    list[dict[str, str]],
]:
    """Open findings per identifier, their number per project, and the installed versions."""
    by_id: dict[str, list[dict[str, Any]]] = defaultdict(list)
    by_project: dict[str, int] = defaultdict(int)
    installed: dict[str, str] = {}
    try:
        targets = {r["name"]: r for r in _rows(security_dir / "targets.csv")}
        findings = _rows(security_dir / "findings.csv")
    except (OSError, UnicodeDecodeError, KeyError, csv.Error) as exc:
        message = f"the last scan cannot be read: {type(exc).__name__}"
        return by_id, by_project, installed, [{"note": "scan", "message": message}]
    for name, row in targets.items():
        kind = {"brew": "brew", "app": "app"}.get(row.get("kind", ""))
        if kind and row.get("version"):
            installed[f"{kind}:{name.removeprefix('brew/')}"] = row["version"]

    repos = {p["name"]: p["path"] for p in projects if p["name"] == p["repo"]}
    subprojects = [p for p in projects if p["name"] != p["repo"]]
    seen: set[tuple[str, ...]] = set()
    for row in findings:
        target, location = row.get("target", ""), row.get("location", "")
        package = row.get("package", "")
        project = ""
        if target in repos:
            path = next(
                (
                    p["name"]
                    for p in subprojects
                    if p["repo"] == target
                    and f"{target}/{location}".startswith(p["name"] + "/")
                ),
                target,
            )
            project = path
            kind = _finding_kind(location)
            ids = {f"{kind}:{_package_name(kind, package)}"} if kind else set()
            if "node_modules" in Path(location).parts:
                # A library inside a compiled package reaches the project through that package.
                if owner := resolve_update_owner(repos[target], package, location)[1]:
                    ids.add(f"npm:{owner}")
        elif targets.get(target, {}).get("kind") == "brew":
            ids = {f"brew:{target.removeprefix('brew/')}"}
        elif targets.get(target, {}).get("kind") == "app":
            ids = {f"app:{target}"}
        else:
            continue
        key = (target, package, row.get("version", ""), row.get("vuln", ""))
        if key in seen:
            continue
        seen.add(key)
        if project:
            by_project[project] += 1
        for identifier in ids:
            by_id[identifier].append(
                {
                    "target": target,
                    "project": project,
                    "package": package,
                    "version": row.get("version", ""),
                    "severity": row.get("severity", "").lower(),
                    "vuln": row.get("vuln", ""),
                    "fixed_in": row.get("fixed_in", ""),
                    "url": row.get("url", ""),
                    "urgent": row.get("priority", "") == "urgent",
                }
            )
    return by_id, by_project, installed, []


# --- Join ----------------------------------------------------------------------------------------


def _severity_rank(finding: dict[str, Any]) -> tuple[int, int, str]:
    severity = finding["severity"]
    rank = (
        SEVERITY_ORDER.index(severity)
        if severity in SEVERITY_ORDER
        else len(SEVERITY_ORDER)
    )
    return (0 if finding["urgent"] else 1, rank, finding["vuln"])


def without_note(
    projects: list[dict[str, Any]], known: set[str]
) -> list[dict[str, Any]]:
    """Packages that several repositories declare and no note covers, the most used first."""
    repos: dict[str, set[str]] = defaultdict(set)
    for project in projects:
        for use in project["uses"]:
            identifier = use["id"]
            # Type stubs follow their package. They are no technology of their own.
            if identifier not in known and not identifier.startswith(
                ("file:", "npm:@types/", "pypi:types-")
            ):
                repos[identifier].add(project["repo"])
    several = [
        {"package": i, "projects": sorted(r)}
        for i, r in repos.items()
        if len(r) >= NO_NOTE_MIN_REPOS
    ]
    several.sort(key=lambda e: (-len(e["projects"]), e["package"]))
    return several[:NO_NOTE_LIMIT]


def build_stack(
    *,
    notes_dir: Path = DEFAULT_NOTES_DIR,
    dev_root: Path = DEFAULT_DEV_ROOT,
    security_dir: Path = DEFAULT_SECURITY_DIR,
) -> dict[str, Any]:
    _load.cache_clear()
    technologies, areas, problems = read_technologies(notes_dir)
    known = {i for t in technologies for i in t["packages"]}
    files = {i.removeprefix("file:") for i in known if i.startswith("file:")}
    projects, issues = read_projects(dev_root, files)
    problems += issues
    by_id, by_project, installed, issues = read_findings(security_dir, projects)
    problems += issues

    for tech in technologies:
        ids = set(tech["packages"])
        tech["installed"] = next(
            (installed[i] for i in tech["packages"] if i in installed), ""
        )
        tech["projects"] = []
        for project in projects:
            uses = [u for u in project["uses"] if u["id"] in ids]
            if uses:
                tech["projects"].append(
                    {
                        "name": project["name"],
                        "findings": by_project.get(project["name"], 0),
                        "uses": uses,
                    }
                )
        findings = {
            (f["target"], f["package"], f["version"], f["vuln"]): f
            for i in tech["packages"]
            for f in by_id.get(i, [])
        }
        tech["findings"] = sorted(findings.values(), key=_severity_rank)

    order = {area: n for n, area in enumerate(areas)}
    technologies.sort(
        key=lambda t: (order.get(t["area"], len(order)), t["name"].lower())
    )
    return {
        "schema_version": SCHEMA_VERSION,
        "generated": dt.datetime.now().isoformat(timespec="seconds"),
        "scanned": str(read_json(security_dir / "scan.json").get("scanned", "")),
        "technologies": technologies,
        "no_note": without_note(projects, known),
        "problems": problems,
    }


def write_stack(data: dict[str, Any], out: Path, vault: Path = DEFAULT_VAULT) -> None:
    """Writes the file in one step. Refuses a path in the vault, which belongs to its owner."""
    if out.resolve().is_relative_to(vault.resolve()):
        raise ValueError(f"{out} is in the vault. This tool only reads the vault.")
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
        staged = Path(tmp) / out.name
        staged.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
        staged.replace(out)


def render_text(data: dict[str, Any]) -> str:
    lines, area = [], None
    for tech in data["technologies"]:
        if tech["area"] != area:
            area = tech["area"]
            lines += ["", f"## {area}"]
        facts = [
            tech["verdict"] + (" (proposed)" if tech["proposed"] else ""),
            counted(len(tech["projects"]), "project") if tech["projects"] else "",
            f"installed {tech['installed']}" if tech["installed"] else "",
            counted(len(tech["findings"]), "finding") if tech["findings"] else "",
        ]
        shown = " · ".join(f for f in facts if f)
        lines.append(
            f"- {tech['name']}: {tech['use']}" + (f" [{shown}]" if shown else "")
        )
    if data["no_note"]:
        lines += ["", "## No note yet"]
        lines += [
            f"- {e['package']} ({counted(len(e['projects']), 'repository', 'repositories')})"
            for e in data["no_note"]
        ]
    if data["problems"]:
        lines += ["", "## Problems"]
        lines += [f"- {p['note']}: {p['message']}" for p in data["problems"]]
    return "\n".join(lines).strip() + "\n"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--notes-dir", type=Path, default=DEFAULT_NOTES_DIR)
    parser.add_argument("--dev-root", type=Path, default=DEFAULT_DEV_ROOT)
    parser.add_argument("--security-dir", type=Path, default=DEFAULT_SECURITY_DIR)
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    parser.add_argument("--no-write", action="store_true", help="Only print")
    parser.add_argument("--json", action="store_true", dest="as_json")
    args = parser.parse_args()
    data = build_stack(
        notes_dir=args.notes_dir, dev_root=args.dev_root, security_dir=args.security_dir
    )
    if not args.no_write:
        try:
            write_stack(data, args.out)
        except (OSError, ValueError) as exc:
            print(exc, file=sys.stderr)
            sys.exit(1)
    print(
        json.dumps(data, ensure_ascii=False) if args.as_json else render_text(data),
        end="",
    )


if __name__ == "__main__":
    main()
