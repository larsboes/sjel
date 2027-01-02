"""Tests for shell/check-personal and its Git hooks, in temporary folders."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SHELL = Path(__file__).resolve().parent


class CheckPersonalTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()

    def test_check_personal_names_the_place_and_not_the_value(self):
        settings = self.root / "home/.config/sjel"
        settings.mkdir(parents=True)
        (settings / "gitconfig").write_text("[user]\n\temail = someone@mail.example\n")
        apps = {"homelab": {"mac_url": "https://my-mac.example"}}
        (settings / "apps.json").write_text(json.dumps(apps))
        public = self.root / "public"
        public.mkdir()

        def check():
            return subprocess.run(
                [str(SHELL / "check-personal"), str(public)],
                env=os.environ | {"HOME": str(self.root / "home")},
                capture_output=True,
                text=True,
            )

        (public / "a.md").write_text("nothing here")
        self.assertEqual(check().returncode, 0)
        (public / "a.md").write_text("x\nask someone@mail.example")
        result = check()
        self.assertEqual(result.returncode, 1)
        self.assertIn("a.md:2: gitconfig", result.stdout)
        self.assertNotIn("someone", result.stdout)

        drive = {"folder_id": "invented-drive-id", "link_folders": ["~/plans/trips"]}
        (settings / "drive-publish.json").write_text(json.dumps(drive))
        (public / "a.md").write_text("Notes are in ~/plans/trips.")
        self.assertEqual(check().returncode, 0)
        (public / "a.md").write_text("invented-drive-id")
        self.assertIn("a.md:1: drive-publish.json", check().stdout)

    def repository(self):
        """A clone with the hooks, and a remote that has its first commit. Returns a function that runs Git there."""
        home = self.root / "home"
        settings = home / ".config/sjel"
        settings.mkdir(parents=True)
        (settings / "ssh-hosts").write_text("Host box\n  HostName secret-box.example\n")
        work = self.root / "work"
        shutil.copytree(SHELL / "hooks", work / "shell/hooks")
        shutil.copy2(SHELL / "check-personal", work / "shell")
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env |= {"HOME": str(home), "GIT_CONFIG_NOSYSTEM": "1"}

        def git(*args, **more):
            return subprocess.run(
                ["git", *args],
                cwd=work,
                env=env | more,
                capture_output=True,
                text=True,
            )

        subprocess.run(
            ["git", "init", "-q", "--bare", self.root / "remote"], check=True
        )
        git("init", "-q", "-b", "main")
        for key, value in {
            "user.name": "A",
            "user.email": "a@users.noreply.github.com",
            "core.hooksPath": "shell/hooks",
        }.items():
            git("config", key, value)
        git("remote", "add", "origin", str(self.root / "remote"))
        git("add", "-A")
        self.assertEqual(git("commit", "-qm", "First").returncode, 0)
        self.assertEqual(git("push", "-q", "origin", "main").returncode, 0)
        self.work = work
        return git

    def write(self, name, text):
        (self.work / name).parent.mkdir(exist_ok=True)
        (self.work / name).write_text(text)

    def test_the_commit_hook_stops_a_private_value(self):
        git = self.repository()
        self.write("docs/a.md", "ok\nsecret-box.example")
        git("add", "-A")
        # The staged text counts, not the file on the disk.
        self.write("docs/a.md", "clean")
        result = git("commit", "-m", "x")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("docs/a.md:2: ssh-hosts", result.stdout + result.stderr)
        self.assertNotIn("secret-box", result.stdout + result.stderr)
        git("add", "-A")
        self.assertEqual(git("commit", "-m", "x").returncode, 0)

    def test_the_push_hook_reads_every_new_commit(self):
        git = self.repository()
        settings = self.root / "home/.config/sjel/gitconfig"
        settings.write_text("[user]\n\temail = someone@mail.example\n")
        start = git("rev-parse", "HEAD").stdout.strip()

        def refused(expected):
            result = git("push", "origin", "main")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(expected, result.stdout + result.stderr)
            git("reset", "-q", "--hard", start)

        # A later commit removes the value, but the push would still publish it.
        self.write("a.md", "secret-box.example")
        git("add", "-A")
        git("commit", "-qm", "x", "--no-verify")
        git("rm", "-q", "a.md")
        git("commit", "-qm", "y")
        refused("a.md:1: ssh-hosts")
        git("commit", "-qm", "for secret-box.example", "--allow-empty")
        refused("message:1: ssh-hosts")
        mail = {"GIT_AUTHOR_EMAIL": "a@mail.example"}
        git("commit", "-qm", "x", "--allow-empty", **mail)
        refused("author: a mail address")
        name = {"GIT_AUTHOR_NAME": "secret-box.example"}
        git("commit", "-qm", "x", "--allow-empty", **name)
        refused("author:1: ssh-hosts")
        git("commit", "-qm", "ask someone@mail.example", "--allow-empty")
        refused("message:1: gitconfig")
        # Your own address is public as the author, but not in a message or a file.
        own = {"GIT_AUTHOR_EMAIL": "Someone@mail.example"}
        git("commit", "-qm", "x", "--allow-empty", **own)
        self.assertEqual(git("push", "-q", "origin", "main").returncode, 0)
        git("commit", "-qm", "x", "--allow-empty")
        self.assertEqual(git("push", "-q", "origin", "main").returncode, 0)

    def test_the_hook_stops_without_private_values(self):
        git = self.repository()
        (self.root / "home/.config/sjel/ssh-hosts").unlink()
        self.write("a.md", "x")
        git("add", "-A")
        self.assertNotEqual(git("commit", "-m", "x").returncode, 0)


if __name__ == "__main__":
    unittest.main()
