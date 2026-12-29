"""web/unlock-node with stand-ins for `ssh` and `security`. The phrase and the node are invented."""

import tempfile
import unittest
from pathlib import Path
from subprocess import CompletedProcess
from unittest import mock

from test_scripts import load

tool = load("unlock-node")


class Node:
    """A node with a locked storage, and the keychain of the Mac."""

    def __init__(self):
        self.boot, self.is_open, self.away = "boot-1", False, False
        self.phrase, self.fits = "invented", True
        self.commands: list[list[str]] = []

    def run(self, command, input="", **_):
        self.commands.append(command)

        def done(code=0, out="", err=""):
            return CompletedProcess(command, code, out, err)

        if command[0] == "security":
            if command[1] == "delete-generic-password":
                self.phrase = None
            return done(0, f"{self.phrase}\n") if self.phrase else done(44)
        if self.away:
            return done(255)
        what = command[-1]
        if "sjel-data status" in what:
            word = "unlocked, 1M of 1G used" if self.is_open else "locked"
            return done(0, f"{self.boot}\nStorage: {word}\nApp: inactive\n")
        if "cryptsetup" in what and not (self.fits and input == self.phrase):
            return done(2, err="No key available with this passphrase.")
        if "sjel-data unlock" in what:
            self.is_open = True
        return done()

    def restart(self):
        self.boot, self.is_open = "boot-2", False


class UnlockTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.node = Node()
        for patch in (
            mock.patch.object(tool, "SEEN", Path(folder.name) / "seen"),
            mock.patch.object(tool.subprocess, "run", self.node.run),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def test_opens_after_each_restart(self):
        self.assertIn("Unlocked", tool.unlock("node"))
        self.assertEqual(tool.unlock("node"), "")
        self.node.restart()
        self.assertIn("Unlocked", tool.unlock("node"))
        self.assertTrue(self.node.is_open)

    def test_a_storage_locked_by_hand_stays_locked(self):
        self.node.is_open = True
        tool.unlock("node")
        self.node.is_open = False
        self.assertEqual(tool.unlock("node"), "")
        self.assertFalse(self.node.is_open)

    def test_the_phrase_is_never_an_argument(self):
        tool.unlock("node")
        self.assertFalse([c for c in self.node.commands if "invented" in " ".join(c)])

    def test_a_wrong_or_missing_phrase_fails_and_is_tried_again(self):
        self.node.fits = False
        with self.assertRaisesRegex(tool.Failed, "No key available"):
            tool.unlock("node")
        self.assertEqual(tool.seen(), "")
        self.node.phrase = None
        with self.assertRaisesRegex(tool.Failed, "--setup"):
            tool.unlock("node")

    def test_a_node_that_is_away_is_no_failure_of_the_job(self):
        self.node.away = True
        with (
            mock.patch.object(tool, "node_name", return_value="node"),
            mock.patch("sys.argv", ["unlock-node"]),
        ):
            self.assertEqual(tool.main(), 0)

    def test_remove_takes_it_from_the_node_and_the_mac(self):
        tool.remove("node")
        self.assertTrue(any("luksRemoveKey" in c[-1] for c in self.node.commands))
        self.assertIsNone(self.node.phrase)


if __name__ == "__main__":
    unittest.main()
