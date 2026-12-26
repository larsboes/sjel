"""Tests for shell/public-copy and shell/check-personal, in temporary folders."""

import importlib.util
from importlib.machinery import SourceFileLoader
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SHELL = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
LOADER = SourceFileLoader("public_copy", str(SHELL / "public-copy"))
copy = importlib.util.module_from_spec(
    importlib.util.spec_from_loader("public_copy", LOADER)
)
LOADER.exec_module(copy)


class PublicCopyTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()

    def test_only_listed_paths_are_copied(self):
        settings = {"public": ["rail", "LICENSE"], "never": ["rail/private.json"]}
        self.assertTrue(copy.exported("rail/README.md", settings, []))
        self.assertFalse(copy.exported("rail/private.json", settings, []))
        self.assertFalse(copy.exported("docs/Vision.md", settings, []))
        self.assertFalse(copy.exported("new-tool/a.py", settings, []))
        self.assertFalse(copy.exported("rail/rail.py", settings, ["finance"]))
        self.assertTrue(copy.exported("LICENSE", settings, ["finance"]))

    def test_a_link_that_cannot_open_becomes_text(self):
        (self.root / "here.md").write_text("x")
        file = self.root / "a.md"
        file.write_text(
            "[one](here.md#part) [`two`](gone.md) [three](https://private.example/x/y) "
            "[four](https://public.example) [five](#part)"
        )
        self.assertTrue(copy.unlink(file, ["https://private.example/x"]))
        self.assertEqual(
            file.read_text(),
            "[one](here.md#part) `two` three [four](https://public.example) [five](#part)",
        )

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


if __name__ == "__main__":
    unittest.main()
