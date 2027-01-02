import os
import plistlib
import shlex
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from normalize import FOLDER, LAUNCH_AGENT, normalize


class LaunchAgentTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.home = Path(scratch.name).resolve()
        self.env = {**os.environ, "HOME": str(self.home)}
        self.env.pop("SJEL_VAULT", None)
        self.script = Path(__file__).with_name("normalize.py").resolve()
        self.plist = self.home / "Library/LaunchAgents" / f"{LAUNCH_AGENT}.plist"

    def cli(self, *args, check=True):
        return subprocess.run(
            [sys.executable, str(self.script), *args],
            cwd=self.home,
            env=self.env,
            check=check,
            text=True,
            capture_output=True,
            timeout=15,
        )

    def test_generated_agent_runs_against_the_vault_it_watches(self):
        vault = self.home / "Different vault's $Reels"
        watched = vault / FOLDER
        watched.mkdir(parents=True)
        note = watched / "test.md"
        original = "My title\n\nMy own note: save this for later.\n[Reel](https://www.instagram.com/reel/test/?igsh=test)\n"
        note.write_text(original, encoding="utf-8")
        self.env["SJEL_VAULT"] = str(self.home / "unused")

        result = self.cli("--vault", vault.name, "--write-launch-agent")
        self.assertEqual(result.stdout.strip(), str(self.plist))
        agent = plistlib.loads(self.plist.read_bytes())
        self.assertEqual(agent["WatchPaths"], [str(watched)])
        self.assertEqual(note.read_text(encoding="utf-8"), original)
        # The agent waits until the phone has written the note. This test does not need to.
        program = agent["ProgramArguments"]
        waiting = [part for part in program if part.startswith("/bin/sleep 5; ")]
        self.assertEqual(len(waiting), 1)
        command = waiting[0].removeprefix("/bin/sleep 5; ")
        self.assertEqual(command, 'exec /usr/bin/python3 -I "$@"')
        if sys.platform != "darwin":
            command = command.replace("/usr/bin/python3", shlex.quote(sys.executable))
        program[program.index(waiting[0])] = command
        subprocess.run(
            program,
            env=self.env,
            cwd="/",
            check=True,
            capture_output=True,
            timeout=15,
        )
        normalized = note.read_text(encoding="utf-8")
        self.assertIn('source: "https://www.instagram.com/reel/test/"', normalized)
        self.assertIn(
            'reel_note: "My title My own note: save this for later."', normalized
        )
        self.assertTrue(normalized.endswith(original))
        self.assertIsNone(normalize(note, write=True))

    def test_backfills_short_preview_without_overwriting_source_or_note(self):
        note = self.home / "capture.md"
        body = '\nTitle\n\nComment with "quotes".\n[Reel](https://www.instagram.com/reel/second/)\n'
        front = (
            "---\ntype: reel\nsource: https://www.instagram.com/reel/original/\n---\n"
        )
        note.write_text(front + body)
        self.assertIsNotNone(normalize(note, write=True))
        updated = note.read_text()
        self.assertIn("source: https://www.instagram.com/reel/original/\n", updated)
        self.assertIn("reel_note: ", updated)
        self.assertTrue(updated.endswith(body))
        self.assertIsNone(normalize(note, write=True))

    def test_generation_uses_the_env_override_and_rejects_missing_inbox(self):
        vault = self.home / "Fixture vault"
        self.env["SJEL_VAULT"] = str(vault)
        self.assertEqual(self.cli("--write-launch-agent", check=False).returncode, 1)
        self.assertFalse(self.plist.exists())

        watched = vault / FOLDER
        watched.mkdir(parents=True)
        self.cli("--write-launch-agent")
        self.assertEqual(
            plistlib.loads(self.plist.read_bytes())["WatchPaths"], [str(watched)]
        )
        # Only an agent that asked for it writes to the web app.
        for given in ([], ["--reading"]):
            self.cli("--write-launch-agent", *given)
            program = plistlib.loads(self.plist.read_bytes())["ProgramArguments"]
            self.assertEqual(program[-1] == "--reading", bool(given))


if __name__ == "__main__":
    unittest.main()
