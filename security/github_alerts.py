"""Alerts, Dependabot pull requests and security features of my own GitHub repositories, also without a checkout.

GitHub is a second detector beside the local scan. `refresh` writes ALERTS_FILE: every repository with its
alerts, and as `findings` the alerts that hold for the checkout but that the scan missed. The overview reads
these like findings of the scan, so the autopilot fixes and checks them the same way.
"""

from __future__ import annotations

import csv
import datetime as dt
import json
import operator
import re
import shutil
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

from projects_overview import (
    ALERTS_FILE,
    DEFAULT_DEV_ROOT,
    _parse_semver,
    discover_projects,
)
from remediate import locked_versions
from report import publish_json, read_json
from triage import load_kev, match_decision_rule

# GitHub shows this comment on the alert. The reason of the verdict stays local.
DISMISSED_BY = "Accepted in Sjel"
# CodeQL analyses a repository at least once a week while it is on.
ANALYSIS_DAYS = 30
_SEVERITY = {"MODERATE": "medium"}
_COMPARE = {
    "<": operator.lt,
    "<=": operator.le,
    ">": operator.gt,
    ">=": operator.ge,
    "=": operator.eq,
}

_QUERY = """
query($cursor: String) {
  viewer { repositories(ownerAffiliations: OWNER, isArchived: false, first: 50, after: $cursor) {
    pageInfo { hasNextPage endCursor }
    nodes {
      nameWithOwner visibility hasVulnerabilityAlertsEnabled
      vulnerabilityAlerts(states: [OPEN, DISMISSED], first: 100) {
        pageInfo { hasNextPage }
        nodes {
          number state dismissComment vulnerableManifestPath
          securityAdvisory { ghsaId classification identifiers { type value } }
          securityVulnerability {
            severity vulnerableVersionRange firstPatchedVersion { identifier } package { name }
          }
        }
      }
      pullRequests(states: OPEN, first: 100) {
        nodes {
          number url mergeable headRefOid isCrossRepository author { __typename login }
          commits(last: 1) { nodes { commit { committedDate statusCheckRollup { state } } } }
        }
      }
    }
  } }
}
"""


def _gh(*args: str) -> str:
    """Output of one `gh api` call. Raises RuntimeError with GitHub's message."""
    gh = shutil.which("gh")
    if not gh:
        raise RuntimeError("The GitHub CLI `gh` is not installed.")
    res = subprocess.run(
        [gh, "api", *args],
        capture_output=True,
        text=True,
        timeout=60,
        stdin=subprocess.DEVNULL,
    )
    if res.returncode != 0:
        raise RuntimeError(res.stderr.strip() or "gh api failed")
    return res.stdout


def _alert(node: dict[str, Any]) -> dict[str, Any]:
    advisory, vulnerable = node["securityAdvisory"], node["securityVulnerability"]
    ids = [i["value"] for i in advisory["identifiers"]]
    severity = vulnerable["severity"]
    return {
        "number": node["number"],
        "state": node["state"],
        "comment": node["dismissComment"] or "",
        "manifest": node["vulnerableManifestPath"],
        # The scan names an advisory by its CVE number too.
        "vuln": next((i for i in ids if i.startswith("CVE-")), advisory["ghsaId"]),
        "ids": sorted({*ids, advisory["ghsaId"]}),
        "malicious": advisory["classification"] == "MALWARE",
        "package": vulnerable["package"]["name"],
        "severity": _SEVERITY.get(severity, severity.lower()),
        "range": vulnerable["vulnerableVersionRange"],
        "fix": (vulnerable["firstPatchedVersion"] or {}).get("identifier", ""),
    }


def _pull(node: dict[str, Any]) -> dict[str, Any]:
    commit = node["commits"]["nodes"][0]["commit"]
    checks = commit["statusCheckRollup"]
    return {
        "number": node["number"],
        "url": node["url"],
        "head": node["headRefOid"],
        "committed": commit["committedDate"],
        "conflict": node["mergeable"] == "CONFLICTING",
        "checks": checks["state"] if checks else "",
    }


def _is_dependabot(node: dict[str, Any]) -> bool:
    """Sjel runs the code of these pull requests. So the app itself must have opened it, inside the repository."""
    author = node["author"] or {}
    return (author.get("__typename"), author.get("login")) == (
        "Bot",
        "dependabot",
    ) and (not node["isCrossRepository"])


def _list(path: str, fields: str, *, every: bool = True) -> list[dict[str, Any]] | None:
    """The rows of a REST list, or None if this feature is off in the repository."""
    try:
        pages = ["--paginate"] if every else []
        out = _gh(*pages, path, "--jq", f".[] | {fields}")
    except RuntimeError as exc:
        if re.search(r"HTTP 40[34]", str(exc)):
            return None
        raise
    return [json.loads(line) for line in out.splitlines()]


def public_features(slug: str) -> dict[str, Any]:
    """Secret and code scanning of a public repository. A private one needs a paid plan for them.

    The value of a secret is never read: GitHub hides it, and `--jq` keeps only the named fields.
    """
    settings = json.loads(_gh(f"repos/{slug}", "--jq", ".security_and_analysis")) or {}
    secrets = _list(
        f"repos/{slug}/secret-scanning/alerts?state=open&hide_secret=true&per_page=100",
        "{number, kind: .secret_type_display_name, url: .html_url}",
    )
    # Findings of an old analysis can be about code that is gone. Without a recent one, the feature counts as off.
    analyses = _list(
        f"repos/{slug}/code-scanning/analyses?per_page=1", "{created_at}", every=False
    )
    limit = dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=ANALYSIS_DAYS)
    is_recent = bool(analyses) and (
        dt.datetime.fromisoformat(analyses[0]["created_at"].replace("Z", "+00:00"))
        > limit
    )
    code = is_recent and _list(
        f"repos/{slug}/code-scanning/alerts?state=open&per_page=100",
        "{number, rule: .rule.id, text: .rule.description, severity: .rule.security_severity_level,"
        " file: .most_recent_instance.location.path, url: .html_url}",
    )
    off = [
        name
        for name, key in (
            ("secret scanning", "secret_scanning"),
            ("push protection", "secret_scanning_push_protection"),
        )
        if settings.get(key, {}).get("status") != "enabled"
    ]
    return {
        "secrets": secrets or [],
        "code": code or [],
        "off": off + ([] if is_recent else ["code scanning"]),
    }


def fetch() -> list[dict[str, Any]]:
    """My repositories that are not archived, with alerts and open Dependabot pull requests."""
    repos: list[dict[str, Any]] = []
    cursor: list[str] = []
    while True:
        page = json.loads(_gh("graphql", "-f", f"query={_QUERY}", *cursor))["data"][
            "viewer"
        ]["repositories"]
        for node in page["nodes"]:
            alerts = node["vulnerabilityAlerts"]
            repos.append(
                {
                    "slug": node["nameWithOwner"],
                    "public": node["visibility"] == "PUBLIC",
                    "off": []
                    if node["hasVulnerabilityAlertsEnabled"]
                    else ["Dependabot alerts"],
                    "secrets": [],
                    "code": [],
                    "alerts": [_alert(a) for a in alerts["nodes"]],
                    "complete": not alerts["pageInfo"]["hasNextPage"],
                    "pulls": [
                        _pull(p)
                        for p in node["pullRequests"]["nodes"]
                        if _is_dependabot(p)
                    ],
                }
            )
        if not page["pageInfo"]["hasNextPage"]:
            break
        cursor = ["-f", f"cursor={page['pageInfo']['endCursor']}"]

    public = [r for r in repos if r["public"]]
    with ThreadPoolExecutor(6) as pool:
        for repo, more in zip(
            public, pool.map(lambda r: public_features(r["slug"]), public), strict=True
        ):
            repo |= more | {"off": repo["off"] + more["off"]}
    return repos


def in_range(version: str, wanted: str) -> bool:
    """`version` is in a range of GitHub, such as `>= 2.8.0, < 4.1.0`. What Sjel cannot read counts as in range."""
    have = _parse_semver(version)
    for part in wanted.split(","):
        m = re.fullmatch(r"\s*(<=|>=|<|>|=)\s*(\S+)\s*", part)
        limit = _parse_semver(m.group(2)) if m else None
        if m and have and limit and not _COMPARE[m.group(1)](have, limit):
            return False
    return True


def _locked_name(package: str, manifest: str) -> str:
    """The package as its lockfile spells it. Python lockfiles hold the normalized name (PEP 503)."""
    if Path(manifest).name in ("uv.lock", "poetry.lock"):
        return re.sub(r"[-_.]+", "-", package).lower()
    return package


def _slug(checkout: Path) -> str:
    res = subprocess.run(
        ["git", "-C", str(checkout), "remote", "get-url", "origin"],
        capture_output=True,
        text=True,
        timeout=10,
    )
    m = re.search(r"github\.com[:/]([^/\s]+/[^/\s]+?)(?:\.git)?/?$", res.stdout.strip())
    return m.group(1).lower() if m else ""


def locate(repos: list[dict[str, Any]], dev_root: Path = DEFAULT_DEV_ROOT) -> None:
    """Give each repository its project name and its checkout. Verdicts and findings use the project name."""
    projects = [
        (name, path) for name, path, sub in discover_projects(dev_root) if not sub
    ]
    by_slug = {slug: (name, path) for name, path in projects if (slug := _slug(path))}
    taken = {name for name, _ in projects}
    for repo in repos:
        name, path = by_slug.get(repo["slug"].lower(), ("", ""))
        short = repo["slug"].split("/")[1]
        # A checkout of another owner can have the same name. Its verdicts are not for this repository.
        repo["name"] = name or (repo["slug"] if short in taken else short)
        repo["path"] = str(path)


def compare(
    repos: list[dict[str, Any]], scanned: dict[str, set[str]], kev: set[str]
) -> list[dict[str, Any]]:
    """Set `handled` on each alert of a checkout, and return the findings that the scan missed.

    `scan`: the scan reports it. `checkout`: the lockfile here is already fixed. `autopilot`: it became a finding
    with a released fix. "": nobody handles it yet.
    """
    findings: list[dict[str, Any]] = []
    for repo in repos:
        for alert in repo["alerts"]:
            alert["handled"] = ""
            alert["kev"] = not kev.isdisjoint(alert["ids"])
            alert["urgent"] = (
                alert["severity"] == "critical" or alert["malicious"] or alert["kev"]
            )
            package = alert["locked_name"] = _locked_name(
                alert["package"], alert["manifest"]
            )
            if alert["state"] != "OPEN" or not repo["path"]:
                continue
            if not scanned.get(repo["name"], set()).isdisjoint(alert["ids"]):
                alert["handled"] = "scan"
                continue
            locked = locked_versions(Path(repo["path"]) / alert["manifest"])
            if locked is None:
                continue
            versions = locked.get(package, set())
            vulnerable = sorted(v for v in versions if in_range(v, alert["range"]))
            if not vulnerable:
                alert["handled"] = "checkout"
            elif alert["fix"]:
                alert["handled"] = "autopilot"
                findings += [
                    {
                        "target": repo["name"],
                        "package": package,
                        "version": version,
                        "vuln": alert["vuln"],
                        "severity": alert["severity"],
                        "fixed_in": alert["fix"],
                        "url": f"https://github.com/{repo['slug']}/security/dependabot/{alert['number']}",
                        "source": "dependabot",
                        "kev": str(alert["kev"]),
                        "malicious": str(alert["malicious"]),
                        "location": alert["manifest"],
                        "aliases": " ".join(alert["ids"]),
                    }
                    for version in vulnerable
                ]
    return findings


def scanned_ids(security_dir: Path) -> dict[str, set[str]]:
    """Advisory numbers that the last scan found, for each target."""
    ids: dict[str, set[str]] = {}
    path = security_dir / "findings.csv"
    if path.is_file():
        with path.open(newline="", encoding="utf-8") as rows:
            for row in csv.DictReader(rows):
                found = ids.setdefault(row["target"], set())
                found.update([row["vuln"], *(row.get("aliases") or "").split()])
    return ids


def refresh(security_dir: Path, dev_root: Path = DEFAULT_DEV_ROOT) -> list[dict]:
    """Read GitHub again and write ALERTS_FILE. Raises if GitHub gives no answer. The old file then stays."""
    repos = fetch()
    locate(repos, dev_root)
    findings = compare(repos, scanned_ids(security_dir), load_kev(fetch=False))
    publish_json(
        security_dir / ALERTS_FILE,
        {
            "schema_version": 1,
            "names": sorted(r["name"] for r in repos),
            "findings": findings,
        },
    )
    return repos


def known_names(security_dir: Path) -> set[str]:
    """Names of my GitHub repositories from the last answer of GitHub."""
    return set(read_json(security_dir / ALERTS_FILE).get("names", []))


def merge_pull(pull: dict[str, Any]) -> None:
    """Merge a pull request on GitHub, only at the commit that was checked. Raises if GitHub refuses."""
    _gh(
        *("-X", "PUT", "--silent"),
        f"repos/{pull['slug']}/pulls/{pull['number']}/merge",
        *("-f", f"sha={pull['head']}", "-f", "merge_method=merge"),
    )


def accepted(repo: dict, alert: dict, rules: list[dict]) -> bool:
    """A verdict names this package or advisory. A rule for a whole target does not cover an alert."""
    return any(
        match_decision_rule(
            {
                "target": repo["name"],
                "package": alert["package"],
                "vuln": advisory,
                "kev": alert["kev"],
                "malicious": alert["malicious"],
            },
            [r for r in rules if r.get("package") or r.get("vuln")],
        )
        for advisory in alert["ids"]
    )


def sync_verdicts(
    repos: list[dict], rules: list[dict], *, apply: bool
) -> list[tuple[dict, str, list[dict]]]:
    """Dismiss the alerts that a verdict accepts. Open those again whose verdict ended.

    Sjel opens only what it dismissed itself (DISMISSED_BY). Returns (repository, new state, alerts).
    """
    changed = []
    for repo in repos:
        for state in ("dismissed", "open"):
            is_open = state == "dismissed"
            alerts = [
                a
                for a in repo["alerts"]
                if (a["state"] == "OPEN") is is_open
                and accepted(repo, a, rules) is is_open
                and (is_open or a["comment"].startswith(DISMISSED_BY))
            ]
            for a in alerts if apply else []:
                why = (
                    ("-f", "dismissed_reason=tolerable_risk")
                    + ("-f", f"dismissed_comment={DISMISSED_BY}")
                    if is_open
                    else ()
                )
                _gh(
                    *("-X", "PATCH", "--silent"),
                    f"repos/{repo['slug']}/dependabot/alerts/{a['number']}",
                    *("-f", f"state={state}", *why),
                )
                a["state"] = state.upper()
            if alerts:
                changed.append((repo, state, alerts))
    return changed
