"""Unit tests for security/services.py."""

from __future__ import annotations

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import services


class ServicesTest(unittest.TestCase):
    def test_only_empty_dictionaries_are_hidden_from_services(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            home = Path(root)
            agents = home / "Library/LaunchAgents"
            agents.mkdir(parents=True)
            empty = agents / "com.google.keystone.agent.plist"
            empty.write_bytes(plistlib.dumps({}))
            (agents / "broken.plist").write_bytes(b"not a plist")
            (agents / "real.plist").write_bytes(plistlib.dumps({"Label": "real"}))
            scan = [
                i for i in services.collect_persistence(home) if i.scope == "user-agent"
            ]
            visible = [
                i
                for i in services.collect_persistence(home, include_empty=False)
                if i.scope == "user-agent"
            ]
            self.assertEqual(len(scan), 3)
            self.assertTrue(next(i.sha256 for i in scan if i.path == str(empty)))
            self.assertCountEqual([i.label for i in visible], ["broken", "real"])
            self.assertEqual(plistlib.loads(empty.read_bytes()), {})

    def test_helpers_share_a_group_but_keep_their_paths_and_actions(self) -> None:
        home = Path.home()
        jobs = [
            services.PersistenceItem(
                "user-agent",
                label,
                str(home / "Library/LaunchAgents" / f"{label}.plist"),
                "/bin/sh -c true",
                True,
                False,
                "",
            )
            for label in ["local.sjel.one", "local.sjel.two", "org.example.other"]
        ]
        with (
            patch.object(services, "_collect_brew_services", return_value=[]),
            patch.object(services, "_collect_docker_containers", return_value=[]),
        ):
            rows = services._build_service_items(
                jobs, [], {j.label: (None, 0) for j in jobs}, home
            )
        self.assertEqual([r.helper_group for r in rows], ["sh", "sh", ""])
        self.assertEqual(len({r.id for r in rows}), len(jobs))
        self.assertEqual([r.stop_action.target for r in rows], [j.path for j in jobs])

    def test_classify_host_exposure(self) -> None:
        self.assertEqual(services.classify_host_exposure("127.0.0.1"), "loopback")
        self.assertEqual(services.classify_host_exposure("::1"), "loopback")
        self.assertEqual(services.classify_host_exposure("[::1]"), "loopback")
        self.assertEqual(services.classify_host_exposure("100.64.0.7"), "tailscale")
        self.assertEqual(services.classify_host_exposure("*"), "lan")
        self.assertEqual(services.classify_host_exposure("0.0.0.0"), "lan")
        self.assertEqual(services.classify_host_exposure("192.168.1.10"), "lan")

    def test_parse_lsof_sockets_filters_outbound_and_unbound(self) -> None:
        tcp_out = "\n".join(
            [
                "COMMAND   PID USER   FD   TYPE DEVICE SIZE/OFF NODE NAME",
                "ControlCe 679 user   10u  IPv4 0x1    0t0      TCP *:7000 (LISTEN)",
                "ControlCe 679 user   11u  IPv6 0x2    0t0      TCP *:7000 (LISTEN)",
                "intercept 1892 user   4u  IPv4 0x3    0t0      TCP 127.0.0.1:19222 (LISTEN)",
                "intercept 1892 user   6u  IPv4 0x4    0t0      TCP 100.64.0.7:19222 (LISTEN)",
            ]
        )
        rows = services.parse_lsof_sockets(tcp_out, "TCP")
        # Duplicate *:7000 on IPv4/IPv6 collapses to one endpoint for PID 679
        self.assertEqual(len(rows), 3)
        exposures = {(pid, ep.port): ep.exposure for pid, _, _, ep in rows}
        self.assertEqual(exposures[(679, 7000)], "lan")
        self.assertEqual(exposures[(1892, 19222)], "tailscale")

        udp_out = "\n".join(
            [
                "COMMAND   PID USER   FD   TYPE DEVICE SIZE/OFF NODE NAME",
                "sharingd  707 user    4u  IPv4 0x1    0t0      UDP *:*",
                "sharingd  707 user   10u  IPv6 0x2    0t0      UDP *:55533",
                "Google   18523 user  28u  IPv6 0x3    0t0      UDP [::1]:59511->[::2]:443",
                "Google   18523 user  87u  IPv4 0x4    0t0      UDP *:5353",
            ]
        )
        udp_rows = services.parse_lsof_sockets(udp_out, "UDP")
        self.assertEqual(
            [(pid, ep.port) for pid, _, _, ep in udp_rows],
            [(707, 55533), (18523, 5353)],
        )

    def test_classify_process(self) -> None:
        self.assertEqual(
            services._classify_process(
                "uv",
                "/opt/homebrew/bin/uv run /Users/x/Developer/sjel/security/autopilot.py",
            ),
            "sjel",
        )
        self.assertEqual(
            services._classify_process(
                "ControlCenter",
                "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter",
            ),
            "macos",
        )
        self.assertEqual(
            services._classify_process("bun", "/opt/homebrew/bin/bun run dev"),
            "dev",
        )
        self.assertEqual(
            services._classify_process(
                "interceptor-daemon",
                "/Library/Application Support/Interceptor/interceptor-daemon",
            ),
            "third-party",
        )

    def test_stop_target_refuses_protected_and_invalid_inputs(self) -> None:
        self.assertFalse(services.stop_target("process", "1")["ok"])
        self.assertFalse(services.stop_target("process", "not-a-pid")["ok"])
        self.assertFalse(
            services.stop_target(
                "launchagent-bootout", "/Library/LaunchDaemons/foo.plist"
            )["ok"]
        )
        self.assertFalse(services.stop_target("brew-stop", "bad;rm -rf /")["ok"])
        self.assertFalse(services.stop_target("unknown", "x")["ok"])


if __name__ == "__main__":
    unittest.main()


class RunningTest(unittest.TestCase):
    STATS = "\n".join(
        [
            "    1     0  9000   0.1 4-04:00:00 /sbin/launchd",
            "  100     1 204800   1.5 1-02:03:04 /Users/me/.opencode/bin/opencode",
            "  200     1 51200   0.0    05:00 /Applications/Google Chrome.app/Contents/Frameworks/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper",
            "  201     1 102400   2.0    05:00 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            "  300     1  3000   0.0 03:00:00 /bin/zsh",
            "  301   300 900000  50.0 03:00:00 /opt/homebrew/bin/bun",
            "  302   300  1000   0.0    01:00 /bin/sleep",
        ]
    )
    ARGS = "\n".join(
        [
            "  100     1 /Users/me/.opencode/bin/opencode serve --service",
            "  300 /bin/zsh -c source /Users/me/.claude/shell-snapshots/snapshot-zsh-1.sh && bun serve.ts",
            "  301 bun serve.ts --port 3000",
        ]
    )

    def rows(self) -> dict[int, services.ProcessRow]:
        return services.parse_ps_table(self.STATS, self.ARGS)

    def test_parse_etime(self) -> None:
        self.assertEqual(services.parse_etime("05:00"), 300)
        self.assertEqual(services.parse_etime("03:00:00"), 10800)
        self.assertEqual(services.parse_etime("1-02:03:04"), 93784)

    def test_parse_ps_table_joins_args(self) -> None:
        rows = self.rows()
        self.assertEqual(rows[301].args, "bun serve.ts --port 3000")
        self.assertEqual(
            rows[201].args, rows[201].exe
        )  # no args row: falls back to the program
        self.assertEqual(rows[100].rss_kb, 204800)

    def test_summarize_apps_groups_bundle_helpers(self) -> None:
        apps = {a.app: a for a in services.summarize_apps(self.rows())}
        self.assertEqual(apps["Google Chrome"].processes, 2)
        self.assertEqual(apps["Google Chrome"].memory_mb, 150)
        self.assertEqual(next(iter(apps)), "bun")  # largest first

    def test_find_attention_flags_deleted_programs_and_old_agent_children(self) -> None:
        original = services._process_cwd
        services._process_cwd = lambda pid: "/Users/me/Developer/app"
        try:
            items = services.find_attention(
                self.rows(), exists=lambda path: ".opencode" not in path
            )
        finally:
            services._process_cwd = original
        found = {i.pid: i for i in items}
        self.assertEqual(
            set(found), {100, 301}
        )  # sleep is too young, launchd is protected
        self.assertEqual(found[100].reason, "deleted-program")
        self.assertEqual(found[301].reason, "agent-started")
        self.assertIn("a Claude Code shell", found[301].explanation)
        self.assertEqual(found[301].stop_action.expected_name, "bun")

    def test_find_attention_skips_self(self) -> None:
        items = services.find_attention(
            self.rows(), exists=lambda path: False, self_pid=100
        )
        self.assertNotIn(100, {i.pid for i in items})

    def test_process_cwds_batches_lsof_in_one_call(self) -> None:
        lsof_out = "p10\nfcwd\nn/Users/me/Developer/a\np20\nfcwd\nn/tmp\n"
        with patch.object(
            services,
            "_run",
            return_value=subprocess.CompletedProcess([], 0, lsof_out, ""),
        ) as run_mock:
            cwds = services._process_cwds([10, 20, 0])
        self.assertEqual(cwds, {10: "/Users/me/Developer/a", 20: "/tmp"})
        run_mock.assert_called_once_with(
            ["lsof", "-a", "-p", "10,20", "-d", "cwd", "-Fn"], timeout=5
        )
        self.assertEqual(services._process_cwds([]), {})

    def test_readable_empty_store_never_requests_automation(self) -> None:
        with (
            patch.object(services, "collect_btm_persistence", return_value=[]),
            patch.object(services, "_run") as run,
        ):
            self.assertEqual(services._login_items(), ([], ""))
            run.assert_not_called()

    def test_system_events_preserves_names_and_paths_and_offers_settings(self) -> None:
        result = subprocess.CompletedProcess(
            [],
            0,
            '[{"name":"Example, Inc.","path":"/Applications/Example, Inc.app"}]',
            "",
        )
        with (
            patch.object(services, "collect_btm_persistence", return_value=None),
            patch.object(services, "_run", return_value=result) as run,
            patch.object(services, "_collect_brew_services", return_value=[]),
            patch.object(services, "_collect_docker_containers", return_value=[]),
        ):
            items, note = services._login_items()
            self.assertIn("Open at Login", note)
            self.assertEqual(run.call_args.args[0][0], "/usr/bin/osascript")
            rows = services._build_service_items([], items, {}, Path.home())
        self.assertEqual([row.label for row in rows], ["Example, Inc."])
        self.assertEqual(rows[0].path, "/Applications/Example, Inc.app")
        self.assertEqual(rows[0].stop_action.kind, "open-settings")
        self.assertEqual(rows[0].stop_action.target, services.LOGIN_ITEMS_SETTINGS)
        self.assertFalse(rows[0].stop_action.destructive)

    def test_open_at_login_empty_denied_timeout_and_invalid_output(self) -> None:
        for code, output, error, expected in [
            (0, "[]", "", "Open at Login"),
            (1, "", "Not authorized (-1743)", "Automation"),
            (1, "", "timed out", "Could not read"),
            (0, "invalid", "", "Could not read"),
            (0, "[{}]", "", "Could not read"),
        ]:
            with (
                self.subTest(output=output, error=error),
                patch.object(services, "collect_btm_persistence", return_value=None),
                patch.object(
                    services,
                    "_run",
                    return_value=subprocess.CompletedProcess([], code, output, error),
                ),
            ):
                items, note = services._login_items()
                self.assertEqual(items, [])
                self.assertIn(expected, note)

    def test_collect_snapshot_runs_collectors_and_assembles_summary(self) -> None:
        empty = subprocess.CompletedProcess([], 0, "", "")
        with (
            patch.object(services, "_run", return_value=empty),
            patch.object(services, "_parse_launchctl_list", return_value={}),
            patch.object(services, "collect_persistence", return_value=[]),
            patch.object(services, "collect_btm_persistence", return_value=None),
            patch.object(
                services,
                "collect_running",
                return_value={
                    "processes": 2,
                    "memory_mb": 100,
                    "apps": [],
                    "attention": [],
                },
            ),
            patch.object(services, "_collect_brew_services", return_value=[]),
            patch.object(services, "_collect_docker_containers", return_value=[]),
        ):
            snap = services.collect_snapshot()
        self.assertEqual(snap["summary"]["listening_processes"], 0)
        self.assertEqual(snap["summary"]["background_services"], 0)
        self.assertEqual(snap["running"]["processes"], 2)
        self.assertEqual(snap["login_items"]["settings"], services.LOGIN_ITEMS_SETTINGS)
        self.assertIn("Could not read", snap["login_items"]["note"])
        self.assertIn(snap["login_items"]["note"], services._format_text(snap))
