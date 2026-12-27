"""Tests for shell/keys with a stub of `security`. The real keychain is not touched."""

import json
import os
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("keys")
STUB = textwrap.dedent("""\
    #!/usr/bin/env python3
    import json, shlex, sys
    from pathlib import Path
    here = Path(__file__).parent
    with (here / "calls").open("a") as calls:
        calls.write(json.dumps(sys.argv[1:]) + "\\n")
    store = here / "store.json"
    data = json.loads(store.read_text()) if store.exists() else {}
    args = shlex.split(sys.stdin.read()) if sys.argv[1] == "-i" else sys.argv[1:]
    opt = {a: args[i + 1] for i, a in enumerate(args[:-1]) if a in ("-s", "-a", "-X")}
    hits = [k for k in data if k.split("|")[0] == opt["-s"] and opt.get("-a", k.split("|")[1]) == k.split("|")[1]]
    if (here / "broken").exists() and args[0].startswith("add"):
        sys.exit("unknown command " + opt["-X"])
    if args[0] == "add-generic-password":
        data[opt["-s"] + "|" + opt["-a"]] = bytes.fromhex(opt["-X"]).decode()
    elif not hits:
        sys.exit(44)
    elif args[0] == "delete-generic-password":
        del data[hits[0]]
    else:
        print('    "mdat"<timedate>=0x32  "20260102030405Z\\\\000"')
    store.write_text(json.dumps(data))
""")


class KeysTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.tmp = Path(folder.name)
        stub = self.tmp / "security"
        stub.write_text(STUB)
        stub.chmod(0o755)
        self.settings = os.environ | {
            "SJEL_KEYS_SECURITY": str(stub),
            "SJEL_AGENT_ENV_SERVICE": "test-service",
            "SJEL_AGENT_ENV_NAMES": str(self.tmp / "names"),
            "USER": "someone",
        }

    def keys(self, *args, value=""):
        return subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            env=self.settings,
            input=value,
            capture_output=True,
            text=True,
        )

    def stored(self):
        store = self.tmp / "store.json"
        return json.loads(store.read_text()) if store.exists() else {}

    def row(self, key):
        found = json.loads(self.keys("list", "--json").stdout)
        return next((r for r in found if r["id"] == key), None)

    def test_a_variable_is_saved_listed_and_removed(self):
        value = "a \"quoted\" $value 'x' ü"
        self.assertEqual(self.keys("set", "SAMPLE", value=value + "\n").returncode, 0)
        self.assertEqual(self.stored(), {"test-service|SAMPLE": value})
        self.assertEqual((self.tmp / "names").read_text(), "SAMPLE\n")
        self.assertEqual(self.row("SAMPLE")["saved_on"], "2026-01-02")
        self.assertEqual(self.keys("remove", "SAMPLE").returncode, 0)
        self.assertEqual((self.stored(), self.row("SAMPLE")), ({}, None))

    def test_no_output_and_no_argument_ever_holds_the_value(self):
        shown = [self.keys("set", "SAMPLE", value="sesame"), self.keys("list")]
        (self.tmp / "broken").touch()
        failed = self.keys("set", "SAMPLE", value="sesame")
        self.assertEqual(failed.returncode, 1)
        text = "".join(r.stdout + r.stderr for r in [*shown, failed])
        text += (self.tmp / "calls").read_text()
        for form in ("sesame", b"sesame".hex()):
            self.assertNotIn(form, text)

    def test_a_tool_key_can_need_an_account(self):
        self.assertIn("ING login name", self.keys("set", "fints-ing", value="x").stderr)
        done = self.keys("set", "fints-ing", "--account", "me", value="x")
        self.assertEqual(done.returncode, 0)
        self.assertEqual(self.stored(), {"sjel-fints-ing|me": "x"})
        self.assertTrue(self.row("fints-ing")["saved"])

    def test_the_backup_key_is_saved_once_and_then_stays(self):
        self.assertEqual(self.keys("set", "vault-backup", value="one").returncode, 0)
        for args in (("set", "vault-backup"), ("remove", "vault-backup")):
            self.assertEqual(self.keys(*args, value="two").returncode, 1)
        self.assertEqual(
            self.stored(), {"local.sjel.vault-backup.restic|someone": "one"}
        )

    def test_refuses_what_the_keychain_tool_would_cut_or_misread(self):
        for value in ("", "two\nlines", "x" * 1501):
            self.assertEqual(self.keys("set", "SAMPLE", value=value).returncode, 1)
        self.assertEqual(self.keys("set", "no-such-key", value="x").returncode, 1)
        odd = self.keys("set", "fints-ing", "--account", 'a" -s "b', value="x")
        self.assertEqual((odd.returncode, self.stored()), (1, {}))


if __name__ == "__main__":
    unittest.main()
