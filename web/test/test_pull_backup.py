"""web/pull-backup with a real Restic repository in a temporary folder. `ssh` and `sudo` are stand-ins that
run the command here, so nothing contacts a node. The passphrase and the data are invented."""

import json
import os
import shutil
import sqlite3
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime
from io import StringIO
from pathlib import Path
from unittest import mock

from test_scripts import load

PASSPHRASE = "invented for this test"
STAND_INS = {
    # ssh [-o OPTION]... <node> <command>
    "ssh": 'while [ "$1" = -o ]; do shift 2; done\nshift\nexec sh -c "$*"',
    "sudo": 'shift\nexec "$@"',
    "timeout": 'shift\nexec "$@"',
    # Checks the lock that the node's backup respects.
    "flock": 'test "$*" = "-s -w 3600 /run/sjel-web-backup.lock rsync $(shift 5; echo "$*")" || exit 9\n'
    'shift 4\nexec "$@"',
    "sjel-data": 'echo "$*" >> "$LOG"',
}


@unittest.skipUnless(shutil.which("restic") and shutil.which("rsync"), "needs restic")
class PullBackupTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Restic spends seconds on a new passphrase, so all tests copy one empty repository.
        folder = tempfile.TemporaryDirectory()
        cls.addClassCleanup(folder.cleanup)
        cls.empty = Path(folder.name) / "empty"
        subprocess.run(
            ["restic", "-q", "-r", str(cls.empty), "init"],
            check=True,
            capture_output=True,
            env=os.environ | {"RESTIC_PASSWORD": PASSPHRASE},
        )

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name).resolve()
        self.node, self.source = root / "node", root / "source"
        self.log = root / "log"
        self.source.mkdir()
        with sqlite3.connect(self.source / "sjel.sqlite") as db:
            db.execute("create table places (name text)")
            db.executemany("insert into places values (?)", [("A",), ("B",)])
        db.close()
        tools = root / "bin"
        tools.mkdir()
        for name, body in STAND_INS.items():
            (tools / name).write_text(f"#!/bin/sh\n{body}\n")
            (tools / name).chmod(0o755)
        change = mock.patch.dict(
            os.environ,
            {
                "PATH": f"{tools}:{os.environ['PATH']}",
                "LOG": str(self.log),
                "RESTIC_PASSWORD": PASSPHRASE,
                "RESTIC_CACHE_DIR": str(root / "cache"),
            },
        )
        change.start()
        self.addCleanup(change.stop)
        self.tool = load("pull-backup")
        (root / "web-url").write_text("https://node.example.ts.net:8443\n")
        self.home = root / "home/Web backup"
        self.copy = self.home / "restic"
        for name, value in (
            ("URL_FILE", root / "web-url"),
            ("HOME", self.home),
            ("REPOSITORY", str(self.node)),
        ):
            change = mock.patch.object(self.tool, name, value)
            change.start()
            self.addCleanup(change.stop)
        shutil.copytree(self.empty, self.node)
        self.backup()

    def restic(self, *args):
        subprocess.run(
            ["restic", "-q", "-r", str(self.node), *args],
            check=True,
            capture_output=True,
        )

    def backup(self):
        self.restic("backup", str(self.source))

    def main(self, *args):
        with redirect_stdout(StringIO()) as out, redirect_stderr(StringIO()) as err:
            code = self.tool.main(list(args))
        return code, out.getvalue() + err.getvalue()

    def data(self, repository):
        return sorted(p for p in (repository / "data").rglob("*") if p.is_file())

    def test_copy_and_restore_without_the_node(self):
        code, text = self.main()
        self.assertEqual(code, 0, text)
        self.assertEqual(self.log.read_text(), "backup-copied\n")
        self.assertEqual(self.home.stat().st_mode & 0o777, 0o700)
        shutil.rmtree(self.node)
        known = json.loads(self.main("--status", "--json")[1])
        made = [p.stat().st_mtime for p in (self.copy / "snapshots").iterdir()]
        self.assertEqual(
            [datetime.fromisoformat(at).timestamp() for at in known["runs"]],
            [int(at) for at in made],
        )
        self.assertGreaterEqual(known["checked"], known["runs"][-1])
        code, text = self.main("--test")
        self.assertEqual(code, 0, text)
        self.assertIn("1 tables, 2 rows", text)
        self.assertEqual(list(self.home.glob("test-*")), [])

    def test_a_recent_copy_is_not_made_again(self):
        self.main()
        self.log.unlink()
        self.assertEqual(self.main(), (0, ""))
        self.assertFalse(self.log.exists())
        self.assertEqual(self.main("--now")[0], 0)

    def test_a_file_that_the_node_deleted_stays(self):
        self.main()
        kept = self.data(self.copy)
        (self.source / "new").write_text("more")
        self.restic("forget", "latest", "--prune")
        self.backup()
        self.assertEqual(self.main("--now")[0], 0)
        self.assertLessEqual(set(kept), set(self.data(self.copy)))
        self.assertEqual(self.main("--test")[0], 0)

    def test_a_damaged_file_on_the_node_is_not_accepted(self):
        file = self.data(self.node)[0]
        file.chmod(0o600)
        good = file.read_bytes()
        file.write_bytes(good[:-1] + bytes([good[-1] ^ 1]))
        code, text = self.main()
        self.assertEqual(code, 1)
        self.assertIn("1 damaged files", text)
        self.assertFalse(self.log.exists())
        file.write_bytes(good)
        self.assertEqual(self.main()[0], 0)

    def test_a_damaged_file_here_is_replaced_after_a_stopped_copy(self):
        self.main()
        file = self.data(self.copy)[0]
        file.write_bytes(b"broken")
        self.tool.write_receipt(unchecked=1)
        self.assertEqual(self.main("--now")[0], 0)
        self.assertEqual(self.tool.damaged({file}), set())

    def test_another_repository_on_the_node_does_not_mix_with_the_copy(self):
        self.main()
        before = self.tool.files(self.copy)
        config = self.node / "config"
        config.chmod(0o600)
        config.write_bytes(b"another repository")
        self.log.unlink()
        code, text = self.main("--now")
        self.assertEqual(code, 1)
        self.assertIn("another backup repository", text)
        self.assertEqual(self.tool.files(self.copy), before)
        self.assertFalse(self.log.exists())


if __name__ == "__main__":
    unittest.main()
