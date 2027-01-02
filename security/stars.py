#!/usr/bin/env python3
"""Lists the GitHub repositories that I starred, own, forked, contributed to or use.

GitHub knows the first four. This Mac knows the last one: `packages.py` lists everything that is
installed or declared, with the repository from the package's own metadata.
The technology notes and the tooling radar in the vault add their verdicts.

It reads GitHub through `gh` and sends only repository names. It never writes to GitHub or the vault.

Usage:
  uv run --directory security stars.py [--json] [--no-write]
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import subprocess
import sys
from collections import Counter
from collections.abc import Callable, Iterable
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

from packages import (
    FORKS,
    HOME,
    NPM_GLOBAL,
    Package,
    find_tool,
    installed_packages,
    package_list,
    read_brew,
    repo_name,
)
from projects_overview import DEFAULT_DEV_ROOT, load_custom_groups, project_group
from report import counted
from report_paths import DEFAULT_SECURITY_DIR, DEFAULT_VAULT, SECURITY_NOTES
from stack import (
    DEFAULT_NOTES_DIR,
    plain,
    read_findings,
    read_projects,
    read_technologies,
    split_row,
    write_stack,
)

SCHEMA_VERSION = 1
DEFAULT_OUT = Path.home() / ".local/state/sjel/security/stars.json"
RADAR = "Tooling-Radar.md"
PAGE = 100
PARALLEL = 4
LOOKUP_BATCH = 50
PR_LIMIT = 1000

_NODE = """nameWithOwner description isArchived isPrivate stargazerCount pushedAt
 primaryLanguage{name} licenseInfo{spdxId} repositoryTopics(first:20){nodes{topic{name}}}"""

Gh = Callable[[list[str]], Any]


def gh(args: list[str]) -> Any:
    """The JSON answer of `gh`. A query that finds only some repositories still gives the others."""
    result = subprocess.run(
        [find_tool("gh"), *args], capture_output=True, text=True, timeout=120
    )
    try:
        data = json.loads(result.stdout)
    except ValueError:
        data = None
    partial = isinstance(data, dict) and isinstance(data.get("data"), dict)
    if data is None or (result.returncode != 0 and not partial):
        lines = result.stderr.strip().splitlines()
        raise RuntimeError(f"GitHub: {lines[-1] if lines else 'no answer'}")
    return data


# --- GitHub --------------------------------------------------------------------------------------


def _repo(node: dict[str, Any]) -> dict[str, Any]:
    """One repository from GraphQL or from `gh repo list`, which differ only in the topics."""
    topics = node.get("repositoryTopics") or []
    if isinstance(topics, dict):
        topics = [t["topic"] for t in topics.get("nodes") or []]
    licence = node.get("licenseInfo") or {}
    return _entry(
        node["nameWithOwner"],
        description=node.get("description") or "",
        language=(node.get("primaryLanguage") or {}).get("name") or "",
        topics=[t["name"] for t in topics],
        license=licence.get("spdxId") or licence.get("key") or "",
        stars=node.get("stargazerCount") or 0,
        pushed=node.get("pushedAt") or "",
        archived=bool(node.get("isArchived")),
        private=bool(node.get("isPrivate")),
    )


def _entry(name: str, **fields: Any) -> dict[str, Any]:
    return {
        "name": name,
        "description": "",
        "language": "",
        "topics": [],
        "license": "",
        "stars": 0,
        "pushed": "",
        "archived": False,
        "private": False,
        "starred_at": "",
        "own": False,
        "fork": "",
        "contributed": None,
        "uses": [],
        "technology": "",
        "verdict": "",
        "radar": "",
    } | fields


def read_starred(ask: Gh) -> list[dict[str, Any]]:
    def page(number: int) -> list[dict[str, Any]]:
        return ask(
            [
                "api",
                "-H",
                "Accept: application/vnd.github.star+json",
                f"user/starred?per_page={PAGE}&page={number}",
            ]
        )

    rows: list[dict[str, Any]] = []
    first = 1
    with ThreadPoolExecutor(PARALLEL) as pool:
        while True:
            pages = list(pool.map(page, range(first, first + PARALLEL)))
            rows += [row for p in pages for row in p]
            if len(pages[-1]) < PAGE:
                break
            first += PARALLEL
    return [
        _entry(
            r["repo"]["full_name"],
            description=r["repo"].get("description") or "",
            language=r["repo"].get("language") or "",
            topics=r["repo"].get("topics") or [],
            license=(r["repo"].get("license") or {}).get("spdx_id") or "",
            stars=r["repo"].get("stargazers_count") or 0,
            pushed=r["repo"].get("pushed_at") or "",
            archived=bool(r["repo"].get("archived")),
            private=bool(r["repo"].get("private")),
            starred_at=r["starred_at"],
        )
        for r in rows
    ]


def read_own(ask: Gh) -> list[tuple[dict[str, Any], str]]:
    """My repositories, each with the repository that it is a fork of, or an empty text."""
    fields = (
        "nameWithOwner,description,isArchived,isPrivate,stargazerCount,pushedAt,"
        "primaryLanguage,licenseInfo,repositoryTopics,parent"
    )
    rows = ask(["repo", "list", "--limit", "1000", "--json", fields])
    return [
        (
            _repo(r),
            f"{p['owner']['login']}/{p['name']}" if (p := r.get("parent")) else "",
        )
        for r in rows
    ]


def read_contributions(ask: Gh, login: str) -> dict[str, dict[str, int]]:
    """Pull requests per repository of somebody else. A repository with only commits has zeros."""
    query = (
        "{viewer{repositoriesContributedTo(first:100,includeUserRepositories:false,"
        "contributionTypes:[COMMIT,PULL_REQUEST]){nodes{nameWithOwner}}}}"
    )
    search = ["search", "prs", "--author=@me", "--limit", str(PR_LIMIT)]
    with ThreadPoolExecutor(2) as pool:
        recent = pool.submit(ask, ["api", "graphql", "-f", f"query={query}"])
        pulls = pool.submit(
            ask, [*search, "--json", "repository,state", "--", f"-user:{login}"]
        )
        nodes = recent.result()["data"]["viewer"]["repositoriesContributedTo"]["nodes"]
        found = {n["nameWithOwner"]: Counter() for n in nodes if n}
        for pull in pulls.result():
            name = pull["repository"]["nameWithOwner"]
            found.setdefault(name, Counter())[pull["state"].lower()] += 1
    return {
        name: {state: count[state] for state in ("merged", "open", "closed")}
        for name, count in found.items()
    }


def look_up(ask: Gh, names: Iterable[str]) -> dict[str, dict[str, Any]]:
    """The repositories by the asked name. GitHub answers a renamed one with its current name."""
    wanted = sorted(names)
    batches = [
        wanted[i : i + LOOKUP_BATCH] for i in range(0, len(wanted), LOOKUP_BATCH)
    ]

    def one(batch: list[str]) -> dict[str, dict[str, Any]]:
        parts = []
        for index, name in enumerate(batch):
            owner, repo = (json.dumps(p) for p in name.split("/"))
            parts.append(f"r{index}:repository(owner:{owner},name:{repo}){{{_NODE}}}")
        data = ask(["api", "graphql", "-f", f"query={{{' '.join(parts)}}}"])["data"]
        return {
            name: _repo(node)
            for index, name in enumerate(batch)
            if (node := data.get(f"r{index}"))
        }

    found: dict[str, dict[str, Any]] = {}
    with ThreadPoolExecutor(PARALLEL) as pool:
        for part in pool.map(one, batches):
            found |= part
    return found


def read_plugin_index(ask: Gh, vault: Path) -> dict[str, str]:
    """The repository of each community plugin of Obsidian, by its ID. The request names no installed plugin."""
    if not (vault / ".obsidian/plugins").is_dir():
        return {}
    path = "repos/obsidianmd/obsidian-releases/contents/community-plugins.json"
    rows = ask(["api", "-H", "Accept: application/vnd.github.raw", path])
    return {row["id"]: row["repo"] for row in rows}


# --- The vault -----------------------------------------------------------------------------------


def read_verdicts(notes_dir: Path, radar: Path) -> dict[str, dict[str, str]]:
    """The verdict of a note and the radar status, by the repository that each one links to."""
    found: dict[str, dict[str, str]] = {}
    for tech in read_technologies(notes_dir)[0]:
        # A note can cite several repositories. Only one with its own name is the technology.
        key = re.sub(r"[^a-z0-9]", "", tech["name"].lower())
        for name in filter(None, map(repo_name, tech["links"])):
            if key in re.sub(r"[^a-z0-9]", "", name.lower()):
                found.setdefault(name, {}).update(
                    technology=tech["name"], verdict=tech["verdict"]
                )
    try:
        lines = radar.read_text("utf-8").splitlines()
    except (OSError, UnicodeDecodeError):
        return found
    header: list[str] = []
    for line in lines:
        if not line.startswith("|"):
            if header:
                break
            continue
        cells = [plain(c) for c in split_row(line)]
        if not header:
            header = [c.lower() for c in cells]
            continue
        row = dict(zip(header, cells, strict=False))
        if name := repo_name(row.get("url")):
            found.setdefault(name, {})["radar"] = row.get("status", "")
    return found


# --- Join ----------------------------------------------------------------------------------------


def build_stars(
    *,
    ask: Gh = gh,
    brew: Callable[[], dict[str, Any]] = read_brew,
    home: Path = HOME,
    dev_root: Path = DEFAULT_DEV_ROOT,
    notes_dir: Path = DEFAULT_NOTES_DIR,
    radar: Path = SECURITY_NOTES / RADAR,
    security_dir: Path = DEFAULT_SECURITY_DIR,
    vault: Path = DEFAULT_VAULT,
    applications: Path = Path("/Applications"),
    npm_global: Path = NPM_GLOBAL,
    custom_groups: dict[str, str] | None = None,
) -> dict[str, Any]:
    login = ask(["api", "user"])["login"]
    with ThreadPoolExecutor(PARALLEL) as pool:
        starred = pool.submit(read_starred, ask)
        own = pool.submit(read_own, ask)
        contributions = pool.submit(read_contributions, ask, login)
        homebrew = pool.submit(brew)
        plugins = pool.submit(read_plugin_index, ask, vault)
        installed = installed_packages(
            dev_root=dev_root,
            home=home,
            brew=homebrew.result(),
            vault=vault,
            plugin_index=plugins.result(),
            applications=applications,
            npm_global=npm_global,
        )
        uses = [
            (p.repository, p.source, p.id)
            for p in installed
            if p.repository and not p.id.startswith("npm:@types/")
        ]
        verdicts = read_verdicts(notes_dir, radar)
        repos = {r["name"].lower(): r for r in starred.result()}
        forks = {}
        for repo, parent in own.result():
            if parent:
                forks[parent] = repo["name"]
                continue
            starred_at = repos.get(repo["name"].lower(), {}).get("starred_at", "")
            repos[repo["name"].lower()] = repo | {"own": True, "starred_at": starred_at}
        contributed = contributions.result()

    # A use of my fork is a use of the project. Its own page says the same as the upstream page.
    upstream = {fork.lower(): parent for parent, fork in forks.items()}
    named = {
        *forks,
        *contributed,
        *verdicts,
        *(upstream.get(n.lower(), n) for n, _, _ in uses),
    }
    asked = look_up(ask, {n for n in named if n.lower() not in repos})
    current = {name.lower(): repo["name"].lower() for name, repo in asked.items()}
    for repo in asked.values():
        repos.setdefault(repo["name"].lower(), repo)

    def find(name: str) -> dict[str, Any] | None:
        name = upstream.get(name.lower(), name).lower()
        return repos.get(current.get(name, name))

    for parent, fork in forks.items():
        if repo := find(parent):
            repo["fork"] = fork
    for name, pulls in contributed.items():
        if (repo := find(name)) and not repo["own"]:
            repo["contributed"] = pulls
    for name, facts in verdicts.items():
        if repo := find(name):
            repo.update(facts)
    for name, by, package in uses:
        # A package of my own repository is its product, not a tool that it uses.
        if (repo := find(name)) and not (
            repo["own"] and by.endswith(repo["name"].split("/")[1])
        ):
            if (use := {"by": by, "package": package}) not in repo["uses"]:
                repo["uses"].append(use)
    return {
        "schema_version": SCHEMA_VERSION,
        "generated": dt.datetime.now().astimezone().isoformat(timespec="seconds"),
        "repositories": sorted(repos.values(), key=lambda r: r["name"].lower()),
        "packages": _with_facts(
            installed, notes_dir, find, count_findings(security_dir, dev_root)
        ),
        "groups": groups_of(
            {p.source for p in installed if p.in_project},
            dev_root,
            load_custom_groups() if custom_groups is None else custom_groups,
        ),
    }


def groups_of(
    names: Iterable[str], dev_root: Path, custom: dict[str, str]
) -> dict[str, str]:
    """The group of each project, for a reader without the folders. The settings also name projects that are not here."""
    found = {name: project_group(name, dev_root / name, custom) for name in names}
    return dict(sorted((custom | found).items()))


def count_findings(security_dir: Path, dev_root: Path) -> dict[str, dict[str, int]]:
    """How many open findings of the last scan each package has, by severity, and how many are urgent.

    A fork is not my use of a package. Apps & Security has the findings themselves: one app can have thousands.
    """
    projects, _ = read_projects(dev_root, set())
    by_id, *_ = read_findings(security_dir, projects)
    counts: dict[str, dict[str, int]] = {}
    for identifier, found in by_id.items():
        mine = [f for f in found if not f["target"].startswith(FORKS)]
        if mine:
            severities = Counter(f["severity"] or "unknown" for f in mine)
            counts[identifier] = {
                "urgent": sum(f["urgent"] for f in mine),
                **severities,
            }
    return counts


def _with_facts(
    installed: list[Package],
    notes_dir: Path,
    find: Callable[[str], dict[str, Any] | None],
    findings: dict[str, dict[str, int]],
) -> list[dict[str, Any]]:
    """The packages, each with its open findings and with the note that names it, or else the note of its repository."""
    notes = {
        identifier: tech
        for tech in read_technologies(notes_dir)[0]
        for identifier in tech["packages"]
    }
    rows = package_list(installed)
    for row in rows:
        repo = find(row["repository"]) or {} if row["repository"] else {}
        note = notes.get(row["id"])
        row["repository"] = repo.get("name", row["repository"])
        row["description"] = row["description"] or repo.get("description", "")
        row["technology"] = note["name"] if note else repo.get("technology", "")
        row["verdict"] = note["verdict"] if note else repo.get("verdict", "")
        row["findings"] = findings.get(row["id"], {})
    return rows


def render_text(data: dict[str, Any]) -> str:
    repos = data["repositories"]
    parts = {
        "starred": sum(bool(r["starred_at"]) for r in repos),
        "in use": sum(bool(r["uses"]) for r in repos),
        "starred and in use": sum(bool(r["starred_at"] and r["uses"]) for r in repos),
        "own": sum(r["own"] for r in repos),
        "forked": sum(bool(r["fork"]) for r in repos),
        "contributed to": sum(r["contributed"] is not None for r in repos),
        "with a verdict": sum(bool(r["verdict"] or r["radar"]) for r in repos),
    }
    lines = [counted(len(repos), "repository", "repositories")]
    lines += [f"- {n} {label}" for label, n in parts.items()]
    packages = data["packages"]
    lines.append(counted(len(packages), "package"))
    kinds = Counter(p["kind"] for p in packages)
    lines += [f"- {n} {kind}" for kind, n in kinds.most_common()]
    return "\n".join(lines) + "\n"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    parser.add_argument("--no-write", action="store_true", help="Only print")
    parser.add_argument("--json", action="store_true", dest="as_json")
    args = parser.parse_args()
    try:
        data = build_stars()
        if not args.no_write:
            write_stack(data, args.out, DEFAULT_VAULT)
    except (
        OSError,
        RuntimeError,
        ValueError,
        KeyError,
        subprocess.SubprocessError,
    ) as exc:
        print(str(exc) or type(exc).__name__, file=sys.stderr)
        sys.exit(1)
    print(
        json.dumps(data, ensure_ascii=False) if args.as_json else render_text(data),
        end="",
    )


if __name__ == "__main__":
    main()
