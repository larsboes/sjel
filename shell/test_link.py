"""Tests for shell/link. Each test runs the script with HOME set to a temporary folder."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

LINK = Path(__file__).resolve().parent / "link"
SOURCE = LINK.parent / "home"
SSH_EXAMPLE = LINK.parent / "ssh-hosts.example"


def run(home, *args):
    env = os.environ | {"HOME": str(home)}
    return subprocess.run([str(LINK), *args], env=env, capture_output=True, text=True)


class LinkTest(unittest.TestCase):
    def setUp(self):
        self.home = Path(tempfile.mkdtemp())

    def test_links_missing_targets_and_check_passes(self):
        self.assertEqual(run(self.home, "--check").returncode, 1)
        self.assertEqual(run(self.home).returncode, 0)
        target = self.home / ".config/bat/config"
        self.assertEqual(target.resolve(), SOURCE / "config/bat/config")
        self.assertEqual(run(self.home, "--check").returncode, 0)

    def test_leaves_private_values_alone(self):
        self.assertEqual(run(self.home).returncode, 0)
        private = self.home / ".config/sjel"
        self.assertFalse(private.exists())
        private.mkdir()
        (private / "ssh-hosts").write_text("Host mine\n")
        self.assertEqual(run(self.home).returncode, 0)
        self.assertEqual(run(self.home, "--check").returncode, 0)
        self.assertEqual((private / "ssh-hosts").read_text(), "Host mine\n")
        self.assertFalse((private / "ssh-hosts").is_symlink())

    @unittest.skipUnless(sys.platform == "darwin", "requires Apple's UseKeychain")
    def test_ssh_aliases_use_local_keys_and_only_relay_on_request(self):
        def resolve(alias):
            lines = subprocess.check_output(
                ["/usr/bin/ssh", "-G", "-T", "-F", SSH_EXAMPLE, alias], text=True
            ).splitlines()
            self.assertEqual(sum(s.startswith("identityfile ") for s in lines), 1)
            options = dict(line.split(" ", 1) for line in lines if " " in line)
            self.assertNotIn("identityagent", options)
            self.assertEqual(options["identitiesonly"], "yes")
            self.assertEqual(options["forwardagent"], "no")
            return options

        direct = resolve("example-nas")
        relay = resolve("example-nas-via-pi")
        pi = resolve("example-pi")
        for host in (pi, direct, relay):
            self.assertIn(host["stricthostkeychecking"], ("true", "yes"))
            self.assertEqual(host["userknownhostsfile"], pi["userknownhostsfile"])
        for field in ("hostname", "user", "identityfile"):
            self.assertEqual(direct[field], relay[field])
        self.assertEqual(relay["proxyjump"], "example-pi")
        self.assertNotIn("proxyjump", direct)
        self.assertNotIn("proxyjump", pi)
        self.assertEqual(
            len({h["identityfile"] for h in (pi, direct, resolve("example-laptop"))}), 3
        )

    def test_git_identity_comes_from_the_private_file(self):
        self.assertEqual(run(self.home).returncode, 0)

        def identity():
            env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
            env |= {"HOME": str(self.home), "GIT_CONFIG_NOSYSTEM": "1"}
            env.pop("XDG_CONFIG_HOME", None)
            env.pop("EMAIL", None)
            return subprocess.run(
                ["git", "var", "GIT_AUTHOR_IDENT"],
                cwd=self.home,
                env=env,
                capture_output=True,
                text=True,
            )

        self.assertNotEqual(identity().returncode, 0)
        (self.home / ".config/sjel").mkdir()
        (self.home / ".config/sjel/gitconfig").write_text(
            "[user]\n\tname = Test\n\temail = t@example.invalid\n"
        )
        self.assertIn("Test <t@example.invalid>", identity().stdout)

    def test_replaces_identical_file(self):
        target = self.home / ".zshenv"
        target.write_bytes((SOURCE / "zshenv").read_bytes())
        self.assertEqual(run(self.home).returncode, 0)
        self.assertTrue(target.is_symlink())

    def test_keeps_different_file(self):
        target = self.home / ".zshenv"
        target.write_text("local change\n")
        result = run(self.home)
        self.assertEqual(result.returncode, 1)
        self.assertIn("conflict", result.stdout)
        self.assertEqual(target.read_text(), "local change\n")


if __name__ == "__main__":
    unittest.main()
