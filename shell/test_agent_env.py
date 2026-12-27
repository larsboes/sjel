"""Tests for shell/agent-env with a stub `security` on PATH. The real keychain is not touched."""

import os
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("agent-env")

STUB = textwrap.dedent("""\
    #!/usr/bin/env python3
    import json, shlex, sys
    from pathlib import Path
    store = Path(__file__).with_name("store.json")
    data = json.loads(store.read_text()) if store.exists() else {}
    args = shlex.split(sys.stdin.read()) if sys.argv[1] == "-i" else sys.argv[1:]
    opt = {args[i]: args[i + 1] for i in range(1, len(args) - 1) if args[i] in ("-s", "-a", "-X")}
    key = opt["-s"] + "/" + opt["-a"]
    if args[0] == "add-generic-password":
        data[key] = bytes.fromhex(opt["-X"]).decode()
    elif args[0] == "find-generic-password":
        if key not in data:
            sys.exit(44)
        print(data[key])
    elif args[0] == "delete-generic-password":
        data.pop(key, None)
    store.write_text(json.dumps(data))
""")


class AgentEnvTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        stub = self.tmp / "security"
        stub.write_text(STUB)
        stub.chmod(0o755)
        self.env = dict(
            os.environ,
            PATH=f"{self.tmp}:{os.environ['PATH']}",
            SJEL_KEYS_SECURITY=str(stub),
            SJEL_AGENT_ENV_SERVICE="test-service",
            SJEL_AGENT_ENV_NAMES=str(self.tmp / "names"),
        )

    def run_tool(self, *args):
        return subprocess.run(
            [str(SCRIPT), *args],
            env=self.env,
            capture_output=True,
            text=True,
            check=True,
        )

    def test_import_then_load_round_trips_values(self):
        source = self.tmp / "vars"
        source.write_text(
            "# comment\n\nexport ALPHA=one\nBETA=\"two words\"\nGAMMA='it''s'\nDELTA=a=b\nnot a line\n"
        )
        self.run_tool("import", str(source))
        self.assertEqual(
            self.run_tool("list").stdout.split(), ["ALPHA", "BETA", "DELTA", "GAMMA"]
        )
        script = (
            self.run_tool("load").stdout
            + 'printf "%s|%s|%s|%s" "$ALPHA" "$BETA" "$GAMMA" "$DELTA"'
        )
        out = subprocess.run(
            ["zsh", "-fc", script], capture_output=True, text=True, check=True
        ).stdout
        self.assertEqual(out, "one|two words|it''s|a=b")

    def test_remove_and_missing_item(self):
        source = self.tmp / "vars"
        source.write_text("ALPHA=1\nBETA=2\n")
        self.run_tool("import", str(source))
        self.run_tool("remove", "ALPHA")
        self.assertEqual(self.run_tool("list").stdout.split(), ["BETA"])
        (self.tmp / "names").write_text("BETA\nGONE\n")
        result = self.run_tool("load")
        self.assertIn("export BETA=2", result.stdout)
        self.assertIn("GONE is not in the keychain", result.stderr)


if __name__ == "__main__":
    unittest.main()
