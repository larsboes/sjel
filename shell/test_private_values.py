"""Tests for shell/private-values. Each test runs the script with HOME set to a temporary folder."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parent / "private-values"


class PrivateValuesTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.local = self.home / ".config/sjel"
        self.drive = self.home / "Library/Mobile Documents/com~apple~CloudDocs"
        self.copy = self.drive / "Sjel/Private values"
        self.local.mkdir(parents=True)
        self.drive.mkdir(parents=True)

    def run_script(self, action):
        return subprocess.run(
            [str(SCRIPT), action],
            env=os.environ
            | {"HOME": str(self.home), "PATH": f"{self.home}/bin:{os.environ['PATH']}"},
            capture_output=True,
            text=True,
        )

    def test_save_then_restore_on_a_new_mac(self):
        (self.local / "rail.json").write_text('{"a": 1}')
        self.assertEqual(self.run_script("status").returncode, 1)
        self.assertEqual(self.run_script("save").returncode, 0)
        self.assertEqual(self.run_script("status").returncode, 0)
        self.assertEqual([p.name for p in self.copy.iterdir()], ["rail.json"])
        self.assertEqual((self.copy / "rail.json").stat().st_mode & 0o777, 0o600)

        (self.local / "rail.json").unlink()
        self.assertEqual(self.run_script("save").returncode, 0)
        self.assertTrue((self.copy / "rail.json").exists())
        self.assertEqual(self.run_script("restore").returncode, 0)
        self.assertEqual((self.local / "rail.json").read_text(), '{"a": 1}')

    def test_a_new_file_is_copied_but_no_key_link_or_folder(self):
        (self.local / "new-tool.json").write_text("{}")
        (self.local / "my-password").write_text("x")
        (self.local / "link").symlink_to("/etc/hosts")
        (self.local / "folder").mkdir()
        result = self.run_script("save")
        self.assertEqual(result.returncode, 1)
        self.assertIn("looks like a key", result.stdout)
        self.assertEqual([p.name for p in self.copy.iterdir()], ["new-tool.json"])

    def test_off_stops_the_copy_and_on_starts_it(self):
        (self.local / "rail.json").write_text("{}")
        self.assertEqual(self.run_script("off").returncode, 0)
        self.assertEqual(self.run_script("save").returncode, 0)
        self.assertFalse(self.copy.exists())
        self.assertEqual(self.run_script("on").returncode, 0)
        self.assertEqual(self.run_script("save").returncode, 0)
        self.assertTrue((self.copy / "rail.json").exists())

    def test_another_folder_and_left_out_files(self):
        other = self.home / "other"
        options = {"folder": "~/other", "exclude": ["settings-copy.json", "b.json"]}
        (self.local / "settings-copy.json").write_text(json.dumps(options))
        for name in ("a.json", "b.json"):
            (self.local / name).write_text("{}")
        self.assertEqual(self.run_script("save").returncode, 1)
        other.mkdir()
        self.assertEqual(self.run_script("save").returncode, 0)
        self.assertEqual([p.name for p in other.iterdir()], ["a.json"])
        self.assertFalse(self.copy.exists())

    def fake_ssh(self, script):
        """An ssh that runs the command in the folder `server`, or does what the script says."""
        (self.home / "bin").mkdir(exist_ok=True)
        (self.home / "server").mkdir(exist_ok=True)
        ssh = self.home / "bin/ssh"
        ssh.write_text(f"#!/bin/sh\n{script}\n")
        ssh.chmod(0o755)
        (self.local / "settings-copy.json").write_text('{"send": ["box:.config/sjel"]}')

    def test_save_also_sends_the_files_to_another_computer(self):
        self.fake_ssh('cd "$HOME/server" && for last; do :; done; exec sh -c "$last"')
        (self.local / "rail.json").write_text('{"a": 1}')
        (self.local / "my-password").write_text("x")
        self.run_script("save")
        there = self.home / "server/.config/sjel"
        self.assertEqual([p.name for p in there.iterdir()], ["rail.json"])
        self.assertEqual((there / "rail.json").stat().st_mode & 0o777, 0o600)
        self.assertEqual(there.stat().st_mode & 0o777, 0o700)
        (self.local / "rail.json").write_text('{"a": 2}')
        self.run_script("save")
        self.assertEqual((there / "rail.json").read_text(), '{"a": 2}')

    def test_no_answer_is_no_failure_but_a_refusal_is(self):
        (self.local / "rail.json").write_text("{}")
        for code, expected in ((255, 0), (1, 1)):
            self.fake_ssh(f"exit {code}")
            self.assertEqual(self.run_script("save").returncode, expected)
        self.assertTrue((self.copy / "rail.json").exists())

    def test_wrong_options_copy_nothing(self):
        (self.local / "rail.json").write_text("{}")
        for wrong in (
            '{"enabled": "no"}',
            '{"folder": "relative"}',
            '{"other": 1}',
            '{"send": ["-oProxyCommand=x:y"]}',
            '{"send": ["no-folder"]}',
        ):
            (self.local / "settings-copy.json").write_text(wrong)
            self.assertEqual(self.run_script("save").returncode, 1)
        self.assertFalse(self.copy.exists())

    def test_restore_keeps_a_different_file(self):
        (self.local / "gitconfig").write_text("[user]\n")
        self.assertEqual(self.run_script("save").returncode, 0)
        (self.local / "gitconfig").write_text("[user]\nname = New\n")
        self.assertEqual(self.run_script("restore").returncode, 1)
        self.assertIn("New", (self.local / "gitconfig").read_text())

    def test_a_damaged_file_does_not_replace_the_copy(self):
        (self.local / "apps.json").write_text('{"a": 1}')
        self.assertEqual(self.run_script("save").returncode, 0)
        for damaged in ("", "{"):
            (self.local / "apps.json").write_text(damaged)
            self.assertEqual(self.run_script("save").returncode, 1)
            self.assertEqual((self.copy / "apps.json").read_text(), '{"a": 1}')

    def test_fails_without_icloud_drive(self):
        self.drive.rmdir()
        self.assertEqual(self.run_script("save").returncode, 1)
        self.assertFalse(self.drive.exists())


if __name__ == "__main__":
    unittest.main()
