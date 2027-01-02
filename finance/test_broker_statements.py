import json
import tempfile
import unittest
from datetime import date, datetime
from pathlib import Path
from unittest.mock import Mock, patch

import broker_statements as statements
from broker_daily import write


class Statements(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.ledger = self.root / "Ledger"
        self.today = date(2030, 3, 5)
        self.recipient = statements.recipient_hash("Example Person")
        self.row = [
            "Scalable Capital",
            "Broker",
            "Monatlicher Kontoauszug",
            "05. März 2030",
        ]
        self.old = [*self.row[:3], "28. Feb. 2030"]

    def test_require_the_recipient_and_a_plausible_issue_date(self):
        text = "Scalable Capital\nExample Person    Datum 02.03.2030\nKontoauszug"
        kind = statements.document(self.row)
        self.assertEqual(
            statements.issue_date(text, self.recipient, self.today, *kind),
            date(2030, 3, 2),
        )
        for bad in ("Person", "Scalable", "Kontoauszug", "02.03.2030"):
            with self.assertRaises(ValueError):
                statements.issue_date(
                    text.replace(bad, ""), self.recipient, self.today, *kind
                )
        self.assertIsNone(
            statements.document([self.row[0], "Tagesgeld", *self.row[2:]])
        )

    def test_collect_keeps_older_year_files_and_files_new_copies_by_institution(self):
        old = self.root / "2029/Statements/Scalable/2029-12-31 Statement.pdf"
        old.parent.mkdir(parents=True)
        old.write_bytes(b"first")
        for content in [b"first", b"second"]:
            statements.file_pdf(
                self.ledger, content, self.today, "Scalable", "Statement"
            )
        new = self.root / "Statements/Scalable/2030-03-05 Scalable Statement.pdf"
        self.assertCountEqual(statements.originals(self.ledger), [old, new])
        self.assertEqual(new.read_bytes(), b"second")
        self.assertEqual(old.read_bytes(), b"first")
        summary = statements.statement_summary(self.ledger)
        self.assertEqual((summary["count"], summary["latest"]), (2, "2030-03-05"))

    def test_duplicates_and_corrected_statements(self):
        for content in [b"first", b"first", b"correction", b"correction"]:
            statements.file_pdf(
                self.ledger, content, self.today, "Scalable", "Kontoauszug"
            )
        paths = list(statements.originals(self.ledger))
        self.assertEqual(
            sorted(p.read_bytes() for p in paths), [b"correction", b"first"]
        )
        self.assertEqual(paths[0].stat().st_mode & 0o777, 0o600)
        summary = statements.statement_summary(self.ledger)
        self.assertEqual(summary["count"], 2)
        self.assertEqual(summary["latest"], "2030-03-05")
        self.assertNotIn("Kontoauszug", json.dumps(summary))

    def test_overlap_does_not_repeat_downloads_or_advance_on_an_uncertain_click(self):
        status = {}
        page = Mock(
            side_effect=[
                {"rows": [self.row, self.old]},
                {"clicked": True},
                {"rows": [self.row, self.old]},
            ]
        )
        with (
            patch.object(statements, "DOWNLOADS", self.root),
            patch.object(statements, "downloaded") as download,
        ):
            for _ in range(2):
                result = statements.collect(
                    self.ledger,
                    self.today,
                    self.today,
                    self.recipient,
                    status,
                    Mock(),
                    page,
                )
                self.assertEqual(result, "saved")
            download.assert_called_once()
            self.assertEqual(status["checked"], self.today.isoformat())
            status = {}
            page.side_effect = [{"rows": [self.row, self.old]}, {"clicked": False}]
            self.assertEqual(
                statements.collect(
                    self.ledger,
                    self.today,
                    self.today,
                    self.recipient,
                    status,
                    Mock(),
                    page,
                ),
                "check",
            )
            self.assertIn("pending", status)
            self.assertNotIn("checked", status)

    def test_no_browser_on_other_ledgers_or_after_completed_and_uncertain_attempts(
        self,
    ):
        now = datetime(2030, 3, 5, 12)
        marker = self.root / "setting"
        marker.write_text(
            json.dumps({"since": self.today.isoformat(), "recipient": self.recipient})
        )
        with (
            patch.object(statements, "SETTING", marker),
            patch.object(statements, "mailbox") as mailbox,
        ):
            self.assertEqual(statements.sync_statements(self.ledger, now, write), "off")
            mailbox.assert_not_called()
            with patch.object(statements, "enabled", return_value=True):
                path = statements.state_path(self.ledger)
                path.parent.mkdir(parents=True)
                write(
                    path,
                    json.dumps({"checked": self.today.isoformat(), "state": "saved"}),
                )
                self.assertEqual(
                    statements.sync_statements(self.ledger, now, write), "saved"
                )
                write(path, json.dumps({"pending": "unknown", "state": "check"}))
                self.assertEqual(
                    statements.sync_statements(self.ledger, now, write), "check"
                )
                mailbox.assert_not_called()
                mailbox.return_value = "login"
                self.assertEqual(
                    statements.sync_statements(self.ledger, now, write, retry=True),
                    "login",
                )
                mailbox.assert_called_once()
