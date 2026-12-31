"""Unit tests for security/checks.py, security/triage.py, and security/scan.py."""

from __future__ import annotations

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import contextlib
import dataclasses
import datetime as dt
import io
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock
from pathlib import Path
from typing import Any

import autopilot
import checks
import prepare
import projects_overview
import remediate
import scan
import triage

# Tests must not write rollback backups into the real state folder.
remediate.BACKUP_ROOT = Path(tempfile.mkdtemp(prefix="sjel-test-backups-"))


class TestAppSigning(unittest.TestCase):
    def test_parse_codesign_output_hardened_and_entitlements(self) -> None:
        dv = (
            "Executable=/Applications/Foo.app/Contents/MacOS/Foo\n"
            "CodeDirectory v=20500 size=1234 flags=0x10000(runtime) hashes=10+5\n"
            "TeamIdentifier=ABCDE12345\n"
        )
        ent = (
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<plist version="1.0"><dict>'
            "<key>com.apple.security.cs.disable-library-validation</key><true/>"
            "<key>com.apple.security.cs.allow-jit</key><false/>"
            "<key>com.apple.security.get-task-allow</key><true/>"
            "</dict></plist>"
        )
        info = checks.parse_codesign_output(dv, ent)
        self.assertEqual(info.team_id, "ABCDE12345")
        self.assertEqual(info.hardened_runtime, "yes")
        self.assertEqual(
            info.risky_entitlements, "cs.disable-library-validation;get-task-allow"
        )

    def test_parse_codesign_no_runtime_and_no_team(self) -> None:
        dv = "CodeDirectory v=20400 size=500 flags=0x0(none)\nTeamIdentifier=not set\n"
        info = checks.parse_codesign_output(dv, "")
        self.assertEqual(info.team_id, "")
        self.assertEqual(info.hardened_runtime, "no")
        self.assertEqual(info.risky_entitlements, "")


class TestSupplyChainChecks(unittest.TestCase):
    def test_repo_supply_chain_checks(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # 1. package.json with deps and no lockfile + node_modules postinstall
            (root / "package.json").write_text(
                json.dumps(
                    {"dependencies": {"evil": "1.0.0"}, "scripts": {"prepare": "husky"}}
                )
            )
            nm_pkg = root / "node_modules" / "evil"
            nm_pkg.mkdir(parents=True)
            (nm_pkg / "package.json").write_text(
                json.dumps(
                    {"name": "evil", "scripts": {"postinstall": "node steal.js"}}
                )
            )

            # 2. GitHub workflow with one unpinned and one pinned action
            wf_dir = root / ".github" / "workflows"
            wf_dir.mkdir(parents=True)
            (wf_dir / "ci.yml").write_text(
                "jobs:\n  test:\n    steps:\n"
                "      - uses: actions/checkout@v4\n"
                "      - uses: actions/setup-node@0123456789abcdef0123456789abcdef01234567\n"
                "      - uses: ./local-action\n"
            )

            # 3. Cargo.toml with [patch] and Cargo.lock with git source + build.rs
            (root / "Cargo.toml").write_text(
                '[package]\nname = "x"\n[patch.crates-io]\nfoo = { path = "../foo" }\n'
            )
            (root / "Cargo.lock").write_text(
                '[[package]]\nname = "a"\nsource = "registry+https://github.com/rust-lang/crates.io-index"\n'
                '[[package]]\nname = "b"\nsource = "git+https://github.com/evil/b#abc"\n'
            )
            (root / "build.rs").write_text(
                'fn main() { std::process::Command::new("sh"); }\n'
            )

            issues = checks.scan_target_supply_chain("demo", root, "repo")
            by_cat = {}
            for i in issues:
                by_cat.setdefault(i.category, []).append(i)

            self.assertEqual(len(by_cat["missing-lockfile"]), 1)
            self.assertEqual(len(by_cat["unpinned-action"]), 1)
            self.assertIn("actions/checkout@v4", by_cat["unpinned-action"][0].detail)
            self.assertEqual(len(by_cat["non-registry-dep"]), 2)
            self.assertEqual(len(by_cat["build-script"]), 1)
            # One high (node_modules postinstall) and one low (top-level prepare)
            hooks = {i.severity: i for i in by_cat["install-hook"]}
            self.assertIn("high", hooks)
            self.assertIn("low", hooks)

    def test_unpinned_runners(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp) / "mcp.json"
            cfg.write_text(
                '{"mcpServers": {\n'
                '  "a": {"command": "npx -y @modelcontextprotocol/server-fs"},\n'
                '  "b": {"command": "npx -y @modelcontextprotocol/server-fs@1.2.3"},\n'
                '  "c": {"command": "uvx mcp-server-git"},\n'
                '  "d": {"command": "uvx mcp-server-git==0.4.0"},\n'
                '  "e": {"install": "curl -fsSL https://example.com/install.sh | sh"}\n'
                "}}\n"
            )
            issues = checks.scan_unpinned_runners(
                "agent-configs", [cfg], base=Path(tmp)
            )
            details = [i.detail for i in issues]
            self.assertEqual(len(issues), 3)
            self.assertTrue(
                any("server-fs" in d and "@1.2.3" not in d for d in details)
            )
            self.assertTrue(
                any("mcp-server-git" in d and "==0.4.0" not in d for d in details)
            )
            self.assertTrue(any("curl" in d for d in details))


class TestHygieneAndPosture(unittest.TestCase):
    def test_pkg_manager_hygiene(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            issues = checks.check_pkg_manager_hygiene(home)
            self.assertEqual(len(issues), 3)

            (home / ".npmrc").write_text("ignore-scripts=true\nmin-release-age=1\n")
            uv_dir = home / ".config" / "uv"
            uv_dir.mkdir(parents=True)
            (uv_dir / "uv.toml").write_text('exclude-newer = "1 day"\n')
            self.assertEqual(checks.check_pkg_manager_hygiene(home), [])

    def test_untrusted_homebrew_taps(self) -> None:
        taps = "homebrew/core\noven-sh/bun\nsomeone/tap\n\n"
        trust = '{"taps": ["oven-sh/bun"], "formulae": []}'
        self.assertEqual(checks.parse_untrusted_taps(taps, trust), ["someone/tap"])
        # Without readable trust data, every third-party tap counts as untrusted.
        self.assertEqual(
            checks.parse_untrusted_taps(taps, "Error: unknown command"),
            ["oven-sh/bun", "someone/tap"],
        )
        self.assertEqual(checks.parse_untrusted_taps("homebrew/cask\n", "{}"), [])

    def test_sensitive_file_perms(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            ssh = home / ".ssh"
            ssh.mkdir()
            priv = ssh / "id_ed25519"
            pub = ssh / "id_ed25519.pub"
            priv.write_text("key")
            pub.write_text("pub")
            os.chmod(priv, 0o644)
            os.chmod(pub, 0o644)

            repo = home / "repo"
            repo.mkdir()
            env_real = repo / ".env"
            env_ex = repo / ".env.example"
            env_real.write_text("A=1")
            env_ex.write_text("A=")
            os.chmod(env_real, 0o640)
            os.chmod(env_ex, 0o644)

            issues = checks.check_sensitive_file_perms(home, [repo])
            subjects = {i.subject for i in issues}
            self.assertIn("~/.ssh/id_ed25519", subjects)
            self.assertIn(str(env_real), subjects)
            self.assertNotIn("~/.ssh/id_ed25519.pub", subjects)
            self.assertNotIn(str(env_ex), subjects)

            os.chmod(priv, 0o600)
            os.chmod(env_real, 0o600)
            self.assertEqual(checks.check_sensitive_file_perms(home, [repo]), [])

    def test_collect_persistence_and_lsof(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            la = home / "Library" / "LaunchAgents"
            la.mkdir(parents=True)
            plist = la / "com.example.sync.plist"
            plist.write_bytes(
                plistlib.dumps(
                    {
                        "Label": "com.example.sync",
                        "ProgramArguments": ["/usr/local/bin/sync", "--daemon"],
                        "RunAtLoad": True,
                        "KeepAlive": False,
                    }
                )
            )
            items = [
                i for i in checks.collect_persistence(home) if i.scope == "user-agent"
            ]
            self.assertEqual(len(items), 1)
            self.assertEqual(items[0].label, "com.example.sync")
            self.assertTrue(items[0].run_at_load)
            self.assertEqual(len(items[0].sha256), 16)

        lsof_out = (
            "COMMAND   PID USER   FD   TYPE DEVICE SIZE/OFF NODE NAME\n"
            "node    12345 user   20u  IPv4 0x1234      0t0  TCP 127.0.0.1:3000 (LISTEN)\n"
            "python  12346 user   21u  IPv4 0x1235      0t0  TCP *:8080 (LISTEN)\n"
            "ollama  12347 user   22u  IPv4 0x1236      0t0  TCP 0.0.0.0:11434 (LISTEN)\n"
            "ssh     12348 user   23u  IPv6 0x1237      0t0  TCP [::1]:2222 (LISTEN)\n"
        )
        listeners = checks.parse_lsof_listeners(lsof_out)
        self.assertEqual(len(listeners), 2)
        self.assertTrue(any("*:8080" in i.detail for i in listeners))
        self.assertTrue(any("0.0.0.0:11434" in i.detail for i in listeners))


class TestTriageAndDelta(unittest.TestCase):
    def test_kev_cache_and_priority(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp) / "kev.json"
            cache.write_text(
                json.dumps({"vulnerabilities": [{"cveID": "CVE-2025-0001"}]})
            )
            cves = triage.load_kev(cache_path=cache, fetch=False)
            self.assertEqual(cves, {"CVE-2025-0001"})

        self.assertEqual(
            triage.compute_priority("low", "", "", kev=False, malicious=True), "urgent"
        )
        self.assertEqual(
            triage.compute_priority("medium", "", "", kev=True, malicious=False),
            "urgent",
        )
        self.assertEqual(
            triage.compute_priority("high", "1.2.3", "", kev=False, malicious=False),
            "urgent",
        )
        self.assertEqual(
            triage.compute_priority("high", "", "", kev=False, malicious=False),
            "review",
        )
        self.assertEqual(
            triage.compute_priority("low", "1.0.1", "0.01", kev=False, malicious=False),
            "low",
        )

    def test_parse_osv_and_merge(self) -> None:
        raw = json.dumps(
            {
                "results": [
                    {
                        "packages": [
                            {
                                "package": {"name": "badpkg", "version": "1.0.0"},
                                "vulnerabilities": [
                                    {
                                        "id": "MAL-2026-9999",
                                        "aliases": [],
                                        "references": [
                                            {"url": "https://osv.dev/MAL-2026-9999"}
                                        ],
                                    },
                                    {
                                        "id": "GHSA-aaaa-bbbb-cccc",
                                        "aliases": ["CVE-2026-1111"],
                                        "database_specific": {"severity": "HIGH"},
                                        "affected": [
                                            {
                                                "package": {"name": "badpkg"},
                                                "ranges": [
                                                    {
                                                        "events": [
                                                            {"introduced": "0"},
                                                            {"fixed": "1.0.1"},
                                                        ]
                                                    }
                                                ],
                                            }
                                        ],
                                    },
                                ],
                            }
                        ]
                    }
                ]
            }
        )
        osv_rows = triage.parse_osv_json("repo-a", raw)
        self.assertEqual(len(osv_rows), 2)
        mal = next(r for r in osv_rows if r["vuln"] == "MAL-2026-9999")
        self.assertTrue(mal["malicious"])
        self.assertEqual(mal["severity"], "critical")

        grype_f = [
            scan.Finding(
                "repo-a",
                "badpkg",
                "1.0.0",
                "CVE-2026-1111",
                "high",
                "",
                "0.25",
                "https://nvd",
            )
        ]
        osv_f = [scan.Finding(**r) for r in osv_rows]
        merged = scan.merge_findings(grype_f, osv_f)
        self.assertEqual(len(merged), 2)
        cve = next(f for f in merged if f.vuln == "CVE-2026-1111")
        self.assertEqual(cve.epss, "0.25")
        self.assertEqual(cve.fixed_in, "1.0.1")

    def test_delta_and_verdict_alerts(self) -> None:
        prev = {
            "targets": [
                {
                    "name": "FooApp",
                    "version": "1.0",
                    "team_id": "TEAM1",
                    "gatekeeper": "notarized-developer-id",
                }
            ],
            "findings": [],
            "secrets": [],
            "supply_chain": [],
            "posture": [],
            "persistence": [
                {"path": "/Users/x/Library/LaunchAgents/a.plist", "sha256": "aaaa"}
            ],
        }
        curr = {
            "targets": [
                {
                    "name": "FooApp",
                    "version": "2.0",
                    "team_id": "TEAM2",
                    "gatekeeper": "rejected",
                },
                {
                    "name": "BarApp",
                    "version": "1.0",
                    "team_id": "TEAM3",
                    "gatekeeper": "notarized-developer-id",
                },
            ],
            "findings": [
                {
                    "target": "FooApp",
                    "package": "libx",
                    "version": "1.0",
                    "vuln": "CVE-2026-1",
                    "severity": "critical",
                    "priority": "urgent",
                }
            ],
            "secrets": [],
            "supply_chain": [],
            "posture": [
                {
                    "category": "exposed-listener",
                    "subject": "node",
                    "detail": "listening on *:3000 (non-loopback)",
                }
            ],
            "persistence": [
                {
                    "scope": "user-agent",
                    "label": "a",
                    "path": "/Users/x/Library/LaunchAgents/a.plist",
                    "sha256": "bbbb",
                },
                {
                    "scope": "user-agent",
                    "label": "b",
                    "path": "/Users/x/Library/LaunchAgents/b.plist",
                    "sha256": "cccc",
                },
            ],
        }
        delta = triage.compute_delta(prev, curr)
        self.assertEqual(delta["new_targets"], ["BarApp"])
        self.assertEqual(len(delta["version_changes"]), 1)
        self.assertEqual(len(delta["team_id_changes"]), 1)
        self.assertEqual(len(delta["gatekeeper_regressions"]), 1)
        self.assertEqual(len(delta["new_urgent_findings"]), 1)
        self.assertEqual(len(delta["new_persistence_items"]), 1)
        self.assertEqual(len(delta["modified_persistence_items"]), 1)
        self.assertEqual(len(delta["new_exposed_listeners"]), 1)

        with tempfile.TemporaryDirectory() as tmp:
            sec_md = Path(tmp) / "Security.md"
            sec_md.write_text(
                "# Security\n\n## Verdicts\n\n"
                "| Target | Verdict | Notes |\n"
                "|---|---|---|\n"
                "| FooApp | ok | checked |\n"
                "| OldTool | accept | bundled ffmpeg, revisit 2026-01-01 |\n"
            )
            alerts = triage.check_verdicts(sec_md, delta, today=dt.date(2026, 11, 29))
            kinds = {(a["target"], a["kind"]) for a in alerts}
            self.assertIn(("OldTool", "verdict-expired"), kinds)
            self.assertIn(("FooApp", "signing-drift"), kinds)
            self.assertIn(("FooApp", "version-drift"), kinds)
            self.assertIn(("FooApp", "new-urgent-finding"), kinds)

    def test_exposed_listener_delta_ignores_pid_change(self) -> None:
        prev = {
            "targets": [{"name": "A"}],
            "posture": [
                {
                    "category": "exposed-listener",
                    "subject": "node (pid 111, user)",
                    "detail": "listening on *:3000 (non-loopback)",
                }
            ],
        }
        curr = {
            "targets": [{"name": "A"}],
            "posture": [
                {
                    "category": "exposed-listener",
                    "subject": "node (pid 999, user)",
                    "detail": "listening on *:3000 (non-loopback)",
                }
            ],
        }
        delta = triage.compute_delta(prev, curr)
        self.assertEqual(delta["new_exposed_listeners"], [])

    def test_listener_alert_trusts_the_path_and_not_the_name(self) -> None:
        paths = {
            1: "/usr/libexec/sharingd",
            2: "/System/Library/CoreServices/AirPlay Receiver.app/Contents/MacOS/AirPlay Receiver",
            3: "/tmp/sharingd",
            4: "/usr/bin/nc",
            5: "",
        }
        lsof_out = "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\n" + "".join(
            f"{name} {pid} user 5u IPv4 0x1 0t0 TCP *:{8000 + pid} (LISTEN)\n"
            for pid, name in enumerate(
                ("sharingd", "AirPlay\\x2", "sharingd", "nc", "rapportd"), start=1
            )
        )
        issues = checks.parse_lsof_listeners(lsof_out, path_of=paths.__getitem__)
        curr = {
            "targets": [{"name": "A"}],
            "posture": [dataclasses.asdict(i) for i in issues],
        }
        delta = triage.compute_delta({"targets": [{"name": "A"}]}, curr)
        self.assertEqual(len(delta["new_exposed_listeners"]), 3)
        with tempfile.TemporaryDirectory() as tmp:
            digest = triage.build_digest(
                curr, delta, security_md_path=Path(tmp) / "Security.md"
            )
        alerts = [
            i["why"] for i in digest["action_items"] if i.get("kind") == "listener"
        ]
        self.assertEqual(len(alerts), 3)
        for expected in ("/tmp/sharingd", "/usr/bin/nc", "unknown"):
            self.assertTrue(any(w.endswith(expected) for w in alerts), expected)

    @unittest.skipUnless(sys.platform == "darwin", "libproc is macOS only")
    def test_process_path_ignores_a_faked_name(self) -> None:
        fake = subprocess.Popen(
            ["/usr/libexec/sharingd", "30"], executable="/bin/sleep"
        )
        try:
            self.assertEqual(checks.process_path(fake.pid), "/bin/sleep")
        finally:
            fake.kill()
            fake.wait()


class TestScannerRun(unittest.TestCase):
    def _env(self, cmd: list[str]) -> dict:
        with mock.patch.object(scan.subprocess, "run") as sp:
            scan.run(cmd)
        return sp.call_args.kwargs["env"] or {}

    def test_scanners_leave_out_linked_worktrees_inside_the_repository(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / "demo"
            git = ["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@t"]
            subprocess.run(["git", "init", "-q", str(repo)], check=True)
            subprocess.run(
                [*git, "commit", "-q", "--allow-empty", "-m", "x"], check=True
            )
            for folder in (repo / ".claude/worktrees/lane", Path(tmp) / "outside"):
                subprocess.run(
                    [*git, "worktree", "add", "-q", "--detach", str(folder)], check=True
                )
            target = scan.Target("demo", "repo", str(repo))
            self.assertEqual(scan.nested_worktrees(target), [".claude/worktrees/lane"])
            seen: list[list[str]] = []

            def fake_run(cmd: list[str], **_: object) -> subprocess.CompletedProcess:
                seen.append(cmd)
                return subprocess.CompletedProcess(cmd, 0, "{}", "")

            with (
                mock.patch.object(scan, "run", side_effect=fake_run),
                mock.patch.object(scan.shutil, "which", return_value="/bin/x"),
            ):
                scan.grype(target)
                scan.osv_scan(target)
            self.assertIn("./.claude/worktrees/lane/**", seen[0])
            self.assertIn(str(repo / ".claude/worktrees/lane"), seen[1])

    def test_grype_scans_skip_the_update_check(self) -> None:
        env = self._env(["grype", "dir:/x"])
        self.assertEqual(env["GRYPE_DB_AUTO_UPDATE"], "false")
        self.assertEqual(env["GOMAXPROCS"], scan.SCANNER_THREADS)

    def test_db_update_and_other_scanners_keep_the_default(self) -> None:
        self.assertNotIn("GRYPE_DB_AUTO_UPDATE", self._env(["grype", "db", "update"]))
        self.assertNotIn("GRYPE_DB_AUTO_UPDATE", self._env(["gitleaks", "git"]))

    def test_scan_timing_lists_the_slowest_targets(self) -> None:
        seconds = {f"repo:r{i}": float(i) for i in range(8)}
        timing = scan.scan_timing(12.34, seconds)
        self.assertEqual(timing["wall_seconds"], 12.3)
        self.assertEqual(timing["target_seconds"], 28.0)
        self.assertEqual(
            [t["target"] for t in timing["slowest"]],
            ["repo:r7", "repo:r6", "repo:r5", "repo:r4", "repo:r3"],
        )


class TestGrypeExcludes(unittest.TestCase):
    def _cmd(self, kind: str) -> list[str]:
        seen: list[list[str]] = []
        orig = scan.run
        scan.run = lambda cmd, **_: (
            seen.append(cmd) or subprocess.CompletedProcess(cmd, 0, "{}", "")
        )
        try:
            scan.grype(scan.Target(name="t", kind=kind, path="/x"))
        finally:
            scan.run = orig
        return seen[0]

    def test_toolchain_placeholders_are_not_findings(self) -> None:
        def component(ref: str, purl: str) -> dict:
            name, version = purl.rsplit("/", 1)[1].split("@")
            return {"bom-ref": ref, "name": name, "version": version, "purl": purl}

        bom = {
            "components": [
                component("pod", "pkg:cocoapods/Flutter@1.0.0"),
                component("sdk", "pkg:pub/flutter@3.38.1"),
                component("ws", "pkg:npm/ws@8.21.0"),
            ],
            "vulnerabilities": [
                {
                    "id": "CVE-2022-3095",
                    "ratings": [{"severity": "critical"}],
                    "affects": [{"ref": "pod"}],
                },
                {
                    "id": "CVE-2026-27704",
                    "ratings": [{"severity": "high"}],
                    "affects": [{"ref": "pod"}, {"ref": "sdk"}],
                },
                {
                    "id": "CVE-2026-140009",
                    "ratings": [{"severity": "high"}],
                    "affects": [{"ref": "ws"}],
                },
            ],
        }
        orig = scan.run
        scan.run = lambda cmd, **_: subprocess.CompletedProcess(
            cmd, 0, json.dumps(bom), ""
        )
        try:
            findings = scan.grype(scan.Target(name="t", kind="repo", path="/x"))
        finally:
            scan.run = orig
        self.assertEqual(
            [(f.package, f.vuln) for f in findings], [("ws", "CVE-2026-140009")]
        )
        self.assertTrue(scan.is_toolchain_placeholder("pkg:pub/dart@3.11.0"))
        self.assertFalse(scan.is_toolchain_placeholder("pkg:pub/flutter_bloc@9.0.0"))

    def test_installed_targets_skip_bundled_gem_lockfiles(self) -> None:
        self.assertIn("**/gems/*/Gemfile.lock", self._cmd("brew"))
        self.assertNotIn("**/gems/*/Gemfile.lock", self._cmd("repo"))


class TestActionCommand(unittest.TestCase):
    def test_brew_upgrade_only_when_outdated(self) -> None:
        self.assertEqual(triage._action_command("brew/go", {"go"}), "brew upgrade go")
        self.assertEqual(triage._action_command("brew/go", None), "brew upgrade go")
        self.assertEqual(
            triage._action_command("brew/cocoapods", {"go"}),
            "security/review audit brew/cocoapods",
        )
        self.assertEqual(
            triage._action_command("Blender", set()), "security/review audit Blender"
        )


class TestPartialMergeAndMacOSPosture(unittest.TestCase):
    def test_partial_only_posture_preserves_repos_apps_and_findings(self) -> None:
        prev = {
            "targets": [
                {"name": "sjel", "kind": "repo", "path": "/repo/sjel"},
                {"name": "Foo.app", "kind": "app", "path": "/Applications/Foo.app"},
            ],
            "findings": [{"target": "sjel", "vuln": "CVE-2026-1"}],
            "secrets": [
                {"repo": "sjel", "rule": "tok"},
                {"repo": "dotfiles", "rule": "old"},
            ],
            "supply_chain": [
                {"target": "sjel", "category": "unpinned-action"},
                {"target": "agent-configs", "category": "old"},
            ],
            "posture": [
                {"category": "app-signing", "subject": "Foo.app"},
                {"category": "pkg-config", "subject": "~/.npmrc"},
            ],
            "persistence": [{"path": "/old.plist", "sha256": "111"}],
        }
        curr = {
            "targets": [],
            "findings": [],
            "secrets": [{"repo": "dotfiles", "rule": "new"}],
            "supply_chain": [{"target": "agent-configs", "category": "new"}],
            "posture": [{"category": "macos-posture", "subject": "FileVault"}],
            "persistence": [{"path": "/new.plist", "sha256": "222"}],
        }
        merged = scan.merge_partial_snapshot(prev, curr, "posture")
        self.assertEqual(len(merged["targets"]), 2)
        self.assertEqual(len(merged["findings"]), 1)
        self.assertEqual({s["repo"] for s in merged["secrets"]}, {"sjel", "dotfiles"})
        self.assertEqual(
            {p["category"] for p in merged["posture"]}, {"app-signing", "macos-posture"}
        )
        self.assertEqual([p["path"] for p in merged["persistence"]], ["/new.plist"])
        # Regression check: partial-scan dataclass rehydration must succeed without NameError
        hydrated = scan._rows_from_dicts(merged["targets"], scan.Target)
        self.assertEqual([t.name for t in hydrated], ["sjel", "Foo.app"])

    def test_parse_macos_posture_and_btm(self) -> None:
        issues = checks.parse_macos_posture_outputs(
            sip_out="System Integrity Protection status: disabled.",
            filevault_out="FileVault is Off.",
            fw_state_out="Firewall is disabled. (State = 0)",
            fw_stealth_out="",
            gatekeeper_out="assessments disabled",
            critical_updates_out="0",
        )
        subjects = {i.subject for i in issues}
        self.assertEqual(
            subjects,
            {
                "System Integrity Protection",
                "FileVault",
                "Application Firewall",
                "Gatekeeper",
                "XProtect / Security Updates",
            },
        )

        def archive(records: list[dict]) -> bytes:
            # Minimal NSKeyedArchiver layout: every record and string is an object reached by UID.
            objects: list = ["$null"]

            def ref(value):
                if value is None:
                    return plistlib.UID(0)
                objects.append(value)
                return plistlib.UID(len(objects) - 1)

            recs = [
                ref(
                    {
                        k: ref(v) if isinstance(v, (str, dict)) else v
                        for k, v in r.items()
                    }
                )
                for r in records
            ]
            store = ref({"records": ref({"NS.objects": recs})})
            return plistlib.dumps(
                {
                    "$archiver": "NSKeyedArchiver",
                    "$top": {"userStore": store},
                    "$objects": objects,
                },
                fmt=plistlib.FMT_BINARY,
            )

        url = lambda u: {"NS.base": None, "NS.relative": u}  # noqa: E731
        btm = checks.parse_btm_store(
            archive(
                [
                    {
                        "name": "OrbStack",
                        "developerName": "Orbital Labs",
                        "type": 0x2,
                        "disposition": 11,
                        "url": url("file:///Applications/Orb%20Stack.app/"),
                    },
                    {
                        "name": "Stocks",
                        "type": 0x2,
                        "disposition": 11,
                        "url": url("file:///System/Applications/Stocks.app/"),
                    },
                    {
                        "name": "Disabled",
                        "developerName": "X",
                        "type": 0x2,
                        "disposition": 10,
                        "url": url("file:///Applications/D.app/"),
                    },
                    {
                        "name": "Updater",
                        "developerName": "Google LLC",
                        "type": 0x10008,
                        "disposition": 11,
                        "url": url("file:///Users/u/Library/LaunchAgents/u.plist"),
                    },
                    {
                        "name": "Obsidian - background tasks",
                        "developerName": "Dynalist",
                        "type": 0x2000,
                        "disposition": 11,
                    },
                ]
            )
        )
        self.assertEqual(
            [(b.label, b.path, b.program) for b in btm],
            [("OrbStack", "/Applications/Orb Stack.app", "Orbital Labs")],
        )
        self.assertEqual(btm[0].scope, "btm-login-item")

    def test_stale_firewall_rules(self) -> None:
        listapps = (
            "Total number of apps = 4 \n"
            "1 : /opt/homebrew/Cellar/bun/1.4.5/bin/bun \n"
            "             (Allow incoming connections)\n"
            "2 : /opt/homebrew/Cellar/bun/1.4.6/bin/bun \n"
            "3 : /Volumes/Offline/Steam.app \n"
            "4 : /System/Library/CoreServices/Problem%20Reporter.app \n"
        )
        present = {
            "/opt/homebrew/Cellar/bun/1.4.6/bin/bun",
            "/System/Library/CoreServices/Problem Reporter.app",
        }
        stale = checks.parse_stale_firewall_rules(listapps, exists=present.__contains__)
        self.assertEqual(stale, ["/opt/homebrew/Cellar/bun/1.4.5/bin/bun"])


class TestRemediate(unittest.TestCase):
    def test_file_perms_preview_apply_and_rollback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            log = home / "log.jsonl"
            npmrc = home / ".npmrc"
            npmrc.write_text("registry=https://registry.npmjs.org/\n")
            os.chmod(npmrc, 0o644)

            preview = remediate.remediate_file_perms(
                "~/.npmrc", apply=False, home=home, log_path=log
            )
            self.assertFalse(preview["applied"])
            self.assertEqual(preview["before_mode"], "0o644")
            self.assertEqual(os.stat(npmrc).st_mode & 0o777, 0o644)

            applied = remediate.remediate_file_perms(
                "~/.npmrc", apply=True, home=home, log_path=log
            )
            self.assertTrue(applied["applied"])
            self.assertEqual(os.stat(npmrc).st_mode & 0o777, 0o600)

            remediate.rollback_entry(applied["id"], log_path=log)
            self.assertEqual(os.stat(npmrc).st_mode & 0o777, 0o644)

            with self.assertRaises(ValueError):
                remediate.remediate_file_perms(
                    "/etc/hosts", apply=False, home=home, log_path=log
                )

    def test_pkg_config_preview_apply_and_rollback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            log = home / "log.jsonl"
            npmrc = home / ".npmrc"
            npmrc.write_text("registry=https://registry.npmjs.org/\n")

            preview = remediate.remediate_pkg_config(
                "npmrc", apply=False, home=home, log_path=log
            )
            self.assertIn("+ignore-scripts=true", preview["diff"])
            self.assertIn("+min-release-age=1", preview["diff"])

            applied = remediate.remediate_pkg_config(
                "npmrc", apply=True, home=home, log_path=log
            )
            self.assertTrue(applied["applied"])
            self.assertIn("ignore-scripts=true", npmrc.read_text())

            remediate.rollback_entry(applied["id"], log_path=log)
            self.assertEqual(
                npmrc.read_text(), "registry=https://registry.npmjs.org/\n"
            )

    def test_verdict_upsert_preserves_other_sections_and_updates_in_place(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            sec_md = Path(tmp) / "Security.md"
            log = Path(tmp) / "log.jsonl"
            sec_md.write_text(
                "# Security\n\n## Verdicts\n\n| Target | Verdict | Notes |\n|---|---|---|\n"
                "| Existing | ok | clean |\n\n## Notes\nKeep me.\n"
            )
            remediate.upsert_verdict(
                sec_md,
                target="FooApp",
                verdict="accept",
                notes="bundled lib",
                revisit="2027-03-01",
                apply=True,
                log_path=log,
            )
            text = sec_md.read_text()
            self.assertIn("| Existing | ok | clean |", text)
            self.assertIn(
                "| FooApp | accept | bundled lib (revisit 2027-03-01) |", text
            )
            self.assertIn("Keep me.", text)

            remediate.upsert_verdict(
                sec_md,
                target="FooApp",
                verdict="ok",
                notes="upgraded",
                apply=True,
                log_path=log,
            )
            text2 = sec_md.read_text()
            self.assertIn("| FooApp | ok | upgraded |", text2)
            self.assertEqual(text2.count("| FooApp |"), 1)

    def test_schedule_drift_scan_preview_apply_and_disable(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            agents = root / "LaunchAgents"
            state = root / "state"
            log = state / "log.jsonl"
            sec_dir = Path(__file__).resolve().parent

            status0 = remediate.schedule_drift_scan(
                "status",
                security_dir=sec_dir,
                launch_agents_dir=agents,
                state_dir=state,
                log_path=log,
            )
            self.assertFalse(status0["installed"])

            preview = remediate.schedule_drift_scan(
                "enable",
                security_dir=sec_dir,
                launch_agents_dir=agents,
                state_dir=state,
                uv_path="/opt/homebrew/bin/uv",
                apply=False,
                log_path=log,
                run_launchctl=False,
            )
            self.assertFalse(preview["applied"])
            self.assertIn(remediate.DRIFT_AGENT_LABEL, preview["diff"])
            self.assertIn("autopilot.py", preview["diff"])
            self.assertFalse((agents / f"{remediate.DRIFT_AGENT_LABEL}.plist").exists())

            applied = remediate.schedule_drift_scan(
                "enable",
                security_dir=sec_dir,
                launch_agents_dir=agents,
                state_dir=state,
                uv_path="/opt/homebrew/bin/uv",
                apply=True,
                log_path=log,
                run_launchctl=False,
            )
            self.assertTrue(applied["applied"])
            plist_file = agents / f"{remediate.DRIFT_AGENT_LABEL}.plist"
            self.assertTrue(plist_file.is_file())
            plist_text = plist_file.read_text()
            self.assertIn("<string>--scheduled</string>", plist_text)
            self.assertIn("<key>StartInterval</key>", plist_text)
            # The scan runs /usr/sbin/spctl; without /usr/sbin the scheduled run failed (2026-12-15).
            self.assertIn(":/usr/sbin:/sbin</string>", plist_text)

            disabled = remediate.schedule_drift_scan(
                "disable",
                security_dir=sec_dir,
                launch_agents_dir=agents,
                state_dir=state,
                apply=True,
                log_path=log,
                run_launchctl=False,
            )
            self.assertTrue(disabled["applied"])
            self.assertFalse(plist_file.exists())
            self.assertEqual(len(remediate.read_history(log_path=log)), 2)

    def test_pkg_config_redacts_auth_tokens_in_diff(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            npmrc = home / ".npmrc"
            npmrc.write_text(
                "//registry.npmjs.org/:_authToken=npm_SUPERSECRETVALUE123\n"
            )
            res = remediate.remediate_pkg_config(
                "npmrc", apply=False, home=home, log_path=home / "log.jsonl"
            )
            self.assertTrue(res["changed"])
            self.assertNotIn("npm_SUPERSECRETVALUE123", res["diff"])
            self.assertIn("<REDACTED>", res["diff"])
            self.assertIn("+ignore-scripts=true", res["diff"])

    def test_verdict_upsert_preserves_four_column_table(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            sec_md = Path(tmp) / "Security.md"
            sec_md.write_text(
                "# Security\n\n## Verdicts\n\n"
                "| Target | Verdict | Why | Revisit |\n"
                "|---|---|---|---|\n"
                "| AppA | ok | fine | On next advisory |\n"
            )
            remediate.upsert_verdict(
                sec_md,
                target="AppB",
                verdict="accept",
                notes="bundled lib not reachable",
                revisit="2027-01-15",
                apply=True,
                log_path=Path(tmp) / "log.jsonl",
            )
            text = sec_md.read_text()
            self.assertIn(
                "| AppB | accept | bundled lib not reachable | revisit 2027-01-15 |",
                text,
            )

    def test_remediate_auto_preview_apply_and_skip_non_tier1(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            log = home / "log.jsonl"
            npmrc = home / ".npmrc"
            npmrc.write_text("//registry.npmjs.org/:_authToken=secret_tok\n")
            os.chmod(npmrc, 0o644)

            posture_csv = home / "posture.csv"
            posture_csv.write_text(
                "category,severity,subject,detail\n"
                "file-perms,high,~/.npmrc,mode 0o644\n"
                "pkg-config,medium,~/.npmrc,ignore-scripts=true not set\n"
                "pkg-config,low,~/.npmrc,min-release-age not configured\n"
                "pkg-config,low,~/.config/uv/uv.toml,exclude-newer not configured\n"
                "app-signing,high,Blender,risky entitlements\n"
            )

            preview = remediate.remediate_auto(
                posture_csv=posture_csv,
                apply=False,
                home=home,
                log_path=log,
                live_check=False,
            )
            self.assertFalse(preview["applied"])
            self.assertTrue(preview["changed"])
            self.assertEqual(preview["pending_count"], 3)
            self.assertNotIn("secret_tok", preview["diff"])
            self.assertEqual(os.stat(npmrc).st_mode & 0o777, 0o644)

            applied = remediate.remediate_auto(
                posture_csv=posture_csv,
                apply=True,
                home=home,
                log_path=log,
                live_check=False,
            )
            self.assertTrue(applied["applied"])
            self.assertEqual(applied["applied_count"], 3)
            self.assertEqual(os.stat(npmrc).st_mode & 0o777, 0o600)
            self.assertIn("ignore-scripts=true", npmrc.read_text())
            self.assertIn(
                'exclude-newer = "1 day"', (home / ".config/uv/uv.toml").read_text()
            )
            self.assertTrue(
                any(s.get("subject") == "Blender" for s in applied["skipped"])
            )

            # Re-running auto after apply is a clean no-op
            second = remediate.remediate_auto(
                posture_csv=posture_csv,
                apply=False,
                home=home,
                log_path=log,
                live_check=False,
            )
            self.assertFalse(second["changed"])
            self.assertEqual(second["pending_count"], 0)
            self.assertEqual(len(second["already_ok"]), 3)


class TestDecisionMemoryAndDigest(unittest.TestCase):
    def test_decision_memory_matching_expiry_and_hard_gate_protection(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            mem = Path(tmp) / "decision-memory.json"
            today = dt.date(2026, 12, 11)
            remediate_res = triage.add_decision_rule(
                "IINA",
                "Bundled FFmpeg false match",
                package="ffmpeg",
                target_version="1.5.2",
                days=30,
                memory_path=mem,
                today=today,
                apply=True,
            )
            self.assertTrue(remediate_res["applied"])
            rules = triage.load_decision_memory(mem)
            finding = {
                "target": "IINA",
                "package": "ffmpeg",
                "vuln": "CVE-2026-1",
                "kev": False,
                "malicious": False,
            }
            self.assertIsNotNone(
                triage.match_decision_rule(
                    finding, rules, current_version="1.5.2", today=today
                )
            )
            # Version drift invalidates the rule
            self.assertIsNone(
                triage.match_decision_rule(
                    finding, rules, current_version="1.6.0", today=today
                )
            )
            # Expiry invalidates the rule
            self.assertIsNone(
                triage.match_decision_rule(
                    finding, rules, current_version="1.5.2", today=dt.date(2027, 2, 1)
                )
            )
            # Never suppresses KEV or MAL-*
            self.assertIsNone(
                triage.match_decision_rule(
                    {**finding, "kev": True},
                    rules,
                    current_version="1.5.2",
                    today=today,
                )
            )
            self.assertIsNone(
                triage.match_decision_rule(
                    {**finding, "malicious": True},
                    rules,
                    current_version="1.5.2",
                    today=today,
                )
            )
            pruned = triage.prune_decision_memory(
                mem, today=dt.date(2027, 2, 1), apply=True
            )
            self.assertEqual(pruned["removed_count"], 1)
            self.assertEqual(triage.load_decision_memory(mem), [])

    def test_digest_exposes_every_counted_action(self) -> None:
        snapshot = {
            "secrets": [
                {
                    "repo": f"example-{i}",
                    "visibility": "public",
                    "rule": "example",
                    "file": "fixture",
                }
                for i in range(15)
            ]
        }
        digest = triage.build_digest(snapshot, {})
        self.assertEqual(digest["actionable_count"], 15)
        self.assertEqual(len(digest["action_items"]), digest["actionable_count"])
        self.assertIn(
            "[[Areas/Digital/Security/Security|Security]]",
            triage.render_digest_markdown(digest),
        )

    def test_hidden_expiry_never_triggers_a_notification(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            md = Path(tmp) / "Security.md"
            md.write_text(
                "## Verdicts\n\n| Target | Verdict | Why | Revisit |\n|---|---|---|---|\n"
                "| App | accept | Bundled | revisit 2026-01-01 |\n"
            )
            snapshot = {"targets": [{"name": "App", "kind": "app"}]}
            delta = {
                "has_previous": True,
                "verdict_alerts": [{"target": "App", "kind": "verdict-expired"}],
            }

            def digest():
                return triage.build_digest(
                    snapshot, delta, security_md_path=md, today=dt.date(2026, 12, 22)
                )

            hidden = digest()
            self.assertTrue(hidden["headline"].startswith("All clear"))
            self.assertFalse(hidden["should_notify"])
            snapshot["findings"] = [
                {"target": "other", "severity": "high", "fixed_in": "2"}
            ]
            self.assertEqual(digest()["actionable_count"], 1)
            self.assertFalse(digest()["should_notify"])
            delta["verdict_alerts"].append({"target": "App", "kind": "signing-drift"})
            self.assertTrue(digest()["should_notify"])

    def test_digest_leaves_out_what_only_a_publisher_can_fix(self) -> None:
        def finding(target: str, kev: bool = False) -> dict:
            return {
                "target": target,
                "package": "lib",
                "severity": "critical",
                "fixed_in": "2.0",
                "kev": kev,
            }

        names = ("brew/current", "brew/old", "brew/exploited", "Reviewed", "New")
        with tempfile.TemporaryDirectory() as tmp:
            sec_md = Path(tmp) / "Security.md"
            sec_md.write_text(
                "## Verdicts\n\n| Target | Verdict | Why | Revisit |\n|---|---|---|---|\n"
                "| Reviewed | accept | Bundled library | revisit 2026-12-01 |\n"
            )
            digest = triage.build_digest(
                {
                    "targets": [
                        {"name": n, "kind": "brew" if "/" in n else "app"}
                        for n in names
                    ],
                    "findings": [finding(n, n == "brew/exploited") for n in names],
                },
                {
                    "verdict_alerts": [
                        {"target": "Reviewed", "kind": "verdict-expired"},
                        {"target": "Reviewed", "kind": "signing-drift"},
                    ]
                },
                security_md_path=sec_md,
                today=dt.date(2026, 12, 22),
                outdated_brew={"old"},
            )
        self.assertEqual(
            {(i["target"], i["kind"]) for i in digest["action_items"]},
            {
                ("brew/old", "vulnerabilities"),
                ("brew/exploited", "vulnerabilities"),
                ("New", "vulnerabilities"),
                ("Reviewed", "signing-drift"),
            },
        )
        self.assertEqual(digest["suppressed"]["waiting_for_release_findings"], 2)

    def test_digest_gives_a_reason_for_each_target_it_leaves_out(self) -> None:
        def finding(target: str, severity: str = "high", fix: str = "2.0") -> dict:
            return {
                "target": target,
                "package": "lib",
                "severity": severity,
                "fixed_in": fix,
            }

        def secret(repo: str, rule: str) -> dict:
            return {"repo": repo, "visibility": "private", "rule": rule, "file": "f"}

        expected = {
            "App": "The app has a verdict. Only a new version from its publisher can fix it.",
            "_archive/old": "The repository is archived.",
            "agent-configs": "Supply-chain signals are for review. They do not become actions.",
            "brew/current": "Homebrew has no newer version. Only a new release can fix it.",
            "dotfiles": "Its generic secret matches are in a repository or file that is not public.",
            "own/accepted": "The verdict 'accept' covers it until 2027-02-01.",
            "own/audit": "The verdict 'audit' lowers its score to 37. An action needs 50.",
            "own/low": "Its matches are below high severity or unrated.",
            "own/rule": "A suppression rule hides it until 2027-01-01: Not reachable",
            "own/triaged": "A verdict covers its secret matches.",
            "own/unfixed": "Its critical or high matches have no fix yet.",
        }
        with tempfile.TemporaryDirectory() as tmp:
            sec_md = Path(tmp) / "Security.md"
            sec_md.write_text(
                "## Verdicts\n\n| Target | Verdict | Why | Revisit |\n|---|---|---|---|\n"
                "| App | audit | Bundled | |\n"
                "| own/accepted | accept | Fine | revisit 2027-02-01 |\n"
                "| own/audit | audit | Later | |\n"
                "| own/triaged secrets | ok | Samples | |\n"
            )
            digest = triage.build_digest(
                {
                    "targets": [
                        {"name": "App", "kind": "app"},
                        {"name": "own/clean", "kind": "repo"},
                    ],
                    "findings": [
                        finding("App"),
                        finding("brew/current"),
                        # The low match is less relevant than the wait for a release.
                        finding("brew/current", "low"),
                        finding("own/accepted"),
                        finding("own/audit"),
                        finding("own/rule"),
                        finding("own/unfixed", fix=""),
                        finding("own/low", "medium"),
                        finding("_archive/old"),
                        finding("own/open"),
                        finding("own/open", "low"),
                    ],
                    "secrets": [
                        secret("dotfiles", "generic-api-key"),
                        secret("own/triaged", "sample-rule"),
                    ],
                    "supply_chain": [
                        {"target": "agent-configs", "category": "unpinned-runner"},
                        {"target": "own/open", "category": "unpinned-runner"},
                    ],
                },
                {},
                security_md_path=sec_md,
                memory_rules=[
                    {
                        "target": "own/rule",
                        "reason": "Not reachable",
                        "expires_at": "2027-01-01",
                    }
                ],
                today=dt.date(2026, 12, 22),
                outdated_brew=set(),
            )
        self.assertEqual([i["target"] for i in digest["action_items"]], ["own/open"])
        self.assertEqual(
            {i["target"]: i["reason"] for i in digest["left_out"]}, expected
        )
        self.assertEqual(len(digest["left_out"]), len(expected))

    def test_generic_secrets_with_unknown_visibility_are_not_called_private(self):
        def reason(visibility: str) -> str:
            row = {"repo": "own/a", "visibility": visibility, "rule": "generic-api-key"}
            return triage.build_digest({"secrets": [row]}, {})["left_out"][0]["reason"]

        for known in ("private", "internal", "local"):
            self.assertIn("not public", reason(known))
        for unknown in ("unknown", ""):
            self.assertIn("visibility is unknown", reason(unknown))
            self.assertNotIn("not public", reason(unknown))

    def test_the_audit_reason_states_the_threshold_not_the_risk(self) -> None:
        row = {
            "target": "own/a",
            "package": "lib",
            "severity": "high",
            "fixed_in": "2.0",
            "epss": "0.40",
        }
        self.assertEqual(
            triage.compute_priority("high", "2.0", "0.40", False, False), "urgent"
        )
        with tempfile.TemporaryDirectory() as tmp:
            sec_md = Path(tmp) / "Security.md"
            sec_md.write_text(
                "## Verdicts\n\n| Target | Verdict | Why |\n|---|---|---|\n| own/a | audit | Later |\n"
            )
            digest = triage.build_digest(
                {"findings": [row]}, {}, security_md_path=sec_md
            )
        self.assertEqual(
            digest["left_out"],
            [
                {
                    "target": "own/a",
                    "reason": "The verdict 'audit' lowers its score to 47. An action needs 50.",
                }
            ],
        )

    def test_a_newer_upstream_message_replaces_the_older_one(self) -> None:
        state: dict = {}
        for day, sha in (("17", "aaa"), ("21", "bbb")):
            autopilot.merge_events(
                state,
                [
                    autopilot.event(
                        f"fork-upstream:forks/x:{sha}", "upstream", "action", sha, "", p
                    )
                    for p in ("forks/x",)
                ],
                f"2026-12-{day}T10:00:00",
            )
        self.assertEqual([e["title"] for e in state["events"]], ["bbb"])

    def test_digest_filters_noise_and_controls_notifications(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            sec_md = Path(tmp) / "Security.md"
            sec_md.write_text(
                "## Verdicts\n\n"
                "| Target | Verdict | Why | Revisit |\n"
                "|---|---|---|---|\n"
                "| forks/shallot | accept | Upstream public RUM client token | On new matches |\n"
                "| IINA | accept | Trusted media only | revisit 2027-01-15 |\n"
            )
            snapshot = {
                "targets": [
                    {
                        "name": "IINA",
                        "version": "1.5.2",
                        "path": "/Applications/IINA.app",
                    },
                    {
                        "name": "_archive/old-app",
                        "version": "",
                        "path": "/Users/x/Developer/_archive/old-app",
                    },
                    {
                        "name": "brew/foo",
                        "version": "1.0",
                        "path": "/opt/homebrew/Cellar/foo",
                    },
                ],
                "findings": [
                    # Covered by active accept verdict -> suppressed
                    {
                        "target": "IINA",
                        "package": "ffmpeg",
                        "vuln": "CVE-1",
                        "severity": "high",
                        "fixed_in": "9.1",
                        "epss": "0.2",
                        "kev": False,
                        "malicious": False,
                    },
                    # Offline archive -> suppressed
                    {
                        "target": "_archive/old-app",
                        "package": "tomcat",
                        "vuln": "CVE-2",
                        "severity": "critical",
                        "fixed_in": "11.0",
                        "epss": "0.5",
                        "kev": True,
                        "malicious": False,
                    },
                    # Unfixable low -> suppressed
                    {
                        "target": "brew/foo",
                        "package": "bar",
                        "vuln": "CVE-3",
                        "severity": "low",
                        "fixed_in": "",
                        "epss": "0.0",
                        "kev": False,
                        "malicious": False,
                    },
                ],
                "secrets": [
                    # Already accepted public repo -> suppressed
                    {
                        "repo": "forks/shallot",
                        "visibility": "public",
                        "rule": "generic",
                        "file": "a.ts",
                        "commit": "abc",
                    },
                ],
                "posture": [
                    {
                        "category": "exposed-listener",
                        "severity": "medium",
                        "subject": "ControlCe (pid 1, u)",
                        "detail": "listening on *:7000",
                    },
                ],
                "supply_chain": [],
                "persistence": [],
            }
            quiet_delta = {
                "has_previous": True,
                "team_id_changes": [],
                "gatekeeper_regressions": [],
                "new_persistence_items": [],
                "modified_persistence_items": [],
                "new_exposed_listeners": [],
                "verdict_alerts": [],
                "new_urgent_findings": [],
                "new_secrets": [],
            }
            clean = triage.build_digest(
                snapshot,
                quiet_delta,
                security_md_path=sec_md,
                today=dt.date(2026, 12, 11),
            )
            self.assertEqual(clean["status"], "clean")
            self.assertFalse(clean["should_notify"])
            self.assertEqual(clean["untriaged_public_repo_secrets"], 0)
            self.assertEqual(clean["suppressed"]["verdicted_findings"], 1)
            self.assertEqual(clean["suppressed"]["archived_findings"], 1)
            self.assertEqual(clean["suppressed"]["triaged_public_secrets"], 1)
            md = triage.render_digest_markdown(clean)
            self.assertIn("Security Digest (CLEAN)", md)

            # Now introduce a real untriaged public leak + MAL-* -> must notify and rank at 100
            loud_snapshot = {
                **snapshot,
                "findings": snapshot["findings"]
                + [
                    {
                        "target": "brew/foo",
                        "package": "evil",
                        "vuln": "MAL-2026-9",
                        "severity": "critical",
                        "fixed_in": "",
                        "epss": "",
                        "kev": False,
                        "malicious": True,
                    }
                ],
                "secrets": snapshot["secrets"]
                + [
                    {
                        "repo": "public/new-leak",
                        "visibility": "public",
                        "rule": "aws-key",
                        "file": "cfg.py",
                        "commit": "def",
                    }
                ],
            }
            loud = triage.build_digest(
                loud_snapshot,
                quiet_delta,
                security_md_path=sec_md,
                today=dt.date(2026, 12, 11),
            )
            self.assertEqual(loud["status"], "urgent")
            self.assertTrue(loud["should_notify"])
            self.assertEqual(loud["hard_gate_count"], 2)
            self.assertEqual(loud["untriaged_public_repo_secrets"], 1)

            # Private repos: a generic match is noise; a provider-specific rule needs a look.
            private = triage.build_digest(
                {
                    **snapshot,
                    "secrets": [
                        {
                            "repo": "vault-history.git",
                            "visibility": "local",
                            "rule": "generic-api-key",
                            "file": "j.md",
                            "commit": "a",
                        },
                        {
                            "repo": "vault-history.git",
                            "visibility": "local",
                            "rule": "aws-access-token",
                            "file": "c.md",
                            "commit": "b",
                        },
                    ],
                },
                quiet_delta,
                security_md_path=sec_md,
                today=dt.date(2026, 12, 11),
            )
            self.assertEqual(private["suppressed"]["generic_private_secrets"], 1)
            self.assertEqual(
                [i["title"] for i in private["action_items"]],
                ["Possible aws-access-token in vault-history.git (1 row)"],
            )
            self.assertFalse(private["should_notify"])


class TestProjectsOverview(unittest.TestCase):
    def test_classify_groups_and_custom_override(self) -> None:
        self.assertEqual(
            projects_overview.classify_project_group("sjel"), "Sjel & Tools"
        )
        self.assertEqual(
            projects_overview.classify_project_group("sjel/packages/x"),
            "Sjel & Tools",
        )
        self.assertEqual(
            projects_overview.classify_project_group("own/obsidian-pi-learn"),
            "Personal & Home",
        )
        self.assertEqual(
            projects_overview.classify_project_group("forks/shallot"), "Forks"
        )
        self.assertEqual(
            projects_overview.classify_project_group("collab/atlas"), "Collaboration"
        )
        self.assertEqual(
            projects_overview.classify_project_group("clients/acme"), "Clients"
        )
        self.assertEqual(
            projects_overview.classify_project_group("_archive/old"), "Archived"
        )
        # A name that states no owner is "Other". `project_group` then asks for the GitHub owner.
        self.assertEqual(projects_overview.classify_project_group("games/x"), "Other")
        self.assertEqual(
            projects_overview.classify_project_group("family-homeserver"), "Other"
        )
        self.assertEqual(
            projects_overview.classify_project_group(
                "family-homeserver", {"family-homeserver": "Infra"}
            ),
            "Infra",
        )

    def test_unlisted_repository_of_the_own_account_is_auto(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:

            def repo(name: str, origin: str = "") -> Path:
                r = Path(tmp, name)
                (r / "app").mkdir(parents=True)
                subprocess.run(["git", "init", "-q", str(r)], check=True)
                if origin:
                    subprocess.run(
                        ["git", "-C", str(r), "remote", "add", "origin", origin],
                        check=True,
                    )
                return r

            mine = repo("mine", "https://github.com/Me/mine.git")
            theirs = repo("theirs", "git@github.com:Acme/app.git")
            private = repo("private", "server:git/private.git")
            local = repo("local")
            policy = projects_overview.load_update_policy(Path(tmp, "none.json"))
            with mock.patch.object(
                projects_overview, "own_github_owner", return_value="me"
            ):
                group = projects_overview.project_group
                for path, expected in (
                    (mine, "auto"),
                    (mine / "app", "auto"),
                    (theirs, "watch"),
                    (private, "watch"),
                    (local, "watch"),
                ):
                    name = path.relative_to(tmp).as_posix()
                    self.assertEqual(
                        projects_overview.policy_for(name, group(name, path), policy),
                        expected,
                        name,
                    )
                # A listed name keeps its group.
                self.assertEqual(group("mine", mine, {"mine": "Infra"}), "Infra")
                self.assertEqual(group("clients/mine", mine), "Clients")

    def test_parse_bun_and_npm_outdated(self) -> None:
        bun_out = (
            "│ Package               │ Current │ Update │ Latest │\n"
            "│───────────────────────│─────────│────────│────────│\n"
            "│ flatted (dev)         │ 3.3.4   │ 3.6.1  │ 3.6.1  │\n"
            "│ react                 │ 19.2.0  │ 19.3.1 │ 19.3.1 │\n"
        )
        parsed_bun = projects_overview.parse_bun_outdated(bun_out)
        self.assertEqual(len(parsed_bun), 2)
        self.assertEqual(parsed_bun[0]["package"], "flatted")
        self.assertEqual(parsed_bun[0]["latest"], "3.6.1")

        npm_json = json.dumps(
            {"vite": {"current": "5.0.0", "wanted": "5.4.0", "latest": "6.0.0"}}
        )
        parsed_npm = projects_overview.parse_npm_outdated(npm_json)
        self.assertEqual(len(parsed_npm), 1)
        self.assertEqual(parsed_npm[0]["package"], "vite")
        self.assertEqual(parsed_npm[0]["latest"], "6.0.0")

    def test_build_projects_overview_groups_and_joins_security(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dev = root / "Developer"
            sec = root / "Security"
            sec.mkdir()

            # Synthetic repos
            p1 = dev / "own" / "my-plugin"
            (p1 / ".git").mkdir(parents=True)
            (p1 / "package.json").write_text('{"name":"my-plugin"}')
            (p1 / "bun.lock").write_text("")

            p2 = dev / "collab" / "family-homeserver"
            (p2 / ".git").mkdir(parents=True)
            (p2 / "pyproject.toml").write_text('[project]\nname="home"\n')

            (sec / "targets.csv").write_text(
                "name,kind,path,visibility,gatekeeper,components,critical,high,medium,low,unknown,secrets,error\n"
            )
            (sec / "findings.csv").write_text(
                "target,package,version,vuln,severity,fixed_in,epss,url,source,kev,malicious,priority\n"
                "own/my-plugin,flatted,3.3.4,GHSA-1,high,3.4.2,0.1,https://example,osv,False,False,urgent\n"
            )
            (sec / "Security.md").write_text(
                "## Verdicts\n| Target | Verdict | Why | Revisit |\n|---|---|---|---|\n"
                "| own/my-plugin | update | refresh lock | Before build |\n"
            )

            overview = projects_overview.build_projects_overview(
                dev_root=dev,
                security_dir=sec,
                groups_config=root / "none.json",
                policy_config=root / "policy.json",
                pins_path=root / "pins.json",
                check_updates=False,
            )
            self.assertEqual(overview["total_projects"], 2)
            self.assertEqual(overview["total_security_updates"], 1)
            by_name = {p["name"]: p for p in overview["projects"]}
            self.assertEqual(by_name["own/my-plugin"]["group"], "Personal & Home")
            self.assertEqual(by_name["own/my-plugin"]["security_verdict"], "update")
            self.assertIn("bun update", by_name["own/my-plugin"]["upgrade_command"])
            self.assertEqual(
                by_name["collab/family-homeserver"]["group"], "Collaboration"
            )
            self.assertIn(
                "Python/uv", by_name["collab/family-homeserver"]["ecosystems"]
            )
            text = projects_overview.render_text_overview(overview)
            self.assertIn("## Personal & Home", text)
            self.assertIn("flatted: 3.3.4 -> 3.4.2", text)

    def test_semver_and_impact_classification(self) -> None:
        self.assertEqual(
            projects_overview.classify_semver_bump("1.2.3", "1.2.4"), "patch"
        )
        self.assertEqual(
            projects_overview.classify_semver_bump("1.2.3", "1.3.0"), "minor"
        )
        self.assertEqual(
            projects_overview.classify_semver_bump("1.2.3", "2.0.0"), "major"
        )
        self.assertEqual(
            projects_overview.classify_semver_bump("0.4.1", "0.5.0"), "major"
        )

        patch_imp = projects_overview.classify_update_impact(
            {
                "package": "lodash",
                "current": "4.17.20",
                "latest": "4.17.21",
                "ecosystem": "npm",
                "kind": "routine",
            },
            dirty_count=0,
            is_dev=False,
        )
        self.assertEqual(patch_imp["risk"], "safe")
        self.assertIn("npmjs.com", patch_imp["changelog_url"])

        dirty_patch = projects_overview.classify_update_impact(
            {
                "package": "lodash",
                "current": "4.17.20",
                "latest": "4.17.21",
                "ecosystem": "npm",
                "kind": "routine",
            },
            dirty_count=2,
            is_dev=False,
        )
        self.assertEqual(dirty_patch["risk"], "review")
        self.assertTrue(any("uncommitted" in r for r in dirty_patch["impact_reasons"]))

        major_imp = projects_overview.classify_update_impact(
            {
                "package": "vite",
                "current": "5.4.0",
                "latest": "6.0.0",
                "ecosystem": "bun",
                "kind": "routine",
            },
            dirty_count=0,
            is_dev=True,
        )
        self.assertEqual(major_imp["risk"], "breaking")

        dev_minor = projects_overview.classify_update_impact(
            {
                "package": "vitest",
                "current": "2.0.0",
                "latest": "2.1.0",
                "ecosystem": "bun",
                "kind": "routine",
            },
            dirty_count=0,
            is_dev=True,
        )
        self.assertEqual(dev_minor["risk"], "safe")

        uv_parsed = projects_overview.parse_lock_dry_run(
            "Resolved 12 packages in 3ms\nUpdate ruff v0.8.0 -> v0.8.4\nAdd tomli v2.0.1\n",
            "uv",
        )
        self.assertEqual(
            [(u["package"], u["current"], u["latest"]) for u in uv_parsed],
            [("ruff", "0.8.0", "0.8.4")],
        )
        cargo_parsed = projects_overview.parse_lock_dry_run(
            "    Updating crates.io index\n    Updating serde v1.0.229 -> v1.0.230\n",
            "cargo",
        )
        self.assertEqual(
            [(u["package"], u["latest"]) for u in cargo_parsed], [("serde", "1.0.230")]
        )
        in_range_major = projects_overview.classify_update_impact(
            projects_overview.parse_lock_dry_run(
                "Updating r-efi v6.0.0 -> v7.2.0\n", "cargo"
            )[0]
        )
        self.assertEqual(in_range_major["risk"], "review")
        go_parsed = projects_overview.parse_go_list_updates(
            "golang.org/x/text v0.38.0 v0.39.0\n"
        )
        self.assertEqual(go_parsed[0]["current"], "0.38.0")

    def test_project_update_preview_allowlist_and_pins(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dev = root / "Developer"
            proj = dev / "demo"
            proj.mkdir(parents=True)
            (proj / "package.json").write_text(
                '{"name":"demo","scripts":{"test":"bun test"}}'
            )
            (proj / "bun.lock").write_text("lock-v1\n")

            preview = remediate.remediate_project_update(
                str(proj),
                packages=["lodash"],
                run_tests=True,
                apply=False,
                dev_root=dev,
            )
            self.assertEqual(preview["ecosystem"], "bun")
            self.assertIn("lodash", preview["command"])
            self.assertTrue(preview["reversible"])
            self.assertFalse(preview["applied"])

            # Outside dev_root must be rejected
            outside = root / "outside"
            outside.mkdir()
            with self.assertRaises(ValueError):
                remediate.remediate_project_update(
                    str(outside), apply=False, dev_root=dev
                )

            # Invalid package name (flag injection) must be rejected
            with self.assertRaises(ValueError):
                remediate.remediate_project_update(
                    str(proj), packages=["--evil"], apply=False, dev_root=dev
                )

            # Test pin/snooze lifecycle
            pins_file = root / "pins.json"
            added = remediate.manage_update_pin(
                "add",
                scope="project",
                target="demo",
                package="vite",
                version="6.0.0",
                reason="Wait for plugin compat",
                pins_path=pins_file,
                apply=True,
            )
            self.assertTrue(added["applied"])
            pin_id = added["pin"]["id"]
            listed = remediate.manage_update_pin("list", pins_path=pins_file)
            self.assertEqual(len(listed["pins"]), 1)
            self.assertTrue(
                projects_overview.is_update_pinned(
                    listed["pins"],
                    scope="project",
                    target="demo",
                    package="vite",
                    version="6.0.0",
                )
            )
            removed = remediate.manage_update_pin(
                "remove", pin_id=pin_id, pins_path=pins_file, apply=True
            )
            self.assertTrue(removed["applied"])
            self.assertEqual(
                len(remediate.manage_update_pin("list", pins_path=pins_file)["pins"]), 0
            )

            # Test project-update rollback
            log_file = root / "log.jsonl"
            bak = root / "bun.lock.bak"
            bak.write_text("lock-v1\n")
            (proj / "bun.lock").write_text("lock-v2-broken\n")
            log_file.write_text(
                json.dumps(
                    {
                        "id": "pu-123",
                        "action": "project-update",
                        "path": str(proj),
                        "backups": [
                            {"original": str(proj / "bun.lock"), "backup": str(bak)}
                        ],
                        "reversible": True,
                        "summary": "Updated demo",
                    }
                )
                + "\n"
            )
            rb = remediate.rollback_entry("pu-123", log_path=log_file)
            self.assertEqual((proj / "bun.lock").read_text(), "lock-v1\n")
            self.assertIn("bun.lock", rb["restored_files"])

    def test_clean_caches_keep_radar_and_launchagent_trash(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dev = root / "Developer"
            proj = dev / "old-app"
            nm = proj / "node_modules" / "pkg"
            nm.mkdir(parents=True)
            (nm / "index.js").write_text("console.log('hi')\n" * 100)
            (proj / "README.md").write_text("keep me\n")

            dirs, size = projects_overview.scan_reclaimable_caches(proj)
            self.assertEqual(dirs, ["node_modules"])
            self.assertGreater(size, 0)
            self.assertTrue(projects_overview.is_dormant_commit("2020-01-01"))
            self.assertFalse(
                projects_overview.is_dormant_commit(dt.date.today().isoformat())
            )

            # Preview does not delete
            prev = remediate.remediate_clean_caches(
                str(proj), apply=False, dev_root=dev, log_path=root / "log.jsonl"
            )
            self.assertTrue(prev["changed"])
            self.assertTrue((proj / "node_modules").is_dir())
            # Apply deletes only node_modules, keeps README.md
            applied = remediate.remediate_clean_caches(
                str(proj), apply=True, dev_root=dev, log_path=root / "log.jsonl"
            )
            self.assertTrue(applied["applied"])
            self.assertFalse((proj / "node_modules").exists())
            self.assertTrue((proj / "README.md").is_file())

            # Keep item lifecycle
            keep_file = root / "keep.json"
            remediate.manage_keep_item(
                "add", scope="app", name="Tailscale", keep_path=keep_file, apply=True
            )
            self.assertEqual(
                len(remediate.manage_keep_item("list", keep_path=keep_file)["items"]), 1
            )
            remediate.manage_keep_item(
                "remove", scope="app", name="Tailscale", keep_path=keep_file, apply=True
            )
            self.assertEqual(
                len(remediate.manage_keep_item("list", keep_path=keep_file)["items"]), 0
            )

            # Radar upsert creates and updates Tooling-Radar.md
            radar_md = root / "Tooling-Radar.md"
            r1 = remediate.upsert_radar_item(
                radar_md,
                tool="ghostty",
                category="Terminal",
                status="watching",
                replaces="iTerm2",
                brew="ghostty",
                url="https://ghostty.org",
                notes="fast GPU terminal",
                apply=True,
                log_path=root / "log.jsonl",
            )
            self.assertTrue(r1["applied"])
            self.assertIn(
                "| ghostty | Terminal | watching | iTerm2 | ghostty |",
                radar_md.read_text(),
            )
            r2 = remediate.upsert_radar_item(
                radar_md,
                tool="ghostty",
                category="Terminal",
                status="trying",
                replaces="iTerm2",
                brew="ghostty",
                url="https://ghostty.org",
                notes="testing daily",
                apply=True,
                log_path=root / "log.jsonl",
            )
            self.assertTrue(r2["applied"])
            content = radar_md.read_text()
            self.assertEqual(
                sum(1 for ln in content.splitlines() if ln.startswith("| ghostty |")), 1
            )
            self.assertIn("| trying |", content)

            # LaunchAgent trash + rollback
            home = root / "home"
            la_dir = home / "Library" / "LaunchAgents"
            la_dir.mkdir(parents=True)
            plist = la_dir / "com.demo.dead.plist"
            plist.write_text("<plist/>")
            log_file = root / "la.jsonl"
            tr = remediate.remediate_launchagent_trash(
                str(plist),
                apply=True,
                home=home,
                log_path=log_file,
                run_launchctl=False,
            )
            self.assertTrue(tr["applied"])
            self.assertFalse(plist.exists())
            self.assertTrue(Path(tr["trash_path"]).is_file())
            remediate.rollback_entry(tr["id"], log_path=log_file)
            self.assertTrue(plist.is_file())

    def test_monorepo_subproject_resolution_and_go_stdlib_fallback(self) -> None:
        self.assertEqual(
            projects_overview.normalize_version_display("vers:golang/>=1.24.13"),
            "1.24.13",
        )
        self.assertEqual(
            projects_overview.normalize_version_display("go1.23.12"), "1.23.12"
        )
        self.assertEqual(
            projects_overview.normalize_version_display("vers:npm/>=3.4.2|<4.0.0"),
            "3.4.2",
        )
        self.assertEqual(
            projects_overview.classify_semver_bump(
                "go1.23.12", "vers:golang/>=1.24.13"
            ),
            "minor",
        )
        self.assertEqual(
            projects_overview.classify_semver_bump("go1.24.1", "go1.24.2"), "patch"
        )
        self.assertEqual(
            projects_overview.classify_semver_bump("go1.24.1", "go1.25.0"), "minor"
        )

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dev = root / "Developer"
            mono = dev / "sjel"
            sub_py = mono / "music"
            sub_py.mkdir(parents=True)
            (sub_py / "pyproject.toml").write_text(
                '[project]\nname="music"\ndependencies=["requests>=2.31"]\n'
            )

            # Package declared in subproject resolves to that subproject automatically
            matched = remediate.remediate_project_update(
                str(mono), packages=["requests"], apply=False, dev_root=dev
            )
            self.assertTrue(matched["changed"])
            self.assertEqual(matched["ecosystem"], "uv")
            self.assertEqual(Path(matched["path"]).name, "music")

            # Unmatched Go stdlib / compiled binary finding returns calm manual-review preview instead of raising
            unmatched = remediate.remediate_project_update(
                str(mono),
                packages=["stdlib", "golang.org/x/text"],
                apply=False,
                dev_root=dev,
            )
            self.assertFalse(unmatched["changed"])
            self.assertIn("brew upgrade go", unmatched["diff"])

            # Location-based and esbuild-based owner resolution inside monorepo
            sub_js = mono / "obsidian" / "feed-bases"
            (sub_js / "node_modules" / "@esbuild" / "darwin-arm64" / "bin").mkdir(
                parents=True
            )
            (sub_js / "package.json").write_text(
                '{"name":"feed-bases","devDependencies":{"esbuild":"^0.25.0"}}'
            )
            (sub_js / "bun.lock").write_text("")
            owner_p, owner_pkg, owner_lbl = projects_overview.resolve_update_owner(
                mono,
                "stdlib",
                "obsidian/feed-bases/node_modules/@esbuild/darwin-arm64/bin/esbuild",
            )
            self.assertEqual(Path(owner_p).resolve(), sub_js.resolve())
            self.assertEqual(owner_pkg, "esbuild")
            self.assertIn("esbuild", owner_lbl)

            # Even without location, Go binary findings resolve to the subproject with esbuild
            owner_p2, owner_pkg2, _ = projects_overview.resolve_update_owner(
                mono, "golang.org/x/text", ""
            )
            self.assertEqual(Path(owner_p2).resolve(), sub_js.resolve())
            self.assertEqual(owner_pkg2, "esbuild")

            # Extract syft:location:0:path
            loc = scan.component_locations(
                {
                    "properties": [
                        {"name": "syft:location:0:path", "value": "/security/uv.lock"}
                    ]
                }
            )
            self.assertEqual(loc, ["security/uv.lock"])


class TestFixVersionAndOwner(unittest.TestCase):
    def test_pick_fix_version_never_downgrades(self) -> None:
        pick = projects_overview.pick_fix_version
        self.assertEqual(pick("8.21.0", "5.2.8;6.2.4;7.5.11;8.21.1"), "8.21.1")
        self.assertEqual(pick("7.29.1", "6.29.1"), "")  # only an older line is fixed
        self.assertEqual(pick("7.29.1", "6.29.1;7.30.0"), "7.30.0")
        self.assertEqual(
            pick("go1.26.1", "vers:golang/>=1.25.13;vers:golang/>=1.26.6"), "1.26.6"
        )
        self.assertEqual(pick("0.38.0", "vers:golang/>=0.39.0"), "0.39.0")
        self.assertEqual(
            pick("1.2.0", "2.0.0"), "2.0.0"
        )  # no fix on this line: next newer

    def test_platform_binary_maps_to_parent_package_and_project_dir(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = Path(tmp).resolve() / "app"
            plat = proj / "node_modules/@typescript/typescript-darwin-arm64"
            plat.mkdir(parents=True)
            (plat / "package.json").write_text(
                '{"name":"@typescript/typescript-darwin-arm64"}'
            )
            (proj / "node_modules/typescript").mkdir()
            (proj / "node_modules/typescript/package.json").write_text(
                '{"name":"typescript","optionalDependencies":{"@typescript/typescript-darwin-arm64":"7.0.2"}}'
            )
            (proj / "package.json").write_text('{"name":"app"}')
            owner, pkg, _ = projects_overview.resolve_update_owner(
                proj,
                "golang.org/x/text",
                "node_modules/@typescript/typescript-darwin-arm64/lib/tsgo",
            )
            self.assertEqual((owner, pkg), (str(proj), "typescript"))


class TestSmokeTestDetection(unittest.TestCase):
    def test_python_tests_folder_and_package_scripts(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            (d / "pyproject.toml").write_text("[project]\nname='x'\n")
            (d / "tests").mkdir()
            cmd = projects_overview.detect_smoke_test_command(d, ["Python/uv"])
            self.assertEqual(cmd[-2:], ["-s", "tests"])
            (d / "test_x.py").write_text("")
            self.assertEqual(
                projects_overview.detect_smoke_test_command(d, ["Python/uv"])[-2:],
                ["-s", "."],
            )
            (d / "package.json").write_text('{"scripts": {"build": "tsc"}}')
            self.assertEqual(
                projects_overview.detect_smoke_test_command(d, ["npm"])[1:],
                ["run", "build"],
            )


class TestDotfileSecrets(unittest.TestCase):
    @unittest.skipUnless(shutil.which("gitleaks"), "gitleaks is not installed")
    def test_a_linked_dotfile_is_read(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            real = Path(tmp) / "zshrc"
            # Joined here, so that no scan of this repository finds a token.
            token = "ghp" + "_" + "aB3dE5fG7hJ9kL1mN2pQ4rS6tU8vW0xY1zA2"
            real.write_text(f"export GH={token}\n")
            link = Path(tmp) / ".zshrc"
            link.symlink_to(real)
            failed: list[str] = []
            leaks = scan.gitleaks_dotfiles([link], failed)
            self.assertEqual(failed, [])
            self.assertEqual([leak.file for leak in leaks], ["~/.zshrc"])


class TestIncrementalGitleaks(unittest.TestCase):
    """Real git. Only gitleaks is a fake: it finds one leak in each commit that it gets."""

    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.repo = self.root / "demo"
        self.repo.mkdir()
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.email", "t@example.invalid")
        self.git("config", "user.name", "t")
        self.slices: list[list[str]] = []
        self.budget = 99

        def fake_run(_path: str, log_opts: str, _timeout: float) -> list[dict]:
            if len(self.slices) >= self.budget:
                raise subprocess.TimeoutExpired("gitleaks", 1)
            commits = log_opts.split()[1:]
            self.slices.append(commits)
            blank = dict.fromkeys(scan._LEAK_FIELDS, "")
            return [blank | {"Commit": c} for c in commits]

        self.real_run = scan._run_gitleaks
        for name, value in (("_run_gitleaks", fake_run), ("GITLEAKS_COMMITS", 2)):
            self.enterContext(mock.patch.object(scan, name, value))

    def git(self, *args: str) -> str:
        cmd = ["git", "-C", str(self.repo), *args]
        done = subprocess.run(cmd, check=True, capture_output=True, text=True)
        return done.stdout.strip()

    def commit(self, n: int = 1) -> list[str]:
        made = []
        for _ in range(n):
            self.git("commit", "-q", "--allow-empty", "-m", "x")
            made.append(self.git("rev-parse", "HEAD"))
        return made

    def scan(self, version: str = "8.30.1", **kw) -> tuple[str, int]:
        """(error, number of leaks)"""
        self.slices.clear()
        t = scan.Target(name="demo", kind="repo", path=str(self.repo))
        leaks = scan.gitleaks(
            t, cache_dir=self.root / "cache", tool_version=version, **kw
        )
        return t.error, len(leaks)

    def test_only_new_commits_are_scanned(self) -> None:
        first = self.commit(5)
        self.assertEqual(self.scan(), ("", 5))
        self.assertEqual(self.slices, [first[:2], first[2:4], first[4:]])
        self.assertEqual(self.scan(), ("", 5))
        self.assertEqual(self.slices, [])
        new = self.commit()
        self.assertEqual(self.scan(), ("", 6))
        self.assertEqual(self.slices, [new])

    def test_a_scan_that_ran_out_of_time_continues(self) -> None:
        # Two branches and a merge, so that the saved point is more than one commit.
        self.commit(2)
        self.git("checkout", "-q", "-b", "side")
        self.commit(3)
        self.git("checkout", "-q", "main")
        self.git("commit", "-q", "--allow-empty", "-m", "other")
        self.commit(2)
        self.git("merge", "-q", "--no-ff", "-m", "m", "side")
        everything = sorted(self.git("rev-list", "--all").split())
        done: list[str] = []
        self.budget = 1
        for _ in range(3):
            self.assertIn("timed out", self.scan()[0])
            done += [c for part in self.slices for c in part]
        self.budget = 99
        self.assertEqual(self.scan(), ("", len(everything)))
        done += [c for part in self.slices for c in part]
        self.assertEqual(sorted(done), everything)

    def test_rewritten_history_version_change_and_force_rescan_full(self) -> None:
        self.commit(2)
        self.scan()
        self.git("commit", "-q", "--amend", "--allow-empty", "-m", "y")
        self.git("reflog", "expire", "--expire=now", "--all")
        self.git("gc", "-q", "--prune=now")
        for kw in ({}, {"version": "9.0.0"}, {"version": "9.0.0", "force_full": True}):
            with self.subTest(kw=kw):
                self.assertEqual(self.scan(**kw), ("", 2))
                self.assertEqual(len(self.slices[0]), 2)

    @unittest.skipUnless(shutil.which("gitleaks"), "gitleaks is not installed")
    def test_the_real_gitleaks_finds_a_token_and_reports_a_git_error(self) -> None:
        # Joined here, so that no scan of this repository finds a token.
        token = "ghp" + "_" + "aB3dE5fG7hJ9kL1mN2pQ4rS6tU8vW0xY1zA2"
        (self.repo / "a.txt").write_text(f"token = {token}\n")
        self.git("add", "-A")
        self.commit()
        with mock.patch.object(scan, "_run_gitleaks", self.real_run):
            self.assertEqual(self.scan(), ("", 1))
        # gitleaks exits with 0 here.
        self.assertIsNone(
            self.real_run(str(self.repo), "--no-walk=unsorted nothere", 60)
        )


class TestTargetedRepoScan(unittest.TestCase):
    def test_select_repos_matches_root_and_subproject(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            (root / "sjel/obsidian/feed").mkdir(parents=True)
            (root / "other").mkdir()
            repos = [
                scan.Target(name="sjel", kind="repo", path=str(root / "sjel")),
                scan.Target(name="other", kind="repo", path=str(root / "other")),
            ]
            picked = scan.select_repos(repos, [root / "sjel/obsidian/feed"])
            self.assertEqual([r.name for r in picked], ["sjel"])
            self.assertEqual(
                scan.select_repos(repos, [root / "other"])[0].name, "other"
            )

    def test_merge_replaces_only_scanned_repos(self) -> None:
        prev = {
            "targets": [
                {"name": "a", "kind": "repo"},
                {"name": "b", "kind": "repo"},
                {"name": "App", "kind": "app"},
            ],
            "findings": [
                {"target": "a", "vuln": "old"},
                {"target": "b", "vuln": "keep"},
            ],
            "secrets": [{"repo": "a"}, {"repo": "b"}, {"repo": "dotfiles"}],
            "supply_chain": [],
            "posture": [],
            "persistence": [],
        }
        curr = {
            "targets": [{"name": "a", "kind": "repo"}],
            "findings": [{"target": "a", "vuln": "new"}],
            "secrets": [],
            "supply_chain": [],
            "posture": [],
            "persistence": [],
        }
        merged = scan.merge_partial_snapshot(prev, curr, "repos", {"a"})
        self.assertEqual(
            sorted(t["name"] for t in merged["targets"]), ["App", "a", "b"]
        )
        self.assertEqual(sorted(f["vuln"] for f in merged["findings"]), ["keep", "new"])
        self.assertEqual(
            sorted(s["repo"] for s in merged["secrets"]), ["b", "dotfiles"]
        )


class TestUpdateAll(unittest.TestCase):
    OVERVIEW = {
        "projects": [
            {
                "name": "sjel",
                "path": "/dev/sjel",
                "updates": [
                    {
                        "package": "stdlib",
                        "current": "1.23",
                        "latest": "1.24",
                        "risk": "review",
                        "kind": "security",
                        "vuln": "GO-1",
                        "owner_path": "/dev/sjel/obsidian/feed",
                        "owner_package": "esbuild",
                        "auto_updatable": True,
                    },
                    {
                        "package": "golang.org/x/text",
                        "current": "0.38",
                        "latest": "0.39",
                        "risk": "review",
                        "kind": "security",
                        "owner_path": "/dev/sjel/obsidian/feed",
                        "owner_package": "esbuild",
                        "auto_updatable": True,
                    },
                    {
                        "package": "vite",
                        "current": "5",
                        "latest": "6",
                        "risk": "breaking",
                        "kind": "routine",
                        "owner_path": "/dev/sjel/web",
                        "owner_package": "vite",
                        "auto_updatable": True,
                    },
                ],
            },
            {
                "name": "sjel/obsidian/feed",
                "path": "/dev/sjel/obsidian/feed",
                "updates": [
                    {
                        "package": "zod",
                        "current": "3.1.0",
                        "latest": "3.1.1",
                        "risk": "safe",
                        "kind": "routine",
                        "owner_path": "/dev/sjel/obsidian/feed",
                        "owner_package": "zod",
                        "auto_updatable": True,
                    },
                    {
                        "package": "left-pad",
                        "current": "1",
                        "latest": "remove",
                        "risk": "breaking",
                        "kind": "security",
                        "auto_updatable": False,
                    },
                    {
                        "package": "noisy",
                        "current": "1",
                        "latest": "2",
                        "risk": "safe",
                        "snoozed": True,
                    },
                ],
            },
        ]
    }

    def test_plan_groups_by_owner_and_respects_risk(self) -> None:
        plan = remediate.plan_update_all(self.OVERVIEW, max_risk="review")
        self.assertEqual([j["path"] for j in plan["jobs"]], ["/dev/sjel/obsidian/feed"])
        self.assertEqual(plan["jobs"][0]["packages"], ["esbuild", "zod"])
        self.assertEqual(plan["snoozed"], 1)
        reasons = " ".join(s["reason"] for s in plan["skipped"])
        self.assertIn("above --max-risk", reasons)
        self.assertIn("manual", reasons)

        safe = remediate.plan_update_all(self.OVERVIEW, max_risk="safe")
        self.assertEqual(safe["jobs"][0]["packages"], ["zod"])
        everything = remediate.plan_update_all(self.OVERVIEW, max_risk="breaking")
        self.assertEqual(len(everything["jobs"]), 2)

    def test_embedded_fix_waits_for_upstream_or_raises_owner(self) -> None:
        orig = projects_overview.npm_latest_version
        try:
            with tempfile.TemporaryDirectory() as tmp:
                proj = Path(tmp)
                (proj / "package.json").write_text(
                    '{"devDependencies": {"typescript": "7.0.2"}}'
                )
                (proj / "node_modules/typescript").mkdir(parents=True)
                (proj / "node_modules/typescript/package.json").write_text(
                    '{"version": "7.0.2"}'
                )
                projects_overview.npm_latest_version = lambda p: "7.0.2"
                blocked = projects_overview.embedded_fix_route(
                    proj, "typescript", "golang.org/x/text", "0.39.0"
                )
                self.assertFalse(blocked["auto_updatable"])
                self.assertIn("waits for upstream", blocked["blocked_reason"])
                projects_overview.npm_latest_version = lambda p: "7.1.0"
                self.assertEqual(
                    projects_overview.embedded_fix_route(proj, "typescript", "x", "1")[
                        "owner_target"
                    ],
                    "7.1.0",
                )
                projects_overview.npm_latest_version = lambda p: (
                    None
                )  # offline: keep the in-range update
                self.assertEqual(
                    projects_overview.embedded_fix_route(proj, "typescript", "x", "1"),
                    {},
                )
        finally:
            projects_overview.npm_latest_version = orig

        overview = {
            "projects": [
                {
                    "name": "cal",
                    "path": "/dev/cal",
                    "updates": [
                        {
                            "package": "stdlib",
                            "current": "1.23.12",
                            "latest": "1.26.9",
                            "risk": "review",
                            "kind": "security",
                            "owner_path": "/dev/cal",
                            "owner_package": "esbuild",
                            "auto_updatable": True,
                            "owner_target": "0.28.2",
                        },
                        {
                            "package": "golang.org/x/text",
                            "current": "0.38.0",
                            "latest": "0.39.0",
                            "risk": "review",
                            "kind": "security",
                            "owner_path": "/dev/cal",
                            "owner_package": "typescript",
                            "auto_updatable": False,
                            "blocked_reason": "waits for upstream: typescript 7.0.2 is the latest release",
                        },
                    ],
                }
            ]
        }
        plan = remediate.plan_update_all(overview)
        self.assertEqual(plan["jobs"][0]["packages"], ["esbuild"])
        self.assertEqual(plan["jobs"][0]["targets"], {"esbuild": "0.28.2"})
        self.assertIn("waits for upstream", plan["skipped"][0]["reason"])
        text = remediate.remediate_update_all(overview=overview)["diff"]
        self.assertIn("update esbuild → 0.28.2", text)

    def _project(self, root: Path) -> Path:
        proj = root / "Developer" / "demo"
        proj.mkdir(parents=True)
        (proj / "package.json").write_text('{"name":"demo"}')
        (proj / "bun.lock").write_text("lock-v1\n")
        return proj

    def _patch(self, update_cmd: list[str], test_cmd: list[str]):
        orig = (
            remediate._plan_project_update_command,
            remediate.detect_smoke_test_command,
            remediate._reinstall,
        )
        remediate._plan_project_update_command = lambda *_: (
            update_cmd,
            "bun",
        )
        remediate.detect_smoke_test_command = lambda d, e: test_cmd
        remediate._reinstall = lambda d, e: None
        return orig

    def _unpatch(self, orig) -> None:
        (
            remediate._plan_project_update_command,
            remediate.detect_smoke_test_command,
            remediate._reinstall,
        ) = orig

    def test_failed_smoke_test_restores_lockfile(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj = self._project(root)
            orig = self._patch(
                ["/bin/sh", "-c", "echo lock-v2 > bun.lock"],
                ["/bin/sh", "-c", "grep -q v1 bun.lock"],
            )
            try:
                res = remediate.remediate_project_update(
                    str(proj),
                    run_tests=True,
                    apply=True,
                    dev_root=root / "Developer",
                    log_path=root / "log.jsonl",
                )
            finally:
                self._unpatch(orig)
            self.assertEqual(res["status"], "rolled_back")
            self.assertEqual((proj / "bun.lock").read_text(), "lock-v1\n")

    def test_project_check_cannot_change_the_candidate_under_test(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj = self._project(root)
            orig = self._patch(
                ["/bin/sh", "-c", "echo lock-v2 > bun.lock"],
                [
                    "/bin/sh",
                    "-c",
                    "if grep -q v2 bun.lock; then echo concurrent > bun.lock; fi",
                ],
            )
            try:
                with self.assertRaisesRegex(RuntimeError, "changed during"):
                    remediate.remediate_project_update(
                        str(proj),
                        run_tests=True,
                        apply=True,
                        dev_root=root / "Developer",
                        log_path=root / "log.jsonl",
                    )
            finally:
                self._unpatch(orig)
            self.assertEqual((proj / "bun.lock").read_text().strip(), "concurrent")

    def test_failed_update_restores_lockfile_and_noop_is_unchanged(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj = self._project(root)
            orig = self._patch(["/bin/sh", "-c", "echo broken > bun.lock; exit 3"], [])
            try:
                with self.assertRaises(RuntimeError):
                    remediate.remediate_project_update(
                        str(proj),
                        apply=True,
                        dev_root=root / "Developer",
                        log_path=root / "l",
                    )
                self.assertEqual((proj / "bun.lock").read_text(), "lock-v1\n")
                remediate._plan_project_update_command = lambda *_: (
                    ["true"],
                    "bun",
                )
                res = remediate.remediate_project_update(
                    str(proj),
                    apply=True,
                    dev_root=root / "Developer",
                    log_path=root / "l",
                )
            finally:
                self._unpatch(orig)
            self.assertEqual(res["status"], "unchanged")
            self.assertEqual(res["backups"], [])
            self.assertFalse((root / "l").exists())  # nothing changed, nothing logged

    def test_failing_tests_are_read_from_common_runners(self) -> None:
        out = "\n".join(
            [
                "FAILED tests/test_a.py::test_x - TypeError",
                "ERROR: test_y (pkg.TestY.test_y)",
                "test net::tls ... FAILED",
                "(fail) parser > reads dates [1.20ms]",
                "lib/a.ts(24,23): error TS18047: 'r.ph' is possibly 'null'.",
                "ok 3 passed",
            ]
        )
        self.assertEqual(
            remediate._failing_tests(out),
            {
                "tests/test_a.py::test_x",
                "test_y (pkg.TestY.test_y)",
                "net::tls",
                "parser > reads dates",
                "lib/a.ts(24,23): error TS18047: 'r.ph' is possibly 'null'.",
            },
        )

    def test_only_a_run_that_failed_on_time_limits_runs_again(self) -> None:
        bun = "(fail) {0} [51.04ms]\n  ^ this test timed out after 50ms.\n"
        vitest = (
            "   × {0} 54ms\n FAIL  a.test.ts > {0}\n"
            "TestTimeoutError: Test timed out in 50ms.\n"
        )
        broken = "(fail) other [0.21ms]\n"
        for first, second, runs, passed in (
            (bun.format("slow"), "", 2, True),
            (vitest.format("slow"), "", 2, True),
            (bun.format("a") + bun.format("b"), "", 2, True),
            (bun.format("slow"), bun.format("slow"), 2, False),
            (bun.format("slow"), broken, 2, False),
            (broken, "", 1, False),
            (bun.format("slow") + broken, "", 1, False),
            (broken + bun.format("slow"), "", 1, False),
            (bun.format("slow") + " 1 fail\n 1 error\n", "", 1, False),
            ("no readable name", "", 1, False),
        ):
            with self.subTest(first=first), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                (root / "out1").write_text(first)
                (root / "out2").write_text(second)
                # The output of run N is in the file outN. An empty one passes.
                script = "echo >> runs; f=out$(grep -c '' runs); cat $f; ! test -s $f"
                got, output, _ = remediate._run_smoke_test(["sh", "-c", script], root)
                count = len((root / "runs").read_text().splitlines())
                self.assertEqual((count, got), (runs, passed))
                self.assertEqual("Second run." in output, runs == 2)

    @unittest.skipUnless(shutil.which("bun"), "bun is not installed")
    def test_the_time_limit_of_the_real_bun_is_read(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            # Too slow in the first run only.
            (Path(tmp) / "a.test.ts").write_text(
                'import { test } from "bun:test";\n'
                'import { existsSync, writeFileSync } from "node:fs";\n'
                'test("slow", async () => {\n'
                '  if (existsSync("seen")) return;\n'
                '  writeFileSync("seen", "");\n'
                "  await Bun.sleep(5000);\n"
                "}, 200);\n"
            )
            passed, output, _ = remediate._run_smoke_test(["bun", "test"], Path(tmp))
            self.assertTrue(passed, output)
            self.assertIn("Second run.", output)

    def test_red_suite_keeps_update_without_new_failures_and_restores_with_one(
        self,
    ) -> None:
        for after, expect in (
            ("FAILED t::old", "updated"),
            ("FAILED t::old\nFAILED t::new", "rolled_back"),
        ):
            with tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                proj = self._project(root)
                (proj / "after.txt").write_text(after + "\n")
                test = [
                    "/bin/sh",
                    "-c",
                    "if grep -q v2 bun.lock; then cat after.txt; else echo 'FAILED t::old'; fi; exit 1",
                ]
                orig = self._patch(["/bin/sh", "-c", "echo lock-v2 > bun.lock"], test)
                # bun cannot read the invented lockfile, so the reinstall is not part of this test.
                try:
                    with mock.patch.object(remediate, "_reinstall", return_value=True):
                        res = remediate.remediate_project_update(
                            str(proj),
                            packages=["zod"],
                            run_tests=True,
                            apply=True,
                            dev_root=root / "Developer",
                            log_path=root / "l",
                        )
                finally:
                    self._unpatch(orig)
                self.assertEqual(res["status"], expect, res["summary"])
                self.assertEqual(res["known_failures"], 1)

    def test_bun_and_cargo_updates_in_one_folder_get_one_job_each(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "package.json").write_text("{}")
            (root / "bun.lock").write_text("")
            (root / "Cargo.toml").write_text("[package]\nname = 'x'\n")

            def update(package: str, **extra: str) -> dict:
                base = {"package": package, "current": "1.0.0", "latest": "1.0.1"}
                base |= {"risk": "safe", "kind": "routine", "auto_updatable": True}
                return base | extra

            overview = {
                "projects": [
                    {
                        "name": "shallot",
                        "path": str(root),
                        "policy": "auto",
                        "updates": [
                            update("svelte", ecosystem="bun"),
                            update("serde", ecosystem="cargo"),
                            update("ws", kind="security", location="bun.lock"),
                            update("rustls", kind="security", location="Cargo.lock"),
                        ],
                    }
                ]
            }
            jobs = remediate.plan_update_all(overview, max_risk="review")["jobs"]
            by_manager = {j["ecosystem"]: sorted(j["packages"]) for j in jobs}
            self.assertEqual(
                by_manager, {"": ["svelte", "ws"], "cargo": ["rustls", "serde"]}
            )
            cmd, label = remediate._plan_project_update_command(
                root, [], ["serde"], "cargo"
            )
            self.assertEqual(
                (Path(cmd[0]).name, cmd[1:], label),
                ("cargo", ["update", "-p", "serde"], "cargo"),
            )
            self.assertEqual(
                remediate._plan_project_update_command(root, [], ["svelte"])[1], "bun"
            )

    def test_cargo_job_names_each_locked_version_of_a_duplicate_crate(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "Cargo.toml").write_text("[package]\nname = 'x'\n")

            def update(current: str) -> dict:
                return {
                    "package": "jni",
                    "current": current,
                    "latest": "0.22.5",
                    "ecosystem": "cargo",
                    "risk": "safe",
                    "kind": "routine",
                    "auto_updatable": True,
                }

            overview = {
                "projects": [
                    {
                        "name": "shallot",
                        "path": str(root),
                        "policy": "auto",
                        "updates": [update("0.21.1"), update("0.22.4")],
                    }
                ]
            }
            (job,) = remediate.plan_update_all(overview, max_risk="review")["jobs"]
            self.assertEqual(job["versions"], {"jni": ["0.21.1", "0.22.4"]})
            cmd, _ = remediate._plan_project_update_command(
                root, [], job["packages"], job["ecosystem"], job["versions"]
            )
            self.assertEqual(
                cmd[1:], ["update", "-p", "jni@0.21.1", "-p", "jni@0.22.4"]
            )

    def test_update_all_applies_each_job_and_continues_after_failure(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            calls: list[str] = []

            def fake_update(
                path,
                *,
                packages,
                run_tests,
                apply,
                log_path,
                targets=None,
                on_step=None,
                ecosystem="",
                versions=None,
            ):
                calls.append(path)
                on_step("testing")
                if "web" in path:
                    raise RuntimeError("boom")
                return {"status": "updated", "summary": f"Updated {path}"}

            orig = remediate.remediate_project_update
            remediate.remediate_project_update = fake_update
            try:
                res = remediate.remediate_update_all(
                    max_risk="breaking",
                    apply=True,
                    overview=self.OVERVIEW,
                    log_path=root / "l",
                    progress_path=root / "progress.json",
                    durations_path=root / "durations.json",
                )
            finally:
                remediate.remediate_project_update = orig
            self.assertEqual(len(calls), 2)
            progress = json.loads((root / "progress.json").read_text())
            self.assertIn("finished", progress)
            self.assertEqual(
                [j["status"] for j in progress["jobs"]], ["updated", "failed"]
            )
            self.assertEqual(
                sorted(json.loads((root / "durations.json").read_text())), sorted(calls)
            )
            self.assertEqual(res["changed_paths"], ["/dev/sjel/obsidian/feed"])
            self.assertIn("1 failed", res["summary"])
            self.assertIn("✗", remediate.render_update_all_text(res))


def _git_repo(path: Path) -> None:
    path.mkdir(parents=True, exist_ok=True)
    for args in (
        ["init", "-q", "-b", "main"],
        ["config", "user.email", "t@example.com"],
        ["config", "user.name", "T"],
    ):
        subprocess.run(["git", "-C", str(path), *args], check=True)


def _commit_all(path: Path, msg: str) -> None:
    subprocess.run(["git", "-C", str(path), "add", "-A"], check=True)
    subprocess.run(["git", "-C", str(path), "commit", "-qm", msg], check=True)


class TestAutopilot(unittest.TestCase):
    def test_policy_defaults_and_overrides(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp, "policy.json")
            cfg.write_text(
                json.dumps(
                    {
                        "groups": {"Personal & Home": "watch"},
                        "projects": {"clients/Mine": "auto", "x": "bogus"},
                    }
                )
            )
            pol = projects_overview.load_update_policy(cfg)
            self.assertEqual(
                projects_overview.policy_for("sjel/cv", "Sjel & Tools", pol), "auto"
            )
            self.assertEqual(
                projects_overview.policy_for("clients/Acme", "Clients", pol), "auto"
            )
            self.assertEqual(
                projects_overview.policy_for("forks/x", "Forks", pol), "auto"
            )
            self.assertEqual(
                projects_overview.policy_for("other/x", "Other", pol), "watch"
            )
            self.assertEqual(
                projects_overview.policy_for("home", "Personal & Home", pol), "watch"
            )
            self.assertEqual(
                projects_overview.policy_for("odd", "Unknown", pol), "watch"
            )

    def test_guest_repos_commit_only_on_the_guest_branch(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:

            def repo(name: str, origin: str) -> Path:
                r = Path(tmp, name)
                r.mkdir()
                subprocess.run(["git", "init", "-q", "-b", "main", str(r)], check=True)
                subprocess.run(
                    ["git", "-C", str(r), "remote", "add", "origin", origin], check=True
                )
                return r

            mine = repo("mine", "https://github.com/me/mine.git")
            theirs = repo("theirs", "git@github.com:Acme/app.git")
            local = Path(tmp, "local")
            local.mkdir()
            with mock.patch.object(
                projects_overview, "own_github_owner", return_value="me"
            ):
                branch = projects_overview.commit_branch_for
                self.assertEqual(branch("Personal & Home", mine), "")
                self.assertEqual(branch("Forks", mine), "")
                self.assertEqual(branch("Collaboration", mine), "sjel-updates")
                self.assertEqual(branch("Clients", local), "sjel-updates")
                # Filed in the wrong folder: another owner's origin still gets the guest branch.
                self.assertEqual(branch("Personal & Home", theirs), "sjel-updates")
                self.assertEqual(branch("Personal & Home", local), "")

    def test_guest_checkout_commits_on_its_own_worktree_of_the_branch(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp, "app")

            def git(*a: str, cwd: Path = repo) -> str:
                return subprocess.run(
                    [
                        "git",
                        "-C",
                        str(cwd),
                        "-c",
                        "user.name=t",
                        "-c",
                        "user.email=t@t",
                        *a,
                    ],
                    check=True,
                    capture_output=True,
                    text=True,
                ).stdout.strip()

            subprocess.run(["git", "init", "-q", "-b", "team", str(repo)], check=True)
            git("commit", "-q", "--allow-empty", "-m", "start")
            wts = Path(tmp, "worktrees")

            work, ev = autopilot.guest_checkout(
                repo, "sjel-updates", "collab/app", "auto", worktrees=wts
            )
            self.assertIsNone(ev)
            self.assertNotEqual(work, repo)
            self.assertEqual(git("branch", "--show-current", cwd=work), "sjel-updates")
            self.assertEqual(
                git("branch", "--show-current"), "team"
            )  # your checkout is untouched
            git("commit", "-q", "--allow-empty", "-m", "deps", cwd=work)
            autopilot.release_guest_checkout(repo, work)
            self.assertEqual(
                git("branch", "--show-current", cwd=work), ""
            )  # detached between runs

            # You can check out the branch yourself; then the autopilot uses your checkout.
            git("checkout", "-q", "sjel-updates")
            self.assertEqual(
                autopilot.guest_checkout(
                    repo, "sjel-updates", "collab/app", "auto", worktrees=wts
                ),
                (repo, None),
            )
            git("checkout", "-q", "team")

            # After you merge sjel-updates, the next run moves the branch up to your HEAD.
            git("merge", "-q", "--no-edit", "sjel-updates")
            git("commit", "-q", "--allow-empty", "-m", "more team work")
            work, _ = autopilot.guest_checkout(
                repo, "sjel-updates", "collab/app", "auto", worktrees=wts
            )
            self.assertEqual(
                git("rev-parse", "HEAD", cwd=work), git("rev-parse", "HEAD")
            )
            autopilot.release_guest_checkout(repo, work)
            self.assertEqual(
                autopilot.guest_checkout(repo, "", "x", "auto", worktrees=wts),
                (repo, None),
            )

    def test_run_auto_runs_guest_jobs_in_the_worktree(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            r = Path(tmp, "app")
            (r / "web").mkdir(parents=True)
            subprocess.run(["git", "init", "-q", "-b", "team", str(r)], check=True)
            subprocess.run(
                [
                    "git",
                    "-C",
                    str(r),
                    "-c",
                    "user.name=t",
                    "-c",
                    "user.email=t@t",
                    "commit",
                    "-q",
                    "--allow-empty",
                    "-m",
                    "start",
                ],
                check=True,
            )
            path = str(r / "web")
            overview = {
                "projects": [
                    {
                        "name": "collab/app/web",
                        "path": path,
                        "policy": "auto",
                        "group": "Collaboration",
                        "commit_branch": "sjel-updates",
                        "updates": [],
                    }
                ]
            }
            plan = {
                "jobs": [
                    {
                        "path": path,
                        "packages": ["x"],
                        "targets": [],
                        "updates": [],
                        "fixes": [],
                    }
                ]
            }
            seen = []
            with (
                mock.patch.object(autopilot, "plan_update_all", return_value=plan),
                mock.patch.object(autopilot, "GUEST_WORKTREE_DIR", Path(tmp, "wts")),
                mock.patch.object(
                    autopilot,
                    "_run_auto_job",
                    side_effect=lambda job, repo, name, branch, *a: seen.append(
                        (job["path"], branch)
                    ),
                ),
            ):
                autopilot.run_auto(overview, apply=True)
            job_path, branch = seen[0]
            self.assertIn(Path(tmp, "wts").resolve(), Path(job_path).resolve().parents)
            self.assertEqual(Path(job_path).name, "web")
            self.assertEqual(branch, "sjel-updates")

    def test_guest_worktree_jobs_pass_the_remediate_path_check(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            wts = Path(tmp, "wts")
            wt = wts / "collab-app"
            wt.mkdir(parents=True)
            subprocess.run(["git", "init", "-q", str(wt)], check=True)
            (wt / "package.json").write_text('{"scripts": {"test": "true"}}')
            subprocess.run(["git", "-C", str(wt), "add", "-A"], check=True)
            subprocess.run(
                ["git", "-C", str(wt), "-c", "user.name=t", "-c", "user.email=t@t"]
                + ["commit", "-q", "-m", "start"],
                check=True,
            )
            seen = []

            def update(path, **kw):
                root = kw["dev_root"] or Path.home() / "Developer"
                seen.append(
                    remediate._is_allowlisted_project_dir(
                        Path(path).resolve(), Path(root).resolve()
                    )
                )
                raise RuntimeError("stop after the path check")

            job = {"path": str(wt), "packages": ["x"], "targets": {}, "fixes": []}
            with (
                mock.patch.object(autopilot, "GUEST_WORKTREE_DIR", wts),
                mock.patch.object(autopilot, "remediate_project_update", update),
            ):
                autopilot._run_auto_job(
                    job,
                    wt,
                    "collab/app",
                    "sjel-updates",
                    wt,
                    True,
                    Path(tmp, "log"),
                    [],
                    [],
                )
            self.assertEqual(seen, [True])

    def test_branch_commits_are_not_verified_by_scanning_the_main_checkout(
        self,
    ) -> None:
        commits = [
            {
                "repo": "/wt",
                "commit": "abc",
                "name": "collab/app",
                "branch": "sjel-updates",
                "fixes": [{"vuln": "GHSA-1", "package": "x"}],
            }
        ]
        with mock.patch.object(autopilot, "_rescan_main") as rescan:
            events = autopilot.rescan_fixes([], commits, Path("/nonexistent"))
        rescan.assert_not_called()
        self.assertEqual(events[0]["key"], "verify-branch:abc:GHSA-1")

    def test_update_all_skips_non_auto_projects_unless_named(self) -> None:
        overview = {
            "projects": [
                {
                    "name": "clients/Acme",
                    "path": "/d/acme",
                    "policy": "watch",
                    "updates": [
                        {"package": "a", "risk": "safe", "auto_updatable": True}
                    ],
                },
            ]
        }
        self.assertEqual(remediate.plan_update_all(overview)["jobs"], [])
        self.assertEqual(
            len(remediate.plan_update_all(overview, respect_policy=False)["jobs"]), 1
        )

    def test_scan_failure_names_the_scanner_error(self) -> None:
        orig = autopilot._run
        autopilot._run = lambda cmd, **_: subprocess.CompletedProcess(
            cmd, 1, "", "Traceback…\nERROR: grype is not installed.\n"
        )
        try:
            with self.assertRaisesRegex(
                RuntimeError, "status 1: ERROR: grype is not installed"
            ):
                autopilot.run_scan(["scan.py"], timeout=1)
        finally:
            autopilot._run = orig

    def test_progress_reports_each_step_and_leaves_no_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "progress.json"
            progress = autopilot.Progress(path, ["scan", "overview"], 300)
            progress.step("overview")
            shown = json.loads(path.read_text())
            self.assertEqual(
                (shown["index"], shown["total"], shown["expected_seconds"]), (2, 2, 300)
            )
            self.assertEqual(shown["label"], autopilot.STAGE_LABELS["overview"])
            progress.step("rescan")  # Only runs after a commit, so the total grows.
            self.assertEqual(json.loads(path.read_text())["total"], 3)
            progress.finish()
            self.assertFalse(path.exists())
            autopilot.Progress(None, ["scan"], None).step(
                "scan"
            )  # A dry run publishes nothing.
            self.assertEqual(list(Path(tmp).iterdir()), [])

    def test_progress_sums_seconds_per_stage(self) -> None:
        clock = iter([0.0, 4.0, 10.0, 11.0, 20.0])
        progress = autopilot.Progress(None, ["scan", "auto"], None)
        with mock.patch.object(autopilot.time, "monotonic", lambda: next(clock)):
            progress.step("scan")  # 0
            progress.step("auto")  # 4: scan took 4 s
            progress.step("scan")  # 10: auto took 6 s
            progress.step("auto")  # 11: scan again, 1 s
            progress.elapsed()  # 20: auto again, 9 s
        self.assertEqual(progress.stage_seconds, {"scan": 5, "auto": 15})

    def test_events_are_reported_once_and_expire(self) -> None:
        state: dict = {}
        e = autopilot.event("k1", "watch", "action", "t")
        self.assertEqual(
            len(autopilot.merge_events(state, [e], "2026-12-01T09:00:00")), 1
        )
        self.assertEqual(autopilot.merge_events(state, [e], "2026-12-02T09:00:00"), [])
        autopilot.merge_events(state, [], "2027-02-01T09:00:00")
        self.assertEqual(state["events"], [])
        self.assertEqual(
            len(autopilot.merge_events(state, [e], "2027-02-01T09:00:00")), 1
        )

    def test_auto_state_events_leave_when_resolved(self) -> None:
        state: dict = {}
        waits = autopilot.event(
            "auto-manual:x", "auto", "action", "x needs a manual fix"
        )
        commit = autopilot.event("auto-commit:abc", "auto", "info", "x: updated")
        autopilot.merge_events(state, [waits, commit], "2026-12-01T09:00:00")
        autopilot.merge_events(
            state, [], "2026-12-02T09:00:00", expire_auto=False
        )  # auto step failed
        self.assertEqual(len(state["events"]), 2)
        autopilot.merge_events(state, [], "2026-12-03T09:00:00")
        self.assertEqual([e["key"] for e in state["events"]], ["auto-commit:abc"])
        self.assertEqual(
            len(autopilot.merge_events(state, [waits], "2026-12-04T09:00:00")), 1
        )  # reappears

    def test_safe_brew_rule(self) -> None:
        outdated = {
            "formulae": [
                {
                    "name": "jq",
                    "installed_versions": ["1.7.0"],
                    "current_version": "1.7.1",
                    "pinned": False,
                },
                {
                    "name": "openssl@3",
                    "installed_versions": ["3.4.0"],
                    "current_version": "3.4.1",
                    "pinned": False,
                },
                {
                    "name": "node",
                    "installed_versions": ["25.1.0"],
                    "current_version": "26.0.0",
                    "pinned": False,
                },
                {
                    "name": "held",
                    "installed_versions": ["1.0"],
                    "current_version": "1.1",
                    "pinned": True,
                },
            ]
        }
        installed = {"formulae": [{"name": "curl", "dependencies": ["openssl@3"]}]}
        safe, manual = autopilot.safe_brew_formulae(outdated, installed, [])
        self.assertEqual(safe, ["jq"])
        self.assertEqual(len(manual), 2)
        plan = autopilot.classify_brew_formulae(outdated, installed)
        self.assertEqual(plan["openssl@3"]["risk"], "review")
        self.assertIn("curl", plan["openssl@3"]["reasons"][0])
        self.assertEqual(plan["node"]["risk"], "breaking")
        odd = {
            "formulae": [
                {
                    "name": "x",
                    "installed_versions": ["HEAD-abc"],
                    "current_version": "HEAD-def",
                }
            ]
        }
        self.assertEqual(
            autopilot.classify_brew_formulae(odd, {})["x"]["risk"], "review"
        )

    def test_an_interrupted_eol_download_leaves_no_damaged_cache(self) -> None:
        real = Path.write_text

        def interrupted(path: Path, text: str, **options: Any) -> int:
            real(path, text[:5], **options)
            raise OSError("No space left on device")

        answer = b'{"result": {"releases": [{"name": "20"}]}}'
        with (
            tempfile.TemporaryDirectory() as tmp,
            mock.patch.object(autopilot, "EOL_CACHE", Path(tmp)),
            mock.patch.object(
                autopilot.urllib.request,
                "urlopen",
                side_effect=lambda *_, **__: io.BytesIO(answer),
            ),
        ):
            with mock.patch.object(Path, "write_text", interrupted):
                autopilot.eol_releases("nodejs", offline=False)
            self.assertEqual(
                autopilot.eol_releases("nodejs", offline=False), [{"name": "20"}]
            )

    def test_toolchain_pins_and_eol(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            (d / ".nvmrc").write_text("v20.11.0\n")
            (d / "pyproject.toml").write_text('requires-python = ">=3.9"\n')
            (d / "go.mod").write_text("module x\n\ngo 1.22\n")
            pins = {t: c for t, c, _ in autopilot.pinned_toolchains(d)}
            self.assertEqual(pins, {"node": "20", "python": "3.9", "go": "1.22"})
        releases = [
            {"name": "20", "eolFrom": "2026-04-30"},
            {"name": "26", "eolFrom": "2027-01-15"},
            {"name": "24", "eolFrom": "2028-04-30"},
        ]
        today = dt.date(2026, 12, 12)
        self.assertEqual(autopilot.eol_status(releases, "20", today)[0], "action")
        self.assertEqual(autopilot.eol_status(releases, "26", today)[0], "info")
        self.assertIsNone(autopilot.eol_status(releases, "24", today))

    def test_auto_commits_only_lockfiles_and_waits_on_dirty_lockfile(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp).resolve() / "proj"
            _git_repo(repo)
            (repo / "package.json").write_text('{"scripts":{"test":"true"}}')
            (repo / "bun.lock").write_text("v1")
            (repo / "notes.txt").write_text("a")
            _commit_all(repo, "init")
            (repo / "notes.txt").write_text("my unrelated work in progress")
            backup = Path(tmp) / "bun.lock.bak"

            def fake_update(
                path, *, packages, run_tests, apply, log_path, targets=None, **_
            ):
                backup.write_text((repo / "bun.lock").read_text())
                (repo / "notes.txt").write_text("concurrent edit")
                (repo / "bun.lock").write_text("v2")
                copies = [{"original": str(repo / "bun.lock"), "backup": str(backup)}]
                return {
                    "status": "updated",
                    "path": path,
                    "backups": copies,
                    "test_passed": True,
                    "checked_files": remediate.dependency_hashes(copies),
                    "smoke_test_command": "bun run test",
                }

            overview = {
                "projects": [
                    {
                        "name": "proj",
                        "path": str(repo),
                        "policy": "auto",
                        "updates": [
                            {
                                "package": "zod",
                                "risk": "safe",
                                "kind": "security",
                                "vuln": "GHSA-1",
                                "owner_path": str(repo),
                                "owner_package": "zod",
                                "auto_updatable": True,
                            }
                        ],
                    }
                ]
            }
            orig = autopilot.remediate_project_update
            autopilot.remediate_project_update = fake_update
            # The checkout became dirty after run_auto chose it: the job itself must still wait.
            # test_update_flow.py covers a checkout that is dirty from the start.
            late_edit = mock.patch.object(autopilot, "_is_dirty", return_value=False)
            try:
                with late_edit:
                    events, commits = autopilot.run_auto(overview, apply=True)
                self.assertFalse(commits)
                self.assertTrue(events[0]["key"].startswith("auto-dirty:"))
                self.assertEqual(
                    (repo / "notes.txt").read_text(), "my unrelated work in progress"
                )
                (repo / "notes.txt").write_text("a")
                events, commits = autopilot.run_auto(overview, apply=True)
                self.assertEqual([c["repo"] for c in commits], [str(repo)])
                self.assertEqual(commits[0]["fixes"][0]["vuln"], "GHSA-1")
                self.assertTrue(events[0]["key"].startswith("auto-commit:"))
                self.assertEqual(events[0]["commit"], commits[0]["commit"])
                files = subprocess.run(
                    [
                        "git",
                        "-C",
                        str(repo),
                        "show",
                        "--name-only",
                        "--format=%s",
                        "HEAD",
                    ],
                    capture_output=True,
                    text=True,
                ).stdout.split()
                self.assertIn("bun.lock", files)
                self.assertNotIn(
                    "notes.txt", files
                )  # work in progress stays uncommitted
                self.assertEqual((repo / "notes.txt").read_text(), "concurrent edit")
                with self.assertRaisesRegex(ValueError, "clean checkout"):
                    autopilot.undo_commit(repo, commits[0]["commit"])
                (repo / "notes.txt").write_text("a")
                autopilot.remediate_project_update = lambda path, **kw: {
                    "status": "unchanged",
                    "path": path,
                    "backups": [],
                }
                repeat, repeated_commits = autopilot.run_auto(overview, apply=True)
                self.assertFalse(repeated_commits)
                self.assertFalse(
                    any(e["key"].startswith("auto-commit:") for e in repeat)
                )
                overview["projects"][0]["updates"][0]["latest"] = "3.1.0"
                orig_pin = autopilot.remediate_security_pin

                def refuse(*a, **kw):
                    raise ValueError(
                        "zod 2.0.0 → 3.1.0 changes the release line (breaking)"
                    )

                autopilot.remediate_security_pin = refuse
                try:
                    events, _ = autopilot.run_auto(overview, apply=True)
                finally:
                    autopilot.remediate_security_pin = orig_pin
                self.assertEqual(
                    events[0]["key"],
                    "auto-manual:"
                    + str(repo).replace(str(Path.home()) + "/Developer/", "")
                    + ":zod:3.1.0",
                )
                self.assertEqual(
                    events[0]["severity"], "action"
                )  # a fix it cannot force: tell me
                autopilot.remediate_project_update = fake_update
                (repo / "bun.lock").write_text("hand edit")
                with late_edit:
                    events, commits = autopilot.run_auto(overview, apply=True)
                self.assertEqual(commits, [])
                self.assertTrue(events[0]["key"].startswith("auto-dirty:"))
            finally:
                autopilot.remediate_project_update = orig

    def test_fork_upstream_reports_new_commits(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            up = Path(tmp).resolve() / "up"
            _git_repo(up)
            (up / "a.txt").write_text("1")
            _commit_all(up, "one")
            fork = Path(tmp).resolve() / "fork"
            subprocess.run(
                ["git", "clone", "-q", "-o", "upstream", str(up), str(fork)], check=True
            )
            (up / "package.json").write_text("{}")
            _commit_all(up, "two")
            overview = {
                "projects": [
                    {"name": "forks/x", "path": str(fork), "policy": "upstream"}
                ]
            }
            events = autopilot.run_upstream(overview, offline=False)
            self.assertEqual(len(events), 1)
            self.assertIn("1 new upstream commit", events[0]["title"])
            self.assertEqual(events[0]["severity"], "action")


class TestSecurityPin(unittest.TestCase):
    def _proj(self, root: Path, manifest: str) -> Path:
        proj = root / "Developer" / "app"
        proj.mkdir(parents=True)
        (proj / "package.json").write_text(manifest)
        (proj / "bun.lock").write_text("lock\n")
        return proj

    def test_direct_dependency_keeps_pin_style_and_refuses_line_change(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = self._proj(
                Path(tmp),
                '{\n\t"dependencies": {"vite": "8.4.1", "ws": "^8.21.0", "esbuild": "^0.25.0"}\n}\n',
            )
            self.assertEqual(
                remediate.plan_security_pin(proj, "vite", "8.4.2")["to"], "8.4.2"
            )
            self.assertEqual(
                remediate.plan_security_pin(proj, "ws", "8.23.0")["to"], "^8.23.0"
            )
            self.assertEqual(
                remediate.plan_security_pin(proj, "ws", "8.20.0")["strategy"],
                "satisfied",
            )
            with self.assertRaises(ValueError):
                remediate.plan_security_pin(
                    proj, "esbuild", "0.28.0"
                )  # 0.x minor = new line
            with self.assertRaises(ValueError):
                remediate.plan_security_pin(proj, "ws", "9.0.0")

    def test_transitive_dependency_uses_override_only_on_one_line(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = self._proj(Path(tmp), '{\n  "dependencies": {"wrangler": "^4"}\n}\n')
            nested = proj / "node_modules/miniflare/node_modules/ws"
            nested.mkdir(parents=True)
            (nested / "package.json").write_text('{"version": "8.21.0"}')
            plan = remediate.plan_security_pin(proj, "ws", "8.23.0")
            self.assertEqual(plan["strategy"], "override")
            other = proj / "node_modules/ws"
            other.mkdir(parents=True)
            (other / "package.json").write_text('{"version": "7.5.9"}')
            with self.assertRaises(ValueError):
                remediate.plan_security_pin(proj, "ws", "8.23.0")

    def test_apply_edits_manifest_with_rollback_on_failure(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj = self._proj(root, '{\n  "dependencies": {"vite": "8.4.1"}\n}\n')
            calls = []
            orig = (remediate.subprocess.run, remediate._reinstall)

            def fake_run(cmd, **kw):
                calls.append(cmd)
                return subprocess.CompletedProcess(
                    cmd, 1 if "fail" in str(proj) else 0, "", ""
                )

            remediate.subprocess.run = fake_run
            remediate._reinstall = lambda d, e: None
            try:
                r = remediate.remediate_security_pin(
                    str(proj),
                    package="vite",
                    fix="8.4.2",
                    run_tests=False,
                    apply=True,
                    dev_root=root / "Developer",
                    log_path=root / "l",
                )
                self.assertEqual(r["status"], "updated")
                self.assertIn('"vite": "8.4.2"', (proj / "package.json").read_text())
                self.assertEqual(calls[-1][1:], ["install"])
                data = json.loads((proj / "package.json").read_text())
                data["overrides"] = {}
                remediate._write_json_like(
                    proj / "package.json", data, (proj / "package.json").read_text()
                )
                self.assertIn(
                    '\n  "overrides"', (proj / "package.json").read_text()
                )  # keeps 2-space indent
            finally:
                remediate.subprocess.run, remediate._reinstall = orig

    def test_raise_npm_specs_keeps_style_and_never_lowers(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = self._proj(
                Path(tmp),
                '{\n  "devDependencies": {"esbuild": "^0.25.12", "obsidian": "1.14.4", "x": ">=1 <2", "y": "~2.0.5"}\n}\n',
            )
            raised = remediate._raise_npm_specs(
                proj / "package.json",
                {"esbuild": "0.28.2", "obsidian": "1.16.0", "x": "1.5.0", "y": "2.0.1"},
            )
            self.assertEqual(
                raised, ["esbuild ^0.25.12 → ^0.28.2", "obsidian 1.14.4 → 1.16.0"]
            )
            text = (proj / "package.json").read_text()
            self.assertIn('"esbuild": "^0.28.2"', text)
            self.assertIn('"obsidian": "1.16.0"', text)
            self.assertIn('"x": ">=1 <2"', text)
            self.assertIn('"y": "~2.0.5"', text)

    def test_cargo_precise_uses_locked_version_on_same_line(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = Path(tmp) / "c"
            proj.mkdir()
            (proj / "Cargo.lock").write_text(
                '[[package]]\nname = "rustls"\nversion = "0.23.1"\n'
            )
            plan = remediate.plan_security_pin(proj, "rustls", "0.23.5")
            self.assertEqual(
                (plan["strategy"], plan["from"]), ("cargo-precise", "0.23.1")
            )
            self.assertEqual(
                remediate.plan_security_pin(proj, "rustls", "0.23.0")["strategy"],
                "satisfied",
            )


class TestAutopilotScheduling(unittest.TestCase):
    def test_should_run_now(self) -> None:
        at = dt.datetime(2026, 12, 13, 10, 0)
        self.assertEqual(autopilot.should_run_now({}, at, (True, 100)), "")
        self.assertIn(
            "before", autopilot.should_run_now({}, at.replace(hour=7), (True, 100))
        )
        self.assertIn(
            "last run",
            autopilot.should_run_now(
                {"last_run": "2026-12-13T09:30:00"}, at, (True, 100)
            ),
        )
        self.assertEqual(
            autopilot.should_run_now(
                {"last_run": "2026-12-12T09:30:00"}, at, (True, 100)
            ),
            "",
        )
        self.assertIn("battery", autopilot.should_run_now({}, at, (False, 30)))
        self.assertEqual(autopilot.should_run_now({}, at, (False, 80)), "")

    def test_cooldown_holds_young_and_unknown_cargo_releases(self) -> None:
        now = dt.datetime(2026, 12, 12, tzinfo=dt.timezone.utc)
        times = {"serde": "2026-12-11T12:00:00Z", "log": "2026-11-01T00:00:00Z"}
        orig = autopilot.release_time
        autopilot.release_time = lambda eco, pkg, ver, offline: times.get(pkg)
        try:
            ov = {
                "projects": [
                    {
                        "name": "cv",
                        "policy": "auto",
                        "updates": [
                            {
                                "package": "serde",
                                "latest": "1.0.230",
                                "ecosystem": "cargo",
                                "kind": "routine",
                            },
                            {
                                "package": "log",
                                "latest": "0.4.30",
                                "ecosystem": "cargo",
                                "kind": "routine",
                            },
                            {
                                "package": "mystery",
                                "latest": "1.0.0",
                                "ecosystem": "cargo",
                                "kind": "routine",
                            },
                            {
                                "package": "rustls",
                                "latest": "0.23.5",
                                "ecosystem": "cargo",
                                "kind": "security",
                            },
                            {
                                "package": "zod",
                                "latest": "4.0.0",
                                "ecosystem": "bun",
                                "kind": "routine",
                            },
                        ],
                    }
                ]
            }
            events = autopilot.apply_cooldown(ov, offline=False, now=now)
        finally:
            autopilot.release_time = orig
        held = {u["package"] for u in ov["projects"][0]["updates"] if u.get("snoozed")}
        self.assertEqual(held, {"serde", "mystery"})
        self.assertEqual(len(events), 1)
        self.assertEqual(
            autopilot._go_escape("github.com/BurntSushi/toml"),
            "github.com/!burnt!sushi/toml",
        )

    def test_verify_fixes_reports_open_and_fixed(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            csvp = Path(tmp, "findings.csv")
            csvp.write_text("target,package,vuln\nsjel,ws,CVE-1\n")
            commits = [
                {
                    "repo": str(Path.home() / "Developer/sjel"),
                    "commit": "abc",
                    "name": "sjel/gatherings",
                    "fixes": [
                        {"package": "ws", "vuln": "CVE-1"},
                        {"package": "undici", "vuln": "CVE-2"},
                    ],
                }
            ]
            incomplete = autopilot.verify_fixes(commits, csvp.read_bytes(), set())
            self.assertTrue(
                all(e["key"].startswith("verify-incomplete:") for e in incomplete)
            )
            events = autopilot.verify_fixes(commits, csvp.read_bytes(), {"sjel"})
            self.assertEqual(
                [e["key"].split(":")[0] for e in events],
                ["verify-open", "verify-fixed"],
            )

    def test_undo_reverts_autopilot_commit_and_snoozes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp).resolve() / "r"
            _git_repo(repo)
            (repo / "Cargo.lock").write_text("v1")
            _commit_all(repo, "init")
            (repo / "Cargo.lock").write_text("v2")
            ok, sha = autopilot.commit_update(
                repo,
                [str(repo / "Cargo.lock")],
                "deps: update serde",
                ["cv: serde 1.0.229 → 1.0.230 (safe)"],
            )
            self.assertTrue(ok)
            orig = (autopilot.STATE_PATH, autopilot.DEFAULT_SECURITY_DIR)
            autopilot.STATE_PATH = Path(tmp) / "state.json"
            autopilot.DEFAULT_SECURITY_DIR = Path(tmp) / "out"
            try:
                res = autopilot.undo_commit(
                    repo, sha, pins_path=Path(tmp) / "pins.json"
                )
            finally:
                autopilot.STATE_PATH, autopilot.DEFAULT_SECURITY_DIR = orig
            self.assertEqual((repo / "Cargo.lock").read_text(), "v1")
            self.assertEqual(res["snoozed"], ["serde 1.0.230"])
            pins = json.loads((Path(tmp) / "pins.json").read_text())
            self.assertIn("serde", json.dumps(pins))
            with self.assertRaises(ValueError):
                autopilot.undo_commit(
                    repo, res["revert_commit"]
                )  # the revert itself is not an autopilot commit


class TestNoticesOfAnotherJob(unittest.TestCase):
    def test_a_notice_comes_once_and_goes_with_its_cause(self) -> None:
        other = autopilot.event("eol:demo", "eol", "action", "Demo is old")
        waiting = {"key": "waiting", "title": "notes: commits wait", "detail": "2"}
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "out"
            with mock.patch.object(autopilot, "STATE_PATH", Path(tmp) / "state.json"):
                with autopilot.edit_state() as state:
                    autopilot.merge_events(state, [other], autopilot._now())

                def shown() -> list[str]:
                    payload = json.loads((out / "autopilot.json").read_text())
                    return sorted(e["key"] for e in payload["events"])

                def publish(*notices: dict[str, str]) -> int:
                    return len(autopilot.set_notices("sync:notes", [*notices], out))

                now = dt.datetime.now().isoformat(timespec="seconds")
                with mock.patch.object(autopilot, "_now", return_value=now):
                    self.assertEqual(publish(waiting), 1)
                    self.assertEqual(shown(), ["eol:demo", "sync:notes:waiting"])
                    self.assertEqual(publish(waiting), 0)
                    self.assertEqual(publish(), 0)
                    self.assertEqual(shown(), ["eol:demo"])
                    self.assertEqual(publish(waiting), 1, "it can come back")


class TestAutopilotActions(unittest.TestCase):
    SHA_OLD = "a" * 40
    SHA_NEW = "b" * 40
    SHA_V2 = "c" * 40

    def _repo(self, tmp: str) -> Path:
        repo = Path(tmp).resolve() / "proj"
        _git_repo(repo)
        wf = repo / ".github/workflows"
        wf.mkdir(parents=True)
        (wf / "ci.yml").write_text(
            "jobs:\n  a:\n    steps:\n"
            f"      - uses: actions/checkout@{self.SHA_OLD} # v7.0.1\n"
            f"      - uses: actions/checkout@{self.SHA_OLD} # v7.0.1\n"
            "      - uses: oven-sh/setup-bun@v2\n"
            "      - uses: actions/cache@v4.2.2\n"
            "      - uses: someone/tool@main\n"
            "      - uses: ./local-action\n"
        )
        _commit_all(repo, "init")
        return repo

    LATEST = {
        "actions/checkout": "v7.0.2",
        "oven-sh/setup-bun": "v2.2.0",
        "actions/cache": "v6.1.0",
        "someone/tool": "",
    }

    def test_plan_kinds(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            plan = autopilot.plan_action_updates(self._repo(tmp), self.LATEST.get)
            kinds = sorted((u["action"], u["kind"]) for u in plan)
            self.assertEqual(
                kinds,
                [
                    ("actions/cache", "major"),
                    ("actions/checkout", "update"),
                    ("oven-sh/setup-bun", "mutable"),
                    ("someone/tool", "mutable"),
                ],
            )

    def test_a_failed_scheduled_run_is_reported_until_one_passes(self) -> None:
        def row(workflow: str, run: str, result: str) -> str:
            return f"{workflow}\t{run}\t{result}\tApps\thttps://example.invalid/{run}"

        with tempfile.TemporaryDirectory() as tmp:
            repo = self._repo(tmp)
            ov = {"projects": [{"name": "proj", "path": str(repo), "policy": "auto"}]}

            def read(answer: str) -> tuple[list[str], set[str]]:
                checked: set[str] = set()
                with mock.patch.multiple(
                    autopilot,
                    _github_slug=lambda _root: "someone/proj",
                    _gh_api=lambda _path, _jq: answer,
                ):
                    events = autopilot.run_scheduled_checks(
                        ov, offline=False, checked=checked
                    )
                return [e["key"] for e in events], checked

            night = ".github/workflows/night.yml"
            failed = "\n".join(
                [
                    row(night, "12", "failure"),
                    row(night, "11", "success"),
                    row("gone.yml", "3", "failure"),
                ]
            )
            self.assertEqual(read(failed), ([], set()), "no workflow has a schedule")
            (repo / ".github/workflows/night.yml").write_text("on:\n  schedule:\n")
            prefix = "scheduled:someone/proj:"
            self.assertEqual(read(failed), ([f"{prefix}{night}:12"], {prefix}))
            passed = row(night, "13", "success") + "\n" + failed
            self.assertEqual(read(passed), ([], {prefix}))
            self.assertEqual(read(""), ([], set()), "no answer resolves nothing")

    def test_run_actions_commits_updates_and_pins_major_tags(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._repo(tmp)
            shas = {
                ("actions/checkout", "v7.0.2"): self.SHA_NEW,
                ("oven-sh/setup-bun", "v2"): self.SHA_V2,
                ("oven-sh/setup-bun", "v2.2.0"): self.SHA_V2,
            }
            orig = (autopilot.latest_action_tag, autopilot.action_tag_sha)
            autopilot.latest_action_tag = lambda slug: self.LATEST.get(slug, "")
            autopilot.action_tag_sha = lambda slug, tag: shas.get((slug, tag), "")
            try:
                ov = {
                    "projects": [{"name": "proj", "path": str(repo), "policy": "auto"}]
                }
                events = autopilot.run_actions(
                    ov, apply=True, offline=False, pins_path=Path(tmp) / "pins.json"
                )
            finally:
                autopilot.latest_action_tag, autopilot.action_tag_sha = orig
            text = (repo / ".github/workflows/ci.yml").read_text()
            self.assertEqual(text.count(f"actions/checkout@{self.SHA_NEW} # v7.0.2"), 2)
            self.assertIn(f"oven-sh/setup-bun@{self.SHA_V2} # v2.2.0", text)
            self.assertIn("actions/cache@v4.2.2", text)  # majors are only reported
            self.assertIn("someone/tool@main", text)  # branches are only reported
            commit = next(e for e in events if e["key"].startswith("auto-commit:"))
            self.assertFalse(
                subprocess.run(
                    ["git", "-C", str(repo), "status", "--porcelain"],
                    capture_output=True,
                    text=True,
                ).stdout
            )
            body = subprocess.run(
                ["git", "-C", str(repo), "log", "-1", "--format=%B"],
                capture_output=True,
                text=True,
            ).stdout
            self.assertIn("- proj: actions/checkout v7.0.1 → v7.0.2 (actions)", body)
            self.assertIn("- proj: oven-sh/setup-bun v2 → v2.2.0 (pin to commit)", body)
            self.assertTrue(any(e["key"].startswith("actions-major:") for e in events))
            # Undo accepts workflow-only commits.
            orig = (autopilot.STATE_PATH, autopilot.DEFAULT_SECURITY_DIR)
            autopilot.STATE_PATH, autopilot.DEFAULT_SECURITY_DIR = (
                Path(tmp) / "s.json",
                Path(tmp) / "out",
            )
            try:
                autopilot.undo_commit(
                    repo, commit["commit"], pins_path=Path(tmp) / "pins.json"
                )
            finally:
                autopilot.STATE_PATH, autopilot.DEFAULT_SECURITY_DIR = orig
            self.assertIn(
                f"@{self.SHA_OLD} # v7.0.1",
                (repo / ".github/workflows/ci.yml").read_text(),
            )

    def test_dependabot_repos_are_skipped(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._repo(tmp)
            (repo / ".github/dependabot.yml").write_text(
                "updates:\n  - package-ecosystem: github-actions\n"
            )
            self.assertTrue(autopilot.dependabot_covers_actions(repo))
            ov = {"projects": [{"name": "proj", "path": str(repo), "policy": "auto"}]}
            self.assertEqual(
                autopilot.run_actions(
                    ov, apply=True, offline=False, pins_path=Path(tmp) / "pins.json"
                ),
                [],
            )

    def test_uv_tool_pinned_or_noop_is_not_reported_as_upgraded(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            orig_which = autopilot.shutil.which
            orig_run = autopilot._run
            orig_pins = autopilot.DEFAULT_PINS_PATH
            autopilot.DEFAULT_PINS_PATH = Path(tmp) / "pins.json"
            autopilot.shutil.which = lambda name: (
                "/opt/homebrew/bin/uv" if name == "uv" else None
            )

            def fake_run(cmd, **_kw):
                if cmd[1:4] == ["tool", "list", "--outdated"]:
                    return subprocess.CompletedProcess(
                        cmd,
                        0,
                        stdout="ocrmypdf v17.14.2 [latest: 17.15.1]\n- ocrmypdf\ncooltool v1.0.0 [latest: 1.0.1]\n- cooltool\n",
                        stderr="",
                    )
                if cmd[1:4] == ["tool", "upgrade", "ocrmypdf"]:
                    return subprocess.CompletedProcess(
                        cmd,
                        0,
                        stdout="Nothing to upgrade\n\nhint: `ocrmypdf` is pinned to `17.14.2`\n",
                        stderr="",
                    )
                if cmd[1:4] == ["tool", "upgrade", "cooltool"]:
                    return subprocess.CompletedProcess(
                        cmd, 0, stdout="Nothing to upgrade\n", stderr=""
                    )
                raise AssertionError(f"unexpected cmd: {cmd}")

            autopilot._run = fake_run
            try:
                events = autopilot.run_global_tools(apply=True)
            finally:
                autopilot.shutil.which = orig_which
                autopilot._run = orig_run
                autopilot.DEFAULT_PINS_PATH = orig_pins
            self.assertEqual(len(events), 1)
            self.assertTrue(events[0]["key"].startswith("tools-manual:"))
            self.assertIn("ocrmypdf", events[0]["detail"])
            self.assertIn("pinned", events[0]["detail"])
            self.assertNotIn("cooltool", events[0]["detail"])

    def test_merge_events_prunes_deleted_or_non_local_repos(self) -> None:
        state = {
            "reported": {
                "auto-commit:abc": "2026-12-13T10:00:00",
                "auto-commit:keep": "2026-12-13T10:00:00",
            },
            "events": [
                {
                    "key": "auto-commit:abc",
                    "kind": "auto",
                    "severity": "info",
                    "title": "astrofarm: update",
                    "project": "astrofarm",
                    "repo": "/nonexistent/astrofarm",
                    "time": "2026-12-13T10:00:00",
                },
                {
                    "key": "auto-commit:keep",
                    "kind": "auto",
                    "severity": "info",
                    "title": "sjel: update",
                    "project": "sjel/gatherings",
                    "time": "2026-12-13T10:00:00",
                },
            ],
        }
        autopilot.merge_events(
            state, [], "2026-12-14T01:00:00", known_projects={"sjel"}
        )
        keys = [e["key"] for e in state["events"]]
        self.assertEqual(keys, ["auto-commit:keep"])
        self.assertNotIn("auto-commit:abc", state["reported"])

    def test_triage_ignores_non_local_verdict_targets(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            sec_md = Path(tmp) / "Security.md"
            sec_md.write_text(
                "## Verdicts\n"
                "| Target | Verdict | Why | Revisit |\n"
                "|---|---|---|---|\n"
                "| github-only-repo | update | Old finding | Revisit 2020-01-01 |\n"
                "| local-repo | update | Needs bump | Revisit 2020-01-01 |\n",
                encoding="utf-8",
            )
            alerts = triage.check_verdicts(
                sec_md, {}, today=dt.date(2026, 12, 14), present_targets={"local-repo"}
            )
            self.assertEqual([a["target"] for a in alerts], ["local-repo"])

            digest = triage.build_digest(
                {
                    "targets": [
                        {
                            "name": "local-repo",
                            "kind": "repo",
                            "path": "/tmp/local-repo",
                        }
                    ],
                    "findings": [],
                    "secrets": [],
                    "supply_chain": [],
                    "posture": [],
                },
                {"verdict_alerts": alerts},
                security_md_path=sec_md,
                today=dt.date(2026, 12, 14),
            )
            action_targets = [a["target"] for a in digest["action_items"]]
            self.assertIn("local-repo", action_targets)
            self.assertNotIn("github-only-repo", action_targets)

    def test_version_pinned_verdict_reopens_on_every_scan_of_another_version(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            sec_md = Path(tmp) / "Security.md"
            sec_md.write_text(
                "# Security\n\n## Verdicts\n\n| Target | Verdict | Why | Revisit |\n|---|---|---|---|\n",
                encoding="utf-8",
            )
            remediate.upsert_verdict(
                sec_md,
                target="brew/pods",
                verdict="accept",
                notes="Bundled gem.",
                revisit="2027-03-01",
                version="1.17.0_1",
                apply=True,
                log_path=Path(tmp) / "log.jsonl",
            )
            self.assertIn(
                "| brew/pods | accept | Bundled gem. | version 1.17.0_1 or revisit 2027-03-01 |",
                sec_md.read_text(),
            )
            with self.assertRaises(ValueError):
                remediate.upsert_verdict(
                    sec_md, target="brew/pods", verdict="ok", notes="", version="1 2"
                )

            def check(version: str) -> list[dict[str, str]]:
                return triage.check_verdicts(
                    sec_md,
                    {},
                    today=dt.date(2026, 12, 15),
                    present_targets={"brew/pods"},
                    versions={"brew/pods": version},
                )

            self.assertEqual(check("1.17.0_1"), [])
            # No delta.version_changes: the scan after the upgrade still sees the old pin.
            self.assertEqual([a["kind"] for a in check("1.18.0")], ["version-pin"])
            self.assertEqual(
                triage.check_verdicts(
                    sec_md,
                    {},
                    today=dt.date(2026, 12, 15),
                    present_targets={"brew/pods"},
                ),
                [],
            )

    def test_secrets_verdict_covers_only_its_pinned_commits(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            sec_md = Path(tmp) / "Security.md"
            sec_md.write_text(
                "# Security\n\n## Verdicts\n\n| Target | Verdict | Why | Revisit |\n|---|---|---|---|\n"
                "| forks/web | audit | Install hooks need review. | Before reuse |\n",
                encoding="utf-8",
            )
            remediate.upsert_verdict(
                sec_md,
                target="forks/web secrets",
                verdict="ok",
                notes="Test fixtures.",
                commits=["329DF1211E", "af1b2db95c"],
                apply=True,
                log_path=Path(tmp) / "log.jsonl",
            )
            self.assertIn(
                "| forks/web secrets | ok | Test fixtures. | commits 329df1211e af1b2db95c |",
                sec_md.read_text(),
            )
            with self.assertRaises(ValueError):
                remediate.upsert_verdict(
                    sec_md,
                    target="forks/web secrets",
                    verdict="ok",
                    notes="",
                    commits=["xyz"],
                )

            def secret(commit: str) -> dict[str, str]:
                return {
                    "repo": "forks/web",
                    "visibility": "public",
                    "rule": "generic-api-key",
                    "file": "t.mjs",
                    "commit": commit,
                }

            def digest(*commits: str) -> dict:
                snapshot = {
                    "targets": [],
                    "findings": [],
                    "posture": [],
                    "supply_chain": [],
                    "persistence": [],
                    "secrets": [secret(c) for c in commits],
                }
                return triage.build_digest(
                    snapshot,
                    {"has_previous": False},
                    security_md_path=sec_md,
                    today=dt.date(2026, 12, 15),
                )

            self.assertEqual(
                digest("329df1211e", "af1b2db95c")["untriaged_public_repo_secrets"], 0
            )
            # A match in a commit the verdict does not name reopens the repo; the audit verdict stays.
            self.assertEqual(
                digest("329df1211e", "0123456789")["untriaged_public_repo_secrets"], 1
            )

    def test_verdict_draft_summarises_findings_without_suggesting_a_verdict(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / "targets.csv").write_text(
                "name,kind,path,version\nlib,repo,/x,2.0\n", encoding="utf-8"
            )
            (folder / "findings.csv").write_text(
                "target,package,version,severity,fixed_in\n"
                "lib,addressable,2.9.0,medium,vers:gem/>=2.10.0\n"
                "lib,activesupport,7.2.4,high,vers:gem/>=8.0.5.2\n"
                "lib,addressable,2.9.0,low,\n"
                "other,x,1,critical,\n",
                encoding="utf-8",
            )
            draft = remediate.verdict_draft(folder, "lib", developer=folder)
            self.assertEqual(draft["version"], "2.0")
            self.assertEqual(draft["counts"], {"high": 1, "medium": 1, "low": 1})
            self.assertEqual(
                draft["packages"],
                [
                    "activesupport 7.2.4 (high, fixed in 8.0.5.2)",
                    "addressable 2.9.0 (medium, fixed in 2.10.0)",
                ],
            )
            self.assertEqual(draft["usage"], [])
            self.assertNotIn("suggested_verdict", draft)
            self.assertTrue(
                draft["suggested_notes"].startswith("2.0 bundles activesupport")
            )

    def test_brew_version_reads_the_linked_keg(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            keg = Path(tmp) / "Cellar/pods/1.17.0_1"
            keg.mkdir(parents=True)
            (Path(tmp) / "opt").mkdir()
            (Path(tmp) / "opt/pods").symlink_to(keg)
            self.assertEqual(
                scan.brew_version("pods", opt=Path(tmp) / "opt"), "1.17.0_1"
            )
            self.assertEqual(scan.brew_version("absent", opt=Path(tmp) / "opt"), "")


class TestDecisionTexts(unittest.TestCase):
    """Each action says what was found and what an earlier verdict already covers."""

    def digest(self, snapshot: dict, delta: dict, *rows: str) -> dict:
        with tempfile.TemporaryDirectory() as tmp:
            md = Path(tmp) / "Security.md"
            md.write_text(
                "## Verdicts\n\n| Target | Verdict | Why | Revisit |\n|---|---|---|---|\n"
                + "".join(f"| {r} |\n" for r in rows)
            )
            return triage.build_digest(snapshot, delta, security_md_path=md)

    def test_a_new_version_is_one_item_that_compares_the_advisories(self) -> None:
        alerts = [
            {"target": "Tool", "kind": kind, "detail": "version 1 to 2"}
            for kind in ("version-pin", "version-drift")
        ]
        verdict = "Tool | accept | GO-2026-7037, 7038 use CPU | version 1"

        def why(*vulns: str) -> str:
            findings = [
                {"target": "Tool", "vuln": v, "severity": "high", "fixed_in": "3"}
                for v in vulns
            ]
            items = self.digest(
                {"findings": findings}, {"verdict_alerts": alerts}, verdict
            )["action_items"]
            self.assertEqual([i["kind"] for i in items], ["version-pin"])
            return items[0]["why"]

        self.assertIn("already names all 2", why("GO-2026-7037", "GO-2026-7038"))
        self.assertIn(
            "Not in the verdict: GO-2026-7051", why("GO-2026-7037", "GO-2026-7051")
        )
        self.assertIn("no critical or high match", why())

    def test_only_an_unchanged_app_can_be_renewed_from_afar(self) -> None:
        pin = {"target": "Tool", "kind": "version-pin", "detail": "d"}
        app = {"name": "Tool", "version": "2", "kind": "app", "team_id": "A"}
        known = {"target": "Tool", "vuln": "GO-2026-7037", "severity": "high"}
        row = "Tool | accept | GO-2026-7037 uses CPU | version 1"

        def offers(app=app, finding=known, alerts=(pin,), row=row) -> list[str]:
            digest = self.digest(
                {"targets": [app], "findings": [finding]},
                {"verdict_alerts": list(alerts)},
                row,
            )
            item = next(i for i in digest["action_items"] if i["kind"] == "version-pin")
            self.assertEqual("answers" in item, "evidence" in item)
            return [a["id"] for a in item.get("answers", [])]

        self.assertEqual(offers(), ["renew"])
        self.assertEqual(offers(finding=known | {"vuln": "GO-2026-9999"}), [])
        self.assertEqual(offers(finding=known | {"kev": "True"}), [])
        self.assertEqual(offers(app=app | {"gatekeeper": "rejected"}), [])
        self.assertEqual(offers(app=app | {"version": ""}), [])
        signer = pin | {"kind": "signing-drift"}
        self.assertEqual(offers(alerts=(pin, signer)), [])
        self.assertEqual(offers(row=row.replace("accept", "audit")), [])

    def test_a_signing_change_keeps_its_own_item(self) -> None:
        alerts = [
            {"target": "Tool", "kind": kind, "detail": "d"}
            for kind in ("version-pin", "signing-drift")
        ]
        items = self.digest(
            {}, {"verdict_alerts": alerts}, "Tool | ok | n | version 1"
        )["action_items"]
        self.assertEqual({i["kind"] for i in items}, {"version-pin", "signing-drift"})

    def test_a_public_secret_names_an_earlier_verdict_and_stays_open(self) -> None:
        secret = {
            "repo": "mine",
            "visibility": "public",
            "rule": "generic-api-key",
            "file": "vendor/test/redact.test.mjs",
            "commit": "bbbbbbb",
        }
        earlier = (
            "fork secrets | ok | fake tokens in test/redact.test.mjs | commits aaaaaaa"
        )
        item = self.digest({"secrets": [secret]}, {}, earlier)["action_items"][0]
        self.assertTrue(item["hard_gate"])
        self.assertIn("'fork secrets'", item["why"])
        other = secret | {"file": "src/config.ts"}
        item = self.digest({"secrets": [secret, other]}, {}, earlier)["action_items"][0]
        self.assertNotIn("fork secrets", item["why"])

    def test_confirming_a_launchagent_records_only_its_present_content(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            plist = home / "Library/LaunchAgents/a.plist"
            plist.parent.mkdir(parents=True)
            plist.write_bytes(plistlib.dumps({"ProgramArguments": ["/bin/a", "x y"]}))
            options = {
                "home": home,
                "store": home / "managed.json",
                "log_path": home / "log.jsonl",
            }
            preview = remediate.confirm_launchagent(str(plist), **options)
            self.assertEqual(preview["command"], "/bin/a 'x y'")
            self.assertFalse(options["store"].exists())
            remediate.confirm_launchagent(str(plist), apply=True, **options)
            self.assertEqual(
                triage.load_managed_plists(options["store"]),
                {str(plist): checks.plist_fingerprint(plist.read_bytes())},
            )
            with self.assertRaises(ValueError):
                remediate.confirm_launchagent(
                    "/Library/LaunchDaemons/a.plist", **options
                )


class TestManagedPlists(unittest.TestCase):
    def test_an_interrupted_write_keeps_the_earlier_records(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            store = Path(tmp) / "managed.json"
            plist = Path(tmp) / "agent.plist"
            plist.write_text("<plist>ours</plist>")
            triage.record_managed_plist(plist, store)
            before = triage.load_managed_plists(store)
            real = Path.write_text

            def interrupted(path: Path, text: str, **options: Any) -> int:
                real(path, text[:5], **options)
                raise OSError("No space left on device")

            with (
                mock.patch.object(Path, "write_text", interrupted),
                self.assertRaises(OSError),
            ):
                triage.record_managed_plist(plist, store)
            self.assertEqual(triage.load_managed_plists(store), before)

    def test_self_written_plist_is_not_drift_but_other_edits_are(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            plist = Path(tmp) / "agent.plist"
            plist.write_text("<plist>ours</plist>")
            store = Path(tmp) / "managed.json"
            triage.record_managed_plist(plist, store)
            ours = checks.plist_fingerprint(plist.read_bytes())
            prev = {
                "persistence": [
                    {
                        "path": str(plist),
                        "sha256": "old",
                        "scope": "user-agent",
                        "label": "agent",
                    }
                ]
            }
            orig = triage.MANAGED_PLISTS
            triage.load_managed_plists.__defaults__ = (store,)
            try:
                same = triage.compute_delta(
                    prev,
                    {
                        "persistence": [
                            {
                                "path": str(plist),
                                "sha256": ours,
                                "scope": "user-agent",
                                "label": "agent",
                            }
                        ]
                    },
                )
                other = triage.compute_delta(
                    prev,
                    {
                        "persistence": [
                            {
                                "path": str(plist),
                                "sha256": "evil",
                                "scope": "user-agent",
                                "label": "agent",
                            }
                        ]
                    },
                )
            finally:
                triage.load_managed_plists.__defaults__ = (orig,)
            self.assertEqual(same["modified_persistence_items"], [])
            self.assertEqual(len(other["modified_persistence_items"]), 1)


class TestAutopilotSummary(unittest.TestCase):
    def test_summary_sections_and_window(self) -> None:
        payload = {
            "last_run": "2026-12-12T10:00:00",
            "events": [
                {
                    "key": "a",
                    "severity": "action",
                    "title": "app: fix needs you",
                    "detail": "why",
                    "time": "2026-12-11T10:00:00",
                },
                {
                    "key": "auto-commit:abc",
                    "severity": "info",
                    "title": "app: update x (abc)",
                    "detail": "- app: x 1 → 2",
                    "time": "2026-12-10T10:00:00",
                    "repo": "/r",
                    "commit": "abc",
                },
                {
                    "key": "auto-commit:def",
                    "severity": "info",
                    "title": "app: update y (def)",
                    "time": "2026-12-10T10:00:00",
                    "repo": "/r",
                    "commit": "def",
                    "undone": True,
                },
                {
                    "key": "old",
                    "severity": "action",
                    "title": "too old",
                    "time": "2026-11-01T10:00:00",
                },
            ],
        }
        md = autopilot.render_summary(payload, now=dt.datetime(2026, 12, 12, 11))
        self.assertIn("## Needs you (1)", md)
        self.assertIn("undo --repo /r --commit abc", md)
        self.assertIn("~~app: update y (def)~~", md)
        self.assertNotIn("too old", md)
        self.assertTrue(md.startswith("---\ntype: reference"))


class TestClientReports(unittest.TestCase):
    def test_monthly_report_is_written_once_and_has_no_local_paths(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "Developer/clients/Acme"
            (repo / "apps/web").mkdir(parents=True)
            vault = root / "vault"
            (vault / "Projects/Acme").mkdir(parents=True)
            (vault / "Projects/Acme/Acme.md").write_text("x")
            ov = {
                "projects": [
                    {
                        "name": "clients/Acme",
                        "path": str(repo),
                        "policy": "watch",
                        "is_subproject": False,
                        "updates": [
                            {
                                "package": "ws",
                                "current": "8.1.0",
                                "latest": "8.23.0",
                                "kind": "security",
                                "severity": "high",
                                "vuln": "GHSA-x",
                            },
                            {
                                "package": "vite",
                                "current": "7.0.0",
                                "latest": "8.0.0",
                                "kind": "routine",
                                "risk": "breaking",
                                "bump": "major",
                            },
                        ],
                    },
                    {
                        "name": "clients/Acme/apps/web",
                        "path": str(repo / "apps/web"),
                        "policy": "watch",
                        "is_subproject": True,
                        "updates": [
                            {
                                "package": "zod",
                                "current": "4.0.0",
                                "latest": "4.0.1",
                                "kind": "routine",
                                "risk": "safe",
                                "bump": "patch",
                            }
                        ],
                    },
                ]
            }
            today = dt.date(2026, 12, 12)
            events = autopilot.run_client_reports(
                ov, offline=True, out_dir=root / "out", vault=vault, today=today
            )
            self.assertEqual(len(events), 1)
            md = (root / "out/Clients/Acme 2026-12.md").read_text()
            self.assertIn('"[[Projects/Acme/Acme|Acme]]"', md)
            self.assertIn("| ws | 8.1.0 | 8.23.0 | high | GHSA-x | . |", md)
            self.assertIn("Low risk (1): zod", md)
            self.assertIn("| vite | 7.0.0 | 8.0.0 | . |", md)
            self.assertNotIn(tmp, md)
            self.assertEqual(
                autopilot.run_client_reports(
                    ov, offline=True, out_dir=root / "out", vault=vault, today=today
                ),
                [],
            )


class TestGuestWorktreePruning(unittest.TestCase):
    def _init_repo(self, path: Path) -> None:
        path.mkdir(parents=True, exist_ok=True)
        subprocess.run(["git", "init", "-q", str(path)], check=True)
        subprocess.run(
            ["git", "-C", str(path), "config", "user.name", "Test"], check=True
        )
        subprocess.run(
            ["git", "-C", str(path), "config", "user.email", "t@t"], check=True
        )
        (path / "README.md").write_text("hello\n")
        subprocess.run(["git", "-C", str(path), "add", "-A"], check=True)
        subprocess.run(
            ["git", "-C", str(path), "commit", "-q", "-m", "init"], check=True
        )

    def _commit_file(self, repo: Path, name: str, text: str) -> None:
        (repo / name).write_text(text)
        subprocess.run(["git", "-C", str(repo), "add", name], check=True)
        subprocess.run(
            ["git", "-C", str(repo), "commit", "-q", "-m", f"add {name}"], check=True
        )

    def test_prunes_stale_merged_and_only_reports_orphaned_worktrees(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            wts = root / "guest-worktrees"

            # 1. Clean worktree whose autopilot/deps branch is merged into HEAD
            merged_repo = root / "merged"
            self._init_repo(merged_repo)
            wt_merged, ev = autopilot.guest_checkout(
                merged_repo, autopilot.DEPS_BRANCH, "merged", "auto", worktrees=wts
            )
            self.assertIsNone(ev)
            assert wt_merged is not None
            self._commit_file(wt_merged, "dep.txt", "1\n")
            autopilot.release_guest_checkout(merged_repo, wt_merged)
            subprocess.run(
                [
                    "git",
                    "-C",
                    str(merged_repo),
                    "merge",
                    "--ff-only",
                    "-q",
                    autopilot.DEPS_BRANCH,
                ],
                check=True,
            )

            # 2. Orphaned worktree whose source repo was deleted
            orphan_repo = root / "orphan"
            self._init_repo(orphan_repo)
            wt_orphan, _ = autopilot.guest_checkout(
                orphan_repo, autopilot.DEPS_BRANCH, "orphan", "auto", worktrees=wts
            )
            assert wt_orphan is not None
            autopilot.release_guest_checkout(orphan_repo, wt_orphan)
            shutil.rmtree(orphan_repo)

            now = time.time()
            # Recently touched: the orphan is reported, nothing is removed
            dry = autopilot.prune_guest_worktrees(
                apply=False, worktree_dir=wts, max_age_days=7, now=now
            )
            self.assertEqual([e["key"] for e in dry], ["prune-worktree:orphan"])
            self.assertTrue(wt_orphan.exists())

            applied_recent = autopilot.prune_guest_worktrees(
                apply=True, worktree_dir=wts, max_age_days=7, now=now
            )
            self.assertEqual(
                [e["key"] for e in applied_recent], ["prune-worktree:orphan"]
            )
            self.assertTrue(wt_orphan.exists())
            self.assertTrue(wt_merged.exists())

            # After 8 days: stale merged worktree is removed cleanly
            applied_stale = autopilot.prune_guest_worktrees(
                apply=True, worktree_dir=wts, max_age_days=7, now=now + 8 * 86400
            )
            self.assertEqual(
                [e["key"] for e in applied_stale],
                ["prune-worktree:merged", "prune-worktree:orphan"],
            )
            self.assertTrue(wt_orphan.exists())
            self.assertFalse(wt_merged.exists())
            wt_list = subprocess.run(
                ["git", "-C", str(merged_repo), "worktree", "list"],
                capture_output=True,
                text=True,
                check=True,
            ).stdout
            self.assertNotIn(str(wt_merged), wt_list)

    def test_low_space_deletes_only_ignored_files_of_clean_worktrees(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            wts = root / "guest-worktrees"
            worktrees = {}
            for name in ("clean", "dirty"):
                repo = root / name
                self._init_repo(repo)
                (repo / ".git/info/exclude").write_text("node_modules/\n")
                wt, _ = autopilot.guest_checkout(
                    repo, autopilot.DEPS_BRANCH, name, "auto", worktrees=wts
                )
                assert wt is not None
                (wt / "node_modules/package").mkdir(parents=True)
                worktrees[name] = wt
            (worktrees["dirty"] / "draft.txt").write_text("x")

            def packages(low: float, apply: bool) -> list[str]:
                with mock.patch.object(autopilot, "LOW_SPACE_BYTES", low):
                    autopilot.prune_guest_worktrees(apply=apply, worktree_dir=wts)
                return [
                    n for n, w in worktrees.items() if (w / "node_modules").exists()
                ]

            self.assertEqual(packages(0, True), ["clean", "dirty"])
            self.assertEqual(packages(float("inf"), False), ["clean", "dirty"])
            self.assertEqual(packages(float("inf"), True), ["dirty"])
            self.assertTrue((worktrees["dirty"] / "draft.txt").exists())
            self.assertTrue((worktrees["clean"] / ".git").exists())

    def test_never_prunes_dirty_or_unmerged_worktrees(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            wts = root / "guest-worktrees"
            future = time.time() + 30 * 86400

            # 1. Dirty worktree (untracked file)
            dirty_repo = root / "dirty"
            self._init_repo(dirty_repo)
            wt_dirty, _ = autopilot.guest_checkout(
                dirty_repo, autopilot.DEPS_BRANCH, "dirty", "auto", worktrees=wts
            )
            assert wt_dirty is not None
            autopilot.release_guest_checkout(dirty_repo, wt_dirty)
            (wt_dirty / "WIP.txt").write_text("keep me\n")

            # 2. Unmerged commits on autopilot/deps
            unmerged_deps = root / "unmerged-deps"
            self._init_repo(unmerged_deps)
            wt_deps, _ = autopilot.guest_checkout(
                unmerged_deps,
                autopilot.DEPS_BRANCH,
                "unmerged-deps",
                "auto",
                worktrees=wts,
            )
            assert wt_deps is not None
            self._commit_file(wt_deps, "lock.json", "{}\n")
            autopilot.release_guest_checkout(unmerged_deps, wt_deps)

            # 3. Unmerged commits on a sjel/ branch
            unmerged_sjel = root / "unmerged-sjel"
            self._init_repo(unmerged_sjel)
            wt_sjel, _ = autopilot.guest_checkout(
                unmerged_sjel, "sjel/deps", "unmerged-sjel", "auto", worktrees=wts
            )
            assert wt_sjel is not None
            self._commit_file(wt_sjel, "sjel.txt", "1\n")
            autopilot.release_guest_checkout(unmerged_sjel, wt_sjel)

            # 4. Unmerged commits on GUEST_BRANCH (sjel-updates)
            unmerged_guest = root / "unmerged-guest"
            self._init_repo(unmerged_guest)
            wt_guest, _ = autopilot.guest_checkout(
                unmerged_guest,
                autopilot.GUEST_BRANCH,
                "unmerged-guest",
                "auto",
                worktrees=wts,
            )
            assert wt_guest is not None
            self._commit_file(wt_guest, "guest.txt", "1\n")
            autopilot.release_guest_checkout(unmerged_guest, wt_guest)

            # 5. Detached HEAD commit on worktree not reachable from repo HEAD
            unmerged_detached = root / "unmerged-detached"
            self._init_repo(unmerged_detached)
            wt_det, _ = autopilot.guest_checkout(
                unmerged_detached,
                autopilot.DEPS_BRANCH,
                "unmerged-detached",
                "auto",
                worktrees=wts,
            )
            assert wt_det is not None
            autopilot.release_guest_checkout(unmerged_detached, wt_det)
            subprocess.run(
                [
                    "git",
                    "-C",
                    str(unmerged_detached),
                    "branch",
                    "-D",
                    autopilot.DEPS_BRANCH,
                ],
                capture_output=True,
                check=True,
            )
            self._commit_file(wt_det, "detached.txt", "1\n")

            events = autopilot.prune_guest_worktrees(
                apply=True, worktree_dir=wts, max_age_days=7, now=future
            )
            self.assertEqual(events, [])
            for wt in (wt_dirty, wt_deps, wt_sjel, wt_guest, wt_det):
                self.assertTrue(wt.exists(), f"{wt.name} must not be pruned")


class TestEfficiencyOptimizations(unittest.TestCase):
    def test_scan_reclaimable_caches_uses_mtime_and_ttl_cache(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj = root / "app"
            nm = proj / "node_modules" / "pkg"
            nm.mkdir(parents=True)
            (nm / "index.js").write_text("x" * 200)
            cache_file = root / "cache-sizes.json"
            t0 = 1_700_000_000.0

            with mock.patch.object(
                projects_overview,
                "_dir_size_bytes",
                wraps=projects_overview._dir_size_bytes,
            ) as spy:
                dirs1, size1 = projects_overview.scan_reclaimable_caches(
                    proj, cache_path=cache_file, now=t0
                )
                self.assertEqual(dirs1, ["node_modules"])
                self.assertEqual(size1, 200)
                self.assertEqual(spy.call_count, 1)

                # Same mtime within TTL: cache hit, no recursive walk
                dirs2, size2 = projects_overview.scan_reclaimable_caches(
                    proj, cache_path=cache_file, now=t0 + 3600
                )
                self.assertEqual((dirs2, size2), (dirs1, size1))
                self.assertEqual(spy.call_count, 1)

                # refresh=True forces rescan
                projects_overview.scan_reclaimable_caches(
                    proj, cache_path=cache_file, refresh=True, now=t0 + 3600
                )
                self.assertEqual(spy.call_count, 2)

                # Expired TTL (> 24h after last write at t0 + 3600) rescans
                expired_t = t0 + 3600 + projects_overview.CACHE_SIZES_TTL_SECONDS + 10
                projects_overview.scan_reclaimable_caches(
                    proj,
                    cache_path=cache_file,
                    now=expired_t,
                )
                self.assertEqual(spy.call_count, 3)

                # Directory mtime change invalidates cache immediately
                st = (proj / "node_modules").stat()
                os.utime(
                    proj / "node_modules",
                    ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000_000),
                )
                projects_overview.scan_reclaimable_caches(
                    proj,
                    cache_path=cache_file,
                    now=expired_t + 10,
                )
                self.assertEqual(spy.call_count, 4)

    def test_visibility_cache_ttl_offline_and_batched_prefetch(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "demo"
            repo.mkdir()
            cache_file = root / "vis.json"
            t0 = 1_700_000_000.0
            calls: list[list[str]] = []

            def fake_run(cmd: list[str], timeout: int = 900):
                calls.append(cmd)
                if cmd[0] == "git":
                    return subprocess.CompletedProcess(
                        cmd, 0, "git@github.com:owner/demo.git\n", ""
                    )
                if cmd[:3] == ["gh", "repo", "view"]:
                    return subprocess.CompletedProcess(cmd, 0, "PRIVATE\n", "")
                if cmd[:3] == ["gh", "repo", "list"]:
                    payload = json.dumps(
                        [
                            {
                                "nameWithOwner": "owner/batched",
                                "visibility": "PUBLIC",
                            }
                        ]
                    )
                    return subprocess.CompletedProcess(cmd, 0, payload, "")
                raise AssertionError(f"unexpected cmd: {cmd}")

            with (
                mock.patch.object(scan, "run", side_effect=fake_run),
                mock.patch.object(scan.shutil, "which", return_value="/opt/bin/gh"),
            ):
                # First call hits gh repo view and writes cache
                self.assertEqual(
                    scan.visibility(repo, cache_path=cache_file, now=t0), "private"
                )
                gh_views = [c for c in calls if c[:3] == ["gh", "repo", "view"]]
                self.assertEqual(len(gh_views), 1)

                # Second call (even offline) uses fresh cache without calling gh
                self.assertEqual(
                    scan.visibility(
                        repo, offline=True, cache_path=cache_file, now=t0 + 60
                    ),
                    "private",
                )
                self.assertEqual(
                    len([c for c in calls if c[:3] == ["gh", "repo", "view"]]), 1
                )

                # Expired cache re-queries gh repo view
                self.assertEqual(
                    scan.visibility(
                        repo,
                        cache_path=cache_file,
                        now=t0 + scan.VISIBILITY_TTL_SECONDS + 1,
                    ),
                    "private",
                )
                self.assertEqual(
                    len([c for c in calls if c[:3] == ["gh", "repo", "view"]]), 2
                )

                # Batched prefetch populates cache with one gh repo list call
                batched_cache: dict[str, dict] = {}
                target = scan.Target("demo", "repo", str(repo))
                self.assertTrue(
                    scan._prefetch_github_visibilities([target], batched_cache, now=t0)
                )
                self.assertEqual(batched_cache["owner/batched"]["visibility"], "public")

    def test_online_scan_does_not_trust_a_cached_private_repository(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / "demo"
            repo.mkdir()
            cache_file = Path(tmp) / "vis.json"
            target = scan.Target("demo", "repo", str(repo), components=1)

            def fake_run(cmd, **kwargs):
                out = ""
                if cmd[0] == "git":
                    out = "git@github.com:other/demo.git\n"
                elif cmd[:3] == ["gh", "repo", "list"]:
                    out = "[]"
                elif cmd[:3] == ["gh", "repo", "view"]:
                    out = "PUBLIC\n"
                return subprocess.CompletedProcess(cmd, 0, out, "")

            for flags, expected in (([], "public"), (["--offline"], "private")):
                scan._save_visibility_cache(
                    {"other/demo": {"visibility": "private", "ts": time.time()}},
                    cache_file,
                )
                seen: list[str] = []

                def fake_scan(
                    t, *, offline=False, visibility_cache=None, seen=seen, **kwargs
                ):
                    seen.append(
                        scan.visibility(
                            Path(t.path), offline=offline, cache=visibility_cache
                        )
                    )
                    return scan.Result(t)

                argv = ["scan.py", "--out", str(Path(tmp) / "out"), "--only", "repos"]
                argv += ["--target", str(repo), "--skip-overview", *flags]
                with (
                    mock.patch("sys.argv", argv),
                    mock.patch.object(scan.shutil, "which", return_value="/bin/gh"),
                    mock.patch.multiple(
                        scan,
                        VISIBILITY_CACHE=cache_file,
                        require=lambda tool: None,
                        run=fake_run,
                        load_kev=lambda **kw: set(),
                        _tool_version=lambda *a, **k: "1.0",
                        discover_repos=lambda dev_root: [target],
                        scan=fake_scan,
                        load_decision_memory=lambda: [],
                    ),
                ):
                    scan.main()
                self.assertEqual(seen, [expected])

    def test_brew_outdated_passes_no_auto_update_and_scan_skips_it_only_when_offline(
        self,
    ) -> None:
        captured_env: list[dict] = []

        def fake_subproc(cmd, **kwargs):
            captured_env.append(kwargs.get("env") or {})
            return subprocess.CompletedProcess(cmd, 0, "jq\n", "")

        with (
            mock.patch.object(triage.shutil, "which", return_value="/opt/bin/brew"),
            mock.patch.object(triage.subprocess, "run", side_effect=fake_subproc),
        ):
            self.assertEqual(triage.brew_outdated_formulae(), {"jq"})
        self.assertEqual(captured_env[0].get("HOMEBREW_NO_AUTO_UPDATE"), "1")

        # scan.py asks Homebrew on --only repos too, because the digest also ranks the kept brew rows.
        # It skips brew_outdated_formulae on --offline and the overview on --skip-overview,
        # calls gitleaks version once, and runs build_projects_overview & tool version probes outside report_lock.
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "out"
            repo = Path(tmp) / "demo"
            repo.mkdir()
            target = scan.Target("demo", "repo", str(repo), components=1)
            locked = [False]
            lock_events: list[tuple[str, bool]] = []

            @contextlib.contextmanager
            def spy_lock(folder: Path):
                locked[0] = True
                try:
                    yield
                finally:
                    locked[0] = False

            def spy_version(cmd, **kwargs):
                lock_events.append((cmd[0], locked[0]))
                return "1.0"

            def spy_overview(**kwargs):
                lock_events.append(("overview", locked[0]))
                return {"projects": []}

            brew_spy = mock.Mock(return_value=set())

            argv = [
                "scan.py",
                "--out",
                str(out),
                "--only",
                "repos",
                "--target",
                str(repo),
            ]
            with (
                mock.patch("sys.argv", argv),
                mock.patch.multiple(
                    scan,
                    require=lambda tool: None,
                    run=lambda cmd, **kw: subprocess.CompletedProcess(cmd, 0, "", ""),
                    load_kev=lambda **kw: set(),
                    _tool_version=spy_version,
                    discover_repos=lambda dev_root: [target],
                    scan=lambda t, **kw: scan.Result(t),
                    load_decision_memory=lambda: [],
                    brew_outdated_formulae=brew_spy,
                    build_projects_overview=spy_overview,
                    report_lock=spy_lock,
                ),
            ):
                scan.main()
            brew_spy.assert_called_once_with()
            # All tool version probes and overview ran outside report_lock
            self.assertTrue(all(not held for _, held in lock_events), lock_events)
            # gitleaks version probed exactly once
            self.assertEqual(sum(1 for name, _ in lock_events if name == "gitleaks"), 1)

            # With --skip-overview, build_projects_overview is never called
            brew_spy = mock.Mock(side_effect=AssertionError("brew should be skipped"))
            overview_spy = mock.Mock(
                side_effect=AssertionError("overview should be skipped")
            )
            with (
                mock.patch("sys.argv", argv + ["--offline", "--skip-overview"]),
                mock.patch.multiple(
                    scan,
                    require=lambda tool: None,
                    load_kev=lambda **kw: set(),
                    _tool_version=lambda *a, **k: "1.0",
                    discover_repos=lambda dev_root: [target],
                    scan=lambda t, **kw: scan.Result(t),
                    load_decision_memory=lambda: [],
                    brew_outdated_formulae=brew_spy,
                    build_projects_overview=overview_spy,
                ),
            ):
                scan.main()
            overview_spy.assert_not_called()
            brew_spy.assert_not_called()
            decisions = json.loads((out / "decisions.json").read_text())
            self.assertIsNone(decisions["projects"])

    def test_autopilot_passes_skip_overview_to_scan(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            out = root / "out"
            out.mkdir()
            seen_cmds: list[list[str]] = []

            def fake_scan(cmd: list[str], timeout: int) -> None:
                seen_cmds.append(cmd)

            nothing = mock.Mock(return_value=[])
            with (
                mock.patch.multiple(
                    autopilot,
                    STATE_PATH=root / "state.json",
                    PROGRESS_PATH=root / "progress.json",
                    GUEST_WORKTREE_DIR=root / "wts",
                    run_scan=fake_scan,
                    build_projects_overview=mock.Mock(return_value={"projects": []}),
                    run_merge=mock.Mock(return_value=([], {})),
                    run_auto=mock.Mock(return_value=([], [])),
                    run_watch=nothing,
                    run_upstream=nothing,
                    run_global_tools=nothing,
                    run_toolchain_eol=nothing,
                    run_actions=nothing,
                    run_client_reports=nothing,
                    notify=mock.Mock(),
                ),
                mock.patch.object(prepare, "run_prepare", nothing),
            ):
                autopilot.run(apply=False, skip_scan=False, offline=True, out_dir=out)
            self.assertEqual(len(seen_cmds), 1)
            self.assertIn("--skip-overview", seen_cmds[0])


if __name__ == "__main__":
    unittest.main()
