import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import snapshots

TOOLS = Path(__file__).resolve().parent
SAMPLES = {
    "Notes/Example.md": b"# Synthetic restore fixture\n",
    "Docs/Example.pdf": b"%PDF-1.7 synthetic byte fixture\n",
    "Media/Example.mov": bytes(range(256)) * 8,
}


class RestoreTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.source = self.root / "live"
        self.snapshots = self.root / "snapshots"
        self.restore = self.root / "restored"
        for relative, contents in SAMPLES.items():
            file = self.source / relative
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(contents)
        self.env = {
            **os.environ,
            "SJEL_VAULT": str(self.source),
            "DEST": str(self.snapshots),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "XDG_STATE_HOME": str(self.root / "state"),
        }
        result = self.run_backup()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.latest = self.snapshots / "latest"
        self.assertTrue(self.latest.is_symlink())

    def run_backup(self, *args):
        return subprocess.run(
            ["/bin/sh", TOOLS / "backup.sh", *args],
            env=self.env,
            capture_output=True,
            text=True,
        )

    def test_homelab_requires_mount_and_complete_snapshot(self):
        finance = self.root / "finance"
        config = self.root / "destination.json"
        config.write_text(
            '{"host":"node.invalid","mount":"/disk","label":"example","path":"/disk/vault"}'
        )
        with (
            patch.dict(os.environ, self.env),
            patch("snapshots.CONFIG", config),
            patch("snapshots.FINANCE", finance),
            patch("snapshots.RECORDS", self.root / "records"),
            patch("snapshots.INVITATIONS", self.root / "invitations"),
            patch("snapshots.PRIVATE_REPOSITORY", self.root / "private"),
            patch("snapshots.OLD_REPOSITORIES", self.root / "old"),
            patch("snapshots.DOCUMENTS", self.root / "documents"),
            patch("snapshots.subprocess.run") as run,
            patch("snapshots.restic") as restic,
        ):
            with self.assertRaisesRegex(ValueError, "missing finance data"):
                snapshots.homelab(self.source, "backup", False)
            run.assert_not_called()
            finance.mkdir()
            (finance / "2026.csv").touch()
            run.side_effect = subprocess.CalledProcessError(1, ["ssh"])
            with self.assertRaises(subprocess.CalledProcessError):
                snapshots.homelab(self.source, "backup", False)
            restic.assert_not_called()
            self.assertEqual(
                run.call_args.args[0][-2:],
                [
                    "node.invalid",
                    "test -d /disk/vault && "
                    'test "$(findmnt -rn -t ext4 -T /disk -o LABEL)" = example',
                ],
            )
            run.side_effect = None
            restic.side_effect = subprocess.CalledProcessError(3, ["restic"])
            with self.assertRaises(subprocess.CalledProcessError):
                snapshots.homelab(self.source, "backup", False)
            key = Path.home() / ".local/state/sjel" / snapshots.repository()
            completed = snapshots.receipt_path(key, "completed")
            self.assertFalse(completed.exists())
            restic.side_effect = None
            restic.return_value = {"snapshot_id": "fixture", "total_files_processed": 3}
            snapshots.homelab(self.source, "backup", False)
            self.assertIn("fixture", completed.read_text())
            self.assertEqual(
                restic.call_args.args[-3:],
                (str(self.source), str(finance), str(snapshots.PRIVATE_VALUES)),
            )
            snapshots.RECORDS.mkdir()
            snapshots.homelab(self.source, "backup", False)
            self.assertEqual(restic.call_args.args[-1], str(snapshots.RECORDS))
            snapshots.INVITATIONS.mkdir()
            snapshots.homelab(self.source, "backup", False)
            self.assertEqual(
                restic.call_args.args[-2:],
                (str(snapshots.RECORDS), str(snapshots.INVITATIONS)),
            )
            snapshots.PRIVATE_REPOSITORY.mkdir()
            snapshots.OLD_REPOSITORIES.mkdir()
            snapshots.homelab(self.source, "backup", False)
            self.assertEqual(
                restic.call_args.args[-2:],
                (str(snapshots.PRIVATE_REPOSITORY), str(snapshots.OLD_REPOSITORIES)),
            )
            snapshots.DOCUMENTS.mkdir()
            snapshots.homelab(self.source, "backup", False)
            self.assertEqual(restic.call_args.args[-1], str(snapshots.DOCUMENTS))
            restic.reset_mock()
            for broken in (
                "{}",
                '{"host":"a","mount":"/disk","label":"x","path":"/other"}',
                '{"host":"-oProxyCommand=x","mount":"/d","label":"x","path":"/d/v"}',
            ):
                config.write_text(broken)
                with self.assertRaises(ValueError):
                    snapshots.homelab(self.source, "backup", False)
            config.unlink()
            with self.assertRaises(FileNotFoundError):
                snapshots.homelab(self.source, "backup", False)
            restic.assert_not_called()

    def test_retry_and_interrupted_copy(self):
        first = self.latest.resolve()
        note = "Notes/Example.md"
        before = (self.source / note).stat()
        revision = b"x" * len(SAMPLES[note])
        (self.source / note).write_bytes(revision)
        os.utime(self.source / note, ns=(before.st_atime_ns, before.st_mtime_ns))
        self.assertEqual(self.run_backup().returncode, 0)
        second = self.latest.resolve()
        self.assertNotEqual(first, second)
        self.assertEqual((first / note).read_bytes(), SAMPLES[note])
        self.assertEqual((second / note).read_bytes(), revision)
        stub = self.root / "rsync"
        stub.write_text("#!/bin/sh\nkill -TERM $$\n")
        stub.chmod(0o700)
        self.env["PATH"] = str(self.root) + ":" + self.env["PATH"]
        self.assertNotEqual(self.run_backup().returncode, 0)
        self.assertEqual(self.latest.resolve(), second)
        self.assertEqual(self.verify(note).returncode, 0)
        status = self.run_backup("status").stdout
        self.assertIn("failed", status)
        self.assertIn(second.name, status)
        self.assertIn("1 selected files verified", status)

    def test_overlapping_runs_and_offline_status(self):
        jobs = [
            subprocess.Popen(
                ["/bin/sh", TOOLS / "backup.sh"],
                env=self.env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            for _ in range(2)
        ]
        published = []
        for job in jobs:
            output, error = job.communicate(timeout=20)
            self.assertEqual(job.returncode, 0, error)
            published.append(Path(output.strip().removeprefix("vault-backup: ")))
        self.assertNotEqual(*published)
        self.assertIn(self.latest.resolve(), published)
        for folder in published:
            self.assertEqual(
                (folder / "Notes/Example.md").read_bytes(), SAMPLES["Notes/Example.md"]
            )

        # Move the destination's parent aside to simulate an unplugged volume.
        volume = self.root / "Volume"
        volume.mkdir()
        self.env["DEST"] = str(volume / "vault")
        self.assertEqual(self.run_backup().returncode, 0)
        volume.rename(self.root / "offline")
        self.assertEqual(self.run_backup().returncode, 0)
        status = self.run_backup("status").stdout
        self.assertIn("destination unavailable; skipped", status)
        self.assertIn("(unavailable)", status)
        self.assertIn("Last verified restore: no recorded evidence", status)

    def verify(self, *paths, destination=None):
        return subprocess.run(
            [
                sys.executable,
                TOOLS / "verify-restore.py",
                self.source,
                self.latest,
                destination or self.restore,
                *paths,
            ],
            env=self.env,
            capture_output=True,
            text=True,
        )

    def test_runs_existing_snapshot_and_restores_three_verified_files(self):
        result = self.verify(*SAMPLES)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("verified 3 restored files", result.stdout)
        for path, contents in SAMPLES.items():
            self.assertEqual((self.restore / path).read_bytes(), contents)
            self.assertEqual((self.source / path).read_bytes(), contents)
        self.assertNotEqual(self.verify(*SAMPLES).returncode, 0)

    def test_wrong_snapshot_or_protected_or_unsafe_path_never_restores(self):
        (self.source / "Notes/Example.md").write_text("changed\n")
        result = self.verify("Notes/Example.md")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("differs from the current source", result.stderr)
        for path in ("Areas/Identity/fixture.pdf", "../escape.pdf"):
            result = self.verify(path)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Use admitted paths", result.stderr)
        alias = self.source / "alias.pdf"
        alias.symlink_to(self.source / "Docs/Example.pdf")
        result = self.verify("alias.pdf")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("symlink", result.stderr)
        self.assertFalse(self.restore.exists())


if __name__ == "__main__":
    unittest.main()
