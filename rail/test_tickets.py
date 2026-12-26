"""Offline unit tests for rail/tickets.py (ICS, DB text, Gmail MIME JSON, and TravelChangeReview format)."""

from __future__ import annotations

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import base64
import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import rail
import tickets


class TestTicketParsing(unittest.TestCase):
    def test_parse_ics_ticket_and_travel_change_review_format(self) -> None:
        ics = (
            "BEGIN:VCALENDAR\r\n"
            "BEGIN:VEVENT\r\n"
            "SUMMARY:ICE 572 Köln Hbf -> München Hbf\r\n"
            "DTSTART:20261218T081200\r\n"
            "DTEND:20261218T123400\r\n"
            "DESCRIPTION:Auftragsnummer: ABC123\\nWagen 24, Platz 61\\nSuper Sparpreis\r\n"
            "END:VEVENT\r\n"
            "END:VCALENDAR\r\n"
        )
        legs = tickets.parse_ics_tickets(ics)
        self.assertEqual(len(legs), 1)
        leg = legs[0]
        self.assertEqual(leg.train, "ICE 572")
        self.assertEqual(leg.origin, "Köln Hbf")
        self.assertEqual(leg.destination, "München Hbf")
        self.assertEqual(leg.departs_iso, "2026-12-18T08:12:00+01:00")
        self.assertEqual(leg.arrives_iso, "2026-12-18T12:34:00+01:00")
        self.assertEqual(leg.booking_ref, "ABC123")
        self.assertEqual(leg.coach_seat, "Coach 24 Seat 61")
        self.assertEqual(leg.fare_type, "Super Sparpreis")

        # Must match TravelChangeReview.swift strict 6-column table
        row = leg.to_markdown_row()
        self.assertEqual(len(row.strip("|").split("|")), 6)

    def test_parse_db_plain_text(self) -> None:
        text = (
            "Ihre Buchungsbestätigung vom 18.12.2026\n"
            "Auftragsnummer: XY9876\n"
            "ICE 614 | Köln Hbf → Hamburg Hbf | 09:10 - 13:15\n"
            "Wagen 7, Platz 42 · Sparpreis\n"
        )
        legs = tickets.parse_ticket_text(text)
        self.assertEqual(len(legs), 1)
        self.assertEqual(legs[0].train, "ICE 614")
        self.assertEqual(legs[0].origin, "Köln Hbf")
        self.assertEqual(legs[0].destination, "Hamburg Hbf")

        self.assertEqual(
            legs[0].to_markdown_row(),
            "| ICE 614 | Köln Hbf | Hamburg Hbf | 2026-12-18T09:10:00+01:00 | 2026-12-18T13:15:00+01:00 |  |",
        )
        self.assertEqual(legs[0].booking_ref, "XY9876")

    def test_rail_writes_no_trip_note_and_says_where_trips_are(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            note = Path(tmp) / "Trip.md"
            note.write_text("Old\n")
            ticket = Path(tmp) / "ticket.txt"
            ticket.write_text(
                "18.12.2026\nICE 572 | Köln Hbf -> München Hbf | 08:12 - 12:34\n"
            )
            for arguments in (
                [
                    "new",
                    "Weekend",
                    "--to",
                    "München Hbf",
                    "--date",
                    "2026-12-18",
                    "--write",
                ],
                ["import", str(ticket), "--trip", str(note), "--write"],
            ):
                errors = io.StringIO()
                with contextlib.redirect_stderr(errors):
                    self.assertEqual(rail.main(["trip", *arguments]), 1)
                self.assertIn("Trips live in the Sjel web app", errors.getvalue())
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(rail.main(["trip", "import", str(ticket)]), 0)
            self.assertIn("| ICE 572 | Köln Hbf | München Hbf |", output.getvalue())
            self.assertEqual(note.read_text(), "Old\n")
            self.assertEqual(len(list(Path(tmp).iterdir())), 2)

    def test_extract_from_gmail_mime_json(self) -> None:
        body = "18.12.2026\nICE 572 | Köln Hbf -> München Hbf | 08:12 - 12:34\nAuftragsnummer: MAIL42"
        encoded = base64.urlsafe_b64encode(body.encode("utf-8")).decode("ascii")
        payload = {
            "messages": [
                {
                    "id": "m1",
                    "payload": {
                        "mimeType": "multipart/alternative",
                        "parts": [
                            {"mimeType": "text/plain", "body": {"data": encoded}}
                        ],
                    },
                }
            ]
        }
        chunks = tickets.extract_text_from_gmail_json(json.dumps(payload))
        self.assertEqual(len(chunks), 1)
        legs = tickets.parse_ticket_text(chunks[0])
        self.assertEqual(len(legs), 1)
        self.assertEqual(legs[0].booking_ref, "MAIL42")

    def test_trip_list_reads_only_the_app_index_by_default(self) -> None:
        data = {"trips": [{"id": "test-trip", "title": "Test trip", "editable": True}]}
        with (
            patch.object(Path, "read_text", return_value="https://app.example/"),
            patch(
                "urllib.request.urlopen",
                return_value=io.BytesIO(json.dumps(data).encode()),
            ) as get,
            contextlib.redirect_stdout(io.StringIO()) as out,
        ):
            self.assertEqual(rail.main(["trip", "list", "--json"]), 0)
        self.assertEqual(json.loads(out.getvalue()), data)
        self.assertEqual(get.call_args.args[0], "https://app.example/api/trips")

    def test_no_fallback_to_archived_trips(self) -> None:
        with (
            patch.object(Path, "read_text", side_effect=OSError),
            patch.object(tickets, "list_vault_trips", side_effect=AssertionError),
            contextlib.redirect_stderr(io.StringIO()) as err,
        ):
            self.assertEqual(rail.main(["trip", "list"]), 1)
            self.assertEqual(rail.main(["sparpreis-watch", "--dry-run"]), 1)
        self.assertIn("--vault", err.getvalue())

    def test_list_vault_trips(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            vault = Path(tmp)
            trips_dir = vault / "Atlas" / "Events" / "Trips"
            trips_dir.mkdir(parents=True)
            note = trips_dir / "2026-12-18 Munich.md"
            leg = tickets.TicketLeg(
                "ICE 572",
                "Köln Hbf",
                "München Hbf",
                "2026-12-18T08:12:00+01:00",
                "2026-12-18T12:34:00+01:00",
            )
            note.write_text(
                "\n".join(
                    [
                        tickets.TRAIN_TABLE_HEADER,
                        tickets.TRAIN_TABLE_SEP,
                        leg.to_markdown_row(),
                    ]
                )
            )
            listed = tickets.list_vault_trips(vault)
            self.assertEqual(len(listed), 1)
            self.assertEqual(listed[0]["confirmed_trains"], 1)


if __name__ == "__main__":
    unittest.main()
