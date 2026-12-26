"""Lists every package, tool and app that this Mac has or that my projects declare.

Projects: the direct dependencies. This Mac: Homebrew software that I installed by name, casks, apps,
global npm packages, uv and Cargo tools, Pi packages and Obsidian plugins. Each one gets its
repository from its own metadata. It reads local files and uses no network.
"""

from __future__ import annotations

import json
import plistlib
import re
import shutil
import subprocess
import tomllib
from collections.abc import Iterable, Iterator
from dataclasses import dataclass
from pathlib import Path
from typing import Any
from xml.parsers.expat import ExpatError

from stack import read_projects

HOME = Path.home()
THIS_MAC = "This Mac"
NPM_GLOBAL = Path("/opt/homebrew/lib/node_modules")
# The build tools of a fork are the choice of its author, not mine.
FORKS = "forks/"
# npm belongs to Node.
NPM_ITSELF = {"npm", "corepack"}

_GITHUB = re.compile(r"github\.com[/:]([\w.-]+)/([\w.-]+)", re.I)
# The first path part of a GitHub page that is not an account.
_NO_OWNER = {
    "sponsors",
    "orgs",
    "topics",
    "features",
    "apps",
    "marketplace",
    "user-attachments",
}


@dataclass(frozen=True)
class Package:
    id: str
    """`kind:name`, as in the technology notes."""
    source: str
    """The project that declares it, or what installed it: Homebrew, npm, uv, Cargo, Pi, Obsidian or Apps."""
    version: str = ""
    name: str = ""
    description: str = ""
    repository: str = ""
    in_project: bool = False


def find_tool(name: str) -> str:
    """An app that starts from the Dock does not have Homebrew in its search path."""
    return shutil.which(name) or f"/opt/homebrew/bin/{name}"


def repo_name(url: Any) -> str | None:
    """`owner/name` of a GitHub address, in any of the forms that packages use."""
    if isinstance(url, dict):
        url = url.get("url")
    text = str(url or "").strip()
    if text.startswith("github:") or re.fullmatch(r"[\w.-]+/[\w.-]+", text):
        text = "github.com/" + text.removeprefix("github:")
    match = _GITHUB.search(text)
    if not match or match.group(1).lower() in _NO_OWNER:
        return None
    name = match.group(2).rstrip(".").removesuffix(".git")
    return f"{match.group(1)}/{name}" if name else None


# --- Metadata of one package ---------------------------------------------------------------------


def _json(path: Path) -> dict[str, Any]:
    try:
        data = json.loads(path.read_text("utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _npm(package: Path) -> dict[str, str]:
    data = _json(package / "package.json")
    return {
        "version": str(data.get("version") or ""),
        "description": str(data.get("description") or ""),
        "repository": repo_name(data.get("repository")) or "",
    }


def _pypi(site: Path, name: str) -> dict[str, str]:
    """An installed Python package. Its source link comes before its home page."""
    stem = name.replace("-", "[-_.]")
    for metadata in site.glob(f"{stem}-*.dist-info/METADATA", case_sensitive=False):
        text = metadata.read_text("utf-8", errors="replace").split("\n\n", 1)[0]
        fields = dict(re.findall(r"^(Version|Summary): (.*)$", text, re.M))
        links = re.findall(
            r"^(?:Project-URL: ([^,]+), |(Home-page): )(\S+)", text, re.M
        )
        links.sort(key=lambda m: not re.search(r"source|repo|code|github", m[0], re.I))
        found = (repo_name(url) for *_, url in links if "/sponsors/" not in url)
        return {
            "version": fields.get("Version", ""),
            "description": fields.get("Summary", ""),
            "repository": next(filter(None, found), ""),
        }
    return {}


def _cargo(registry: Path, name: str, versions: Iterable[str]) -> dict[str, str]:
    for version in versions:
        for manifest in registry.glob(f"*/{name}-{version}/Cargo.toml"):
            try:
                package = tomllib.loads(manifest.read_text("utf-8")).get("package", {})
            except (OSError, ValueError):
                continue
            url = package.get("repository") or package.get("homepage")
            return {
                "description": str(package.get("description") or "").strip(),
                "repository": repo_name(url) or "",
            }
    return {}


# --- Projects ------------------------------------------------------------------------------------


def _up(folder: Path, root: Path) -> Iterator[Path]:
    for directory in (folder, *folder.parents):
        yield directory
        if directory == root:
            return


def project_packages(dev_root: Path, home: Path) -> Iterator[Package]:
    """The direct dependencies of each project, also those that are not installed in its folder."""
    registry = home / ".cargo/registry/src"
    projects, _ = read_projects(dev_root, set())
    for project in projects:
        if project["repo"].startswith(FORKS):
            continue
        root = dev_root / project["repo"]
        for use in project["uses"]:
            kind, _, name = use["id"].partition(":")
            folders = list(_up(project["path"] / use["folder"], root))
            facts: dict[str, str] = {}
            if kind == "npm":
                found = (_npm(f / "node_modules" / name) for f in folders)
                facts = next((f for f in found if any(f.values())), {})
            elif kind == "pypi":
                pattern = ".venv/lib/python*/site-packages"
                sites = (site for f in folders for site in f.glob(pattern))
                facts = next(filter(None, (_pypi(s, name) for s in sites)), {})
            elif kind == "cargo":
                facts = _cargo(registry, name, use["versions"])
            elif kind == "go":
                facts = {"repository": repo_name(name) or ""}
            # The lockfile is what the project asks for. The installed copy can be older.
            version = ", ".join(use["versions"]) or facts.get("version", "")
            yield Package(
                use["id"],
                project["name"],
                **facts | {"version": version},
                in_project=True,
            )


# --- This Mac ------------------------------------------------------------------------------------


def read_brew() -> dict[str, Any]:
    try:
        result = subprocess.run(
            [find_tool("brew"), "info", "--json=v2", "--installed"],
            capture_output=True,
            text=True,
            timeout=60,
        )
        return json.loads(result.stdout)
    except (OSError, subprocess.SubprocessError, ValueError):
        return {}


def brew_packages(data: dict[str, Any]) -> Iterator[Package]:
    """What I installed by name. A formula that only another one needs is left out."""
    for formula in data.get("formulae", []):
        installed = formula.get("installed", [])
        if any(i.get("installed_on_request") for i in installed):
            urls = formula.get("urls", {})
            links = [
                formula.get("homepage"),
                *((urls.get(k) or {}).get("url") for k in ("head", "stable")),
            ]
            yield Package(
                f"brew:{formula['name']}",
                "Homebrew",
                installed[-1].get("version") or "",
                description=formula.get("desc") or "",
                repository=next(filter(None, map(repo_name, links)), ""),
            )
    for cask in data.get("casks", []):
        yield Package(
            f"cask:{cask['token']}",
            "Homebrew",
            cask.get("installed") or "",
            name=next(iter(cask.get("name") or []), ""),
            description=cask.get("desc") or "",
            repository=repo_name(cask.get("homepage"))
            or repo_name(cask.get("url"))
            or "",
        )


def _cask_apps(data: dict[str, Any]) -> set[str]:
    return {
        app
        for cask in data.get("casks", [])
        for artifact in cask.get("artifacts", [])
        for app in artifact.get("app") or []
        if isinstance(app, str)
    }


def app_packages(folders: Iterable[Path], casks: set[str]) -> Iterator[Package]:
    """Apps that no cask installed. A link to an app of the system is not my choice."""
    for folder in folders:
        for app in sorted(folder.glob("*.app")):
            if app.is_symlink() or app.name in casks:
                continue
            try:
                info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            except (OSError, ValueError, plistlib.InvalidFileException, ExpatError):
                info = {}
            version = info.get("CFBundleShortVersionString") or ""
            yield Package(f"app:{app.stem}", "Apps", str(version))


def tool_packages(home: Path, npm_global: Path) -> Iterator[Package]:
    for tool in sorted((home / ".local/share/uv/tools").glob("*/")):
        for site in tool.glob("lib/python*/site-packages"):
            yield Package(f"pypi:{tool.name}", "uv", **_pypi(site, tool.name))
    for manifest in sorted(
        [*npm_global.glob("*/package.json"), *npm_global.glob("@*/*/package.json")]
    ):
        name = manifest.parent.relative_to(npm_global).as_posix()
        if name not in NPM_ITSELF:
            yield Package(f"npm:{name}", "npm", **_npm(manifest.parent))
    registry = home / ".cargo/registry/src"
    for key in _json(home / ".cargo/.crates2.json").get("installs", {}):
        # "macmon 0.12.2 (registry+https://…)" or "tool 0.1.0 (git+https://github.com/…#commit)"
        name, version, source = key.split(" ", 2)
        facts = _cargo(registry, name, [version])
        if "git+" in source:
            facts["repository"] = repo_name(source.split("#")[0].strip("()")) or ""
        yield Package(f"cargo:{name}", "Cargo", version, **facts)
    packages = home / ".pi/agent/npm"
    for name in _json(packages / "package.json").get("dependencies", {}):
        yield Package(f"npm:{name}", "Pi", **_npm(packages / "node_modules" / name))
    for folder in sorted((home / ".pi/agent/git/github.com").glob("*/*/")):
        name = f"{folder.parent.name}/{folder.name}"
        yield Package(f"git:{folder.name}", "Pi", repository=name)


def obsidian_packages(vault: Path, index: dict[str, str]) -> Iterator[Package]:
    for file in sorted((vault / ".obsidian/plugins").glob("*/manifest.json")):
        plugin = _json(file)
        if identifier := plugin.get("id"):
            yield Package(
                f"obsidian:{identifier}",
                "Obsidian",
                str(plugin.get("version") or ""),
                name=str(plugin.get("name") or ""),
                description=str(plugin.get("description") or ""),
                repository=index.get(identifier)
                or repo_name(plugin.get("authorUrl"))
                or "",
            )


# --- Together ------------------------------------------------------------------------------------


def installed_packages(
    *,
    dev_root: Path,
    home: Path,
    brew: dict[str, Any],
    vault: Path,
    plugin_index: dict[str, str],
    applications: Path,
    npm_global: Path,
) -> list[Package]:
    return [
        *project_packages(dev_root, home),
        *tool_packages(home, npm_global),
        *brew_packages(brew),
        *app_packages([applications, home / "Applications"], _cask_apps(brew)),
        *obsidian_packages(vault, plugin_index),
    ]


def package_list(installed: Iterable[Package]) -> list[dict[str, Any]]:
    """One row for each package, with every project that declares it and `This Mac` for a global copy."""
    rows: dict[str, dict[str, Any]] = {}
    for package in installed:
        kind, _, name = package.id.partition(":")
        row = rows.setdefault(
            package.id,
            {
                "id": package.id,
                "name": package.name or name,
                "kind": kind,
                "description": "",
                "repository": "",
                "uses": [],
            },
        )
        row["description"] = row["description"] or package.description
        row["repository"] = row["repository"] or package.repository
        by = package.source if package.in_project else THIS_MAC
        use = {"by": by, "version": package.version}
        if use not in row["uses"]:
            row["uses"].append(use)
    return sorted(rows.values(), key=lambda r: (r["name"].lower(), r["id"]))
