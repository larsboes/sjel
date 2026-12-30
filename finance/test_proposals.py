"""Synthetic checks for `finance propose` and `finance proposals`."""

import argparse
import json
import os
import stat
import tempfile
import tomllib
import unittest
from datetime import date
from pathlib import Path
from unittest import mock

import changes
import finance
import proposals
from ledger_store import load_vault_ledger
from test_edit import FOOD, GUIDE, ROWS, RULES
from ledger_store import apply_ledger_import
from test_integrity import cli
from test_targets import ACCOUNTS, ACME

TODAY = date(2026, 4, 30)
CLASS = {"op": "instrument", "isin": ACME, "class": "equity", "ter_pct": "0"}
SPLIT = {"op": "targets", "targets": {"equity": "70", "bonds": "30"}}


class Proposals(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.dir = self.root / "Ledger"
        self.dir.mkdir()
        env = {
            "SJEL_FINANCE_BACKUPS": str(self.root / "backups"),
            "SJEL_FINANCE_DATA": str(self.dir),
            "SJEL_VAULT": str(self.root / "vault"),
        }
        patch = mock.patch.dict(os.environ, env)
        patch.start()
        self.addCleanup(patch.stop)
        apply_ledger_import(self.dir, ROWS)
        for name, content in (("rules.toml", RULES), ("guide.toml", GUIDE), ("accounts.toml", ACCOUNTS)):  # fmt: skip
            (self.dir / name).write_text(content)
        self.files = proposals.Files(self.dir, self.dir / "accounts.toml", self.dir / "guide.toml")  # fmt: skip

    def given(self, *ops, read=("accounts.toml",), **more):
        versions = {name: self.files.version(name) for name in read}
        return {"by": "Example agent", "reason": "The name says it.", "read": versions, "changes": list(ops)} | more  # fmt: skip

    def propose(self, *ops, **more):
        return proposals.propose(self.given(*ops, **more), self.files, TODAY)

    def content(self):
        return {p.name: p.read_bytes() for p in self.dir.iterdir() if p.is_file()}

    def waiting(self):
        return proposals.listing(self.files, TODAY)["proposals"]

    def test_a_proposal_changes_nothing_until_the_owner_accepts(self):
        before = self.content()
        entry = self.propose(CLASS)
        self.assertEqual(self.content(), before)
        self.assertEqual(entry["state"], "waiting")
        self.assertEqual(entry["title"], "Describe a security")
        self.assertEqual(
            [(r["label"], r["before"], r["after"], r["unit"]) for r in entry["preview"]],
            [("Acme: class", None, "equity", "text"), ("Acme: yearly cost", None, "0", "pct")],
        )  # fmt: skip
        self.assertEqual(self.waiting(), [entry])
        path = self.files.path(entry["id"])
        self.assertEqual(stat.S_IMODE(path.parent.stat().st_mode), 0o700)

        result = proposals.accept(entry["id"], entry["seen"], self.files, TODAY)
        saved = tomllib.loads((self.dir / "accounts.toml").read_text())
        self.assertEqual(
            saved["instruments"], [{"isin": ACME, "class": "equity", "ter_pct": 0}]
        )
        self.assertEqual(self.waiting(), [])

        # One undo brings back the file and the proposal, which fits again.
        changes.undo(result["change_id"])
        self.assertEqual(self.content(), before)
        self.assertEqual(self.waiting(), [entry])

    def test_accept_refuses_a_file_that_changed(self):
        first, second = self.propose(CLASS), self.propose(CLASS | {"class": "shares"})
        proposals.accept(first["id"], first["seen"], self.files, TODAY)
        before = self.content()
        with self.assertRaisesRegex(ValueError, "accounts.toml changed after"):
            proposals.accept(second["id"], second["seen"], self.files, TODAY)
        self.assertEqual(self.content(), before)
        (left,) = self.waiting()
        self.assertEqual((left["state"], left["preview"]), ("outdated", []))
        self.assertIn("accounts.toml", left["problem"])

    def test_accept_refuses_a_proposal_that_changed_after_the_preview(self):
        entry = self.propose(CLASS)
        path = self.files.path(entry["id"])
        path.write_text(path.read_text().replace("equity", "bonds"))
        with self.assertRaisesRegex(ValueError, "changed after you saw it"):
            proposals.accept(entry["id"], entry["seen"], self.files, TODAY)

    def test_accept_without_a_preview_needs_a_terminal(self):
        entry = self.propose(CLASS)
        before = self.content()
        self.assertEqual(cli("proposals", "accept", entry["id"]), (2, None))
        self.assertEqual(self.content(), before)
        status, report = cli("proposals", "accept", entry["id"], "--seen", entry["seen"])  # fmt: skip
        self.assertEqual(status, 0)
        self.assertIsNotNone(report["change_id"])

    def test_target_weights_create_the_policy(self):
        self.assertEqual(self.files.version("policy.toml"), proposals.NONE)
        entry = self.propose(SPLIT, read=("policy.toml",))
        self.assertEqual(
            [(r["label"], r["before"], r["after"]) for r in entry["preview"]],
            [("Target for equity", None, "70"), ("Target for bonds", None, "30")],
        )
        proposals.accept(entry["id"], entry["seen"], self.files, TODAY)
        self.assertEqual(
            (self.dir / "policy.toml").read_text(),
            "[targets]\nequity = 70\nbonds = 30\n",
        )

    def test_a_category_rule_shows_what_it_would_sort(self):
        op = {"op": "category", "id": "id-1", "category": FOOD, "scope": "merchant"}
        read = ("2025.csv", "2026.csv", "rules.toml")
        entry = self.propose(op, read=read)
        (row,) = entry["preview"]
        self.assertEqual((row["unit"], row["after"], row["count"]), ("category", FOOD, 2))  # fmt: skip
        proposals.accept(entry["id"], entry["seen"], self.files, TODAY)
        rows = {r.source_id: r.category for r in load_vault_ledger(self.dir)}
        self.assertEqual((rows["id-1"], rows["id-2"]), (FOOD, FOOD))
        self.assertEqual(changes.history()[0]["kind"], "proposal")

    def test_reject_removes_it_and_undo_brings_it_back(self):
        entry = self.propose(CLASS)
        report = proposals.reject(entry["id"], self.files)
        self.assertEqual(self.waiting(), [])
        changes.undo(report["change_id"])
        self.assertEqual(self.waiting(), [entry])

    def test_propose_checks_the_input(self):
        given = self.given(CLASS)
        for bad, message in [
            (given | {"extra": 1}, "unknown fields"),
            ({k: v for k, v in given.items() if k != "reason"}, "missing fields"),
            (given | {"reason": " "}, "nonempty"),
            (given | {"reason": "x" * 601}, "at most 600"),
            (given | {"read": {}}, "read must map"),
            (given | {"read": {"accounts.toml": "old"}}, "changed after"),
            (given | {"read": {"../x": "none"}}, "changed after"),
            (self.given(CLASS, read=("guide.toml",)), "also touches accounts.toml"),
            (given | {"changes": [{"op": "buy"}]}, "op must be one of"),
            (given | {"changes": []}, "at least one"),
            (given | {"changes": [CLASS] * 101}, "at most 100"),
        ]:
            with self.subTest(message), self.assertRaisesRegex(ValueError, message):
                proposals.propose(bad, self.files, TODAY)
        self.assertEqual(self.waiting(), [])

    def test_a_proposal_without_an_effect_is_refused(self):
        entry = self.propose(CLASS)
        proposals.accept(entry["id"], entry["seen"], self.files, TODAY)
        with self.assertRaisesRegex(ValueError, "already hold"):
            self.propose(CLASS)

    def test_ids_and_foreign_files_are_harmless(self):
        for bad in ("../accounts", "a/b", "", "x" * 65):
            with self.assertRaisesRegex(ValueError, "not the ID"):
                self.files.path(bad)
        self.files.folder.mkdir()
        (self.files.folder / "broken.json").write_text("{")
        (self.files.folder / "link.json").symlink_to(self.dir / "accounts.toml")
        (entry,) = self.waiting()
        self.assertEqual((entry["id"], entry["state"]), ("broken", "broken"))
        self.assertIn("not valid JSON", entry["problem"])
        proposals.reject("broken", self.files)
        self.assertEqual(self.waiting(), [])

    def test_the_commands_agree(self):
        path = self.root / "proposal.json"
        status, versions = cli("proposals", "versions")
        self.assertEqual((status, versions["policy.toml"]), (0, "none"))
        given = self.given(CLASS) | {"read": {"accounts.toml": versions["accounts.toml"]}}  # fmt: skip
        path.write_text(json.dumps(given))
        status, entry = cli("propose", "--input", path)
        self.assertEqual(status, 0)
        self.assertEqual(cli("proposals", "list"), (0, {"proposals": [entry]}))
        self.assertEqual(cli("proposals", "reject", entry["id"])[0], 0)
        self.assertIsInstance(finance.build_parser(), argparse.ArgumentParser)
