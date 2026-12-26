from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import compare


class PairAuditTest(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.roots = {side: self.root / side for side in compare.SIDES}
        self.roots["snapshot"] = self.root / "Backup" / "regular"
        for root in self.roots.values():
            root.mkdir(parents=True)

    def row(self, label="fixture", name="file.bin", **changes):
        return {"id": label, **dict.fromkeys(compare.SIDES, name), **changes}

    def put(self, side, relative, content):
        path = self.roots[side] / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        return path

    def cli(self, rows, **override):
        args = [sys.executable, compare.__file__]
        for side, path in (self.roots | override).items():
            args.extend((f"--{side}", str(path)))
        return subprocess.run(
            args, input=json.dumps(rows), capture_output=True, text=True, check=False
        )

    def test_real_cli_reports_two_byte_checks_and_missing_without_content(self):
        for side in compare.SIDES:
            self.put(side, "name-not-for-report.bin", b"unpublished contents")
            self.put(side, "different.bin", side.encode())
        result = self.cli(
            [
                self.row("exact", "name-not-for-report.bin"),
                self.row("difference", "different.bin"),
                self.row(
                    "missing", "name-not-for-report.bin", snapshot="not backed.bin"
                ),
            ]
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertNotIn("name-not-for-report", result.stdout)
        self.assertNotIn("unpublished", result.stdout)
        expected = [
            {
                "id": "exact",
                "status": "checked",
                "sourceVault": "identical",
                "vaultSnapshot": "identical",
            },
            {
                "id": "difference",
                "status": "checked",
                "sourceVault": "different",
                "vaultSnapshot": "different",
            },
            {
                "id": "missing",
                "status": "unavailable",
                "side": "snapshot",
                "reason": "missing-or-unreadable",
            },
        ]
        self.assertEqual(
            json.loads(result.stdout),
            {"counts": {"checked": 2, "unavailable": 1}, "pairs": expected},
        )
        self.assertEqual(
            self.cli([self.row("difference", "different.bin")]).returncode, 0
        )

    def test_blocks_snapshot_placeholder_and_restricted_path_before_reading_any_payload(
        self,
    ):
        self.put("source", "file.bin", b"plain")
        self.put("vault", "file.bin", b"plain")
        self.put("snapshot", "file.bin", b"plain")
        dataless = self.put("snapshot", "offline.bin", b"dataless fixture")
        gate = self.put(
            "source", "nested/_Credentials/fixture.bin", b"synthetic secret"
        )
        alias = self.roots["source"] / "alias"
        alias.symlink_to(gate.parent, target_is_directory=True)
        blocked_rows = [
            (
                self.row(source="nested/_Credentials/fixture.bin"),
                "blocked",
                "source",
                "excluded-path",
            ),
            (self.row(source="alias/fixture.bin"), "blocked", "source", "symlink"),
            (
                self.row(snapshot=".offline.icloud"),
                "blocked",
                "snapshot",
                "excluded-path",
            ),
            (self.row(snapshot="offline.bin"), "blocked", "snapshot", "placeholder"),
            (
                self.row(snapshot="Backups/something.bin"),
                "blocked",
                "snapshot",
                "excluded-path",
            ),
            (
                self.row(snapshot="not here.bin"),
                "unavailable",
                "snapshot",
                "missing-or-unreadable",
            ),
        ]
        with (
            patch(
                "compare.fingerprint",
                side_effect=AssertionError("unapproved payload read"),
            ),
            patch(
                "compare.os.scandir", side_effect=AssertionError("unexpected tree walk")
            ),
            patch(
                "compare.is_dataless",
                side_effect=lambda info: info.st_ino == dataless.stat().st_ino,
            ),
        ):
            for row, status, side, reason in blocked_rows:
                with self.subTest(reason=reason):
                    self.assertEqual(
                        compare.compare(self.roots, row),
                        {
                            "id": "fixture",
                            "status": status,
                            "side": side,
                            "reason": reason,
                        },
                    )

    def test_refuses_ambiguous_manifests_and_aliased_or_reused_roots(self):
        for rows in (
            [self.row(source="../out")],
            [self.row(vault="/tmp/a")],
            [self.row(), self.row()],
            [self.row(snapshot="a//b")],
            [self.row(source="a/\ud800")],
            [self.row(extra="field")],
        ):
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                compare.manifest(BytesIO(json.dumps(rows).encode()))
        with self.assertRaises(ValueError):
            compare.manifest(
                BytesIO(
                    b'[{"id":"a","id":"b","source":"f","vault":"f","snapshot":"f"}]'
                )
            )
        alias = self.root / "fake-backup"
        alias.symlink_to(self.roots["vault"], target_is_directory=True)
        for snap in (alias, self.roots["vault"]):
            self.assertEqual(self.cli([self.row()], snapshot=snap).returncode, 2)

    def test_markdown_reports_body_evidence_not_byte_identity(self):
        path = "version.md"
        self.put(
            "source", path, b"---\ntitle: Old\n---\nRead [[Other#part|the same text]]."
        )
        for side in ("vault", "snapshot"):
            self.put(side, path, b"---\ntitle: New\n---\nRead the same text.")
        result = compare.compare(self.roots, self.row(name=path))
        self.assertEqual(result["sourceVault"], "different")
        self.assertEqual(result["vaultSnapshot"], "identical")
        self.assertEqual(
            result["reading"],
            {
                "format": "markdown",
                "relation": "sameNormalizedBody",
                "tokenSimilarity": 1.0,
            },
        )
        self.assertEqual(
            compare.markdown_evidence("two words", "more than two words")["relation"],
            "sourceContainedInVault",
        )
        self.assertEqual(
            compare.markdown_evidence(
                "A sentence ends here", "A sentence ends elsewhere"
            )["tokenSimilarity"],
            0.75,
        )

    def test_pdf_reuses_cross_root_scanner_and_filters_private_data_from_receipt(self):
        for side in compare.SIDES:
            self.put(side, "doc.pdf", b"fixture" + side.encode())
        row = self.row(name="doc.pdf")
        response = {
            "checked": 1,
            "skipped": 0,
            "sourcePages": 2,
            "unverifiedSourcePages": [],
            "documents": [
                {
                    "path": "private.pdf",
                    "relation": "partialOverlap",
                    "pages": 1,
                    "unsharedPages": [],
                }
            ],
            "pages": [
                {"sourcePages": [1], "matches": [{"path": "private.pdf", "page": 1}]}
            ],
        }
        scanner = self.root / "vault-scan"
        with patch(
            "compare.subprocess.run",
            return_value=subprocess.CompletedProcess([], 0, json.dumps(response)),
        ) as run:
            result = compare.compare(self.roots, row, scanner)
        self.assertEqual(run.call_args.args[0], [scanner, "--pages"])
        self.assertEqual(
            json.loads(run.call_args.kwargs["input"]),
            {
                "root": str(self.roots["source"]),
                "candidateRoot": str(self.roots["vault"]),
                "source": "doc.pdf",
                "candidates": ["doc.pdf"],
            },
        )
        self.assertEqual(result["sourceVault"], "different")
        self.assertEqual(
            result["reading"],
            {
                "format": "pdf",
                "relation": "partialOverlap",
                "sourcePages": 2,
                "matchedSourcePages": [1],
                "unverifiedSourcePages": [],
                "vaultPages": 1,
                "unsharedVaultPages": [],
            },
        )
        with patch(
            "compare.subprocess.run",
            side_effect=subprocess.CalledProcessError(
                1, [], stderr="private tool error"
            ),
        ):
            result = compare.compare(self.roots, row, scanner)
        self.assertEqual(
            result["reading"],
            {"format": "pdf", "relation": "unavailable", "reason": "scanner-failed"},
        )

    def test_files_replaced_during_pdf_audit_do_not_get_a_valid_byte_result(self):
        for side in compare.SIDES:
            self.put(side, "doc.pdf", side.encode())

        def change_snapshot(*_args, **_kwargs):
            self.put("snapshot", "doc.pdf", b"replaced while comparing")
            return {"format": "pdf", "relation": "noExactPageMatch"}

        with patch("compare.pdf_evidence", side_effect=change_snapshot):
            result = compare.compare(self.roots, self.row(name="doc.pdf"))
        self.assertEqual(
            result,
            {
                "id": "fixture",
                "status": "unavailable",
                "side": "snapshot",
                "reason": "input-changed",
            },
        )

    def test_extensionless_pdf_source_must_match_its_content_address(self):
        body = b"admitted fixture"
        name = sha256(body).hexdigest()
        self.put("source", name, body)
        self.put("source", "0" * len(name), body)
        for side in ("vault", "snapshot"):
            self.put(side, "named.pdf", b"other fixture")
        with patch(
            "compare.pdf_evidence",
            return_value={"format": "pdf", "relation": "noExactPageMatch"},
        ) as render:
            valid = compare.compare(self.roots, self.row(name="named.pdf", source=name))
            self.assertEqual(valid["reading"]["relation"], "noExactPageMatch")
            self.assertTrue(render.call_args.kwargs["source_is_blob"])
            invalid = compare.compare(
                self.roots, self.row(name="named.pdf", source="0" * len(name))
            )
            self.assertEqual(invalid["reading"]["reason"], "unrecognized-source-format")
            self.assertEqual(render.call_count, 1)


if __name__ == "__main__":
    unittest.main()
