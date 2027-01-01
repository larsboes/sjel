from datetime import date
from io import StringIO
import json
import os
from pathlib import Path
from unittest import TestCase, addModuleCleanup
from unittest.mock import patch

from mail_triage import cli, gmail, rules
from mail_triage.review_queue import body_text, build, shown


AS_OF = date(2026, 12, 29)


def setUpModule():
    """Use the committed example, never the owner's rules. No test reaches gwscli."""
    for replaced in (
        patch.object(rules, "CONFIG", rules.EXAMPLE),
        patch.object(gmail.subprocess, "run", side_effect=AssertionError("gwscli")),
    ):
        replaced.start()
        addModuleCleanup(replaced.stop)


def mail(subject, body="", **overrides):
    return {
        "id": "m1",
        "thread_id": "t1",
        "from_": "Harbour Office <office@example.com>",
        "subject": subject,
        "snippet": "",
        "labels": ["INBOX"],
        "has_attachment": False,
        "email_ts": "2026-12-28T09:12:00+01:00",
        "body": body,
        **overrides,
    }


def only(*messages):
    (row,) = build(messages, AS_OF)["mails"]
    return row


class QueueTests(TestCase):
    def found(self, subject, body="", **overrides):
        row = only(mail(subject, body, **overrides))["suggestion"]
        return {key: value for key, value in row.items() if value}

    def test_a_row_names_the_mail_its_link_and_the_reason(self):
        row = only(mail("Harbour news", "Hello\nThe pier is open."))
        self.assertEqual(row["link"], "https://mail.google.com/mail/#all/t1")
        self.assertEqual(
            (row["sender"], row["address"], row["message_ids"]),
            ("Harbour Office", "office@example.com", ["m1"]),
        )
        self.assertEqual(row["proposal"], "review")
        self.assertEqual(row["reason"], "No rule knows this mail")
        self.assertEqual(row["preview"], "Hello\nThe pier is open.")
        self.assertEqual(row["suggestion"]["kind"], "none")
        self.assertIsNone(row["trash_blocked"])

    def test_a_deadline_becomes_a_task(self):
        found = self.found(
            "Re: Action required: berth 12",
            "Please send the form by 5 January 2027.\nWe met on 3 December 2026.",
        )
        self.assertEqual(
            found,
            {"kind": "task", "name": "Action required: berth 12", "day": "2027-01-05"},
        )
        bill = self.found("Rechnung 77", "Betrag: 1.234,50 €\nZahlbar bis 15.01.")
        self.assertEqual(
            (bill["kind"], bill["day"], bill["amount"], bill["currency"]),
            ("task", "2027-01-15", "1234.50", "EUR"),
        )

    def test_an_invitation_becomes_an_event_only_with_a_day(self):
        body = "When: Saturday, 9 January 2027 at 8:30 pm\n**Where:** Pier Hall, Lumen Bay\nTickets: €24.50"
        self.assertEqual(
            self.found("Invitation: Tide & Salt", body),
            {
                "kind": "event",
                "name": "Invitation: Tide & Salt",
                "day": "2027-01-09",
                "time": "20:30",
                "place": "Pier Hall, Lumen Bay",
                "amount": "24.50",
                "currency": "EUR",
            },
        )
        self.assertEqual(self.found("Invitation: Tide & Salt")["kind"], "none")
        # Two days and no label: a rule cannot say which one counts.
        self.assertEqual(
            self.found("Webinar", "On 9 January 2027 or 16 January 2027")["kind"],
            "none",
        )

    def test_an_order_becomes_gear_without_the_address_of_the_owner(self):
        found = self.found(
            "Order confirmation 4711",
            "1 x Sample Lantern\nPrice 39,90 €\nShipping 4,90 €\nTotal: 44,80 €\nAddress: 1 Sample Street",
        )
        self.assertEqual(
            found,
            {
                "kind": "gear",
                "name": "Sample Lantern",
                "amount": "44.80",
                "currency": "EUR",
            },
        )

    def test_a_booking_and_its_cancellation(self):
        found = self.found(
            "Booking confirmation: ferry",
            "Departure: 14.02.2027, 09:05 Uhr\nTotal EUR 58",
        )
        self.assertEqual(
            (found["kind"], found["day"], found["time"], found["amount"]),
            ("booking", "2027-02-14", "09:05", "58"),
        )
        gone = self.found(
            "Booking confirmation: ferry cancelled", "Departure: 14.02.2027"
        )
        self.assertEqual(gone["kind"], "task")

    def booking(self, subject, body, sender="Salt Coast Desk <desk@example.com>"):
        row = only(mail(subject, body, from_=sender))["suggestion"]
        self.assertEqual(row["kind"], "booking")
        return {key: value for key, value in row["booking"].items() if value}

    def test_a_train_booking_names_its_ends_times_and_number(self):
        body = (
            "Buchungsnummer: 7KQ2XB\nVon: Lumen Bay Hbf\nNach: Salt Coast\nICE 512, 2. Klasse\n"
            "Abfahrt: 14.02.2027, 09:05 Uhr\nAnkunft: 14.02.2027, 12:40 Uhr\nGesamtpreis: 39,90 €"
        )
        expected = {
            "mode": "train",
            "number": "ICE 512",
            "from": "Lumen Bay Hbf",
            "to": "Salt Coast",
            "day": "2027-02-14",
            "time": "09:05",
            "end_day": "2027-02-14",
            "end_time": "12:40",
            "reference": "7KQ2XB",
        }
        self.assertEqual(
            self.booking("Buchungsbestätigung für Ihre Bahnreise", body), expected
        )
        # The labels can stand alone on their lines.
        self.assertEqual(
            self.booking(
                "Buchungsbestätigung für Ihre Bahnreise", body.replace(": ", "\n")
            ),
            expected,
        )

    def test_a_flight_and_a_bus(self):
        flight = self.booking(
            "Your flight to Salt Coast",
            "Booking reference: XKQZPL\nFlight number: ZZ 101\nDeparture: 14 February 2027 at 9:05 pm\nArrival: 00:35",
        )
        self.assertEqual(
            flight,
            {
                "mode": "flight",
                "number": "ZZ 101",
                "to": "Salt Coast",
                "day": "2027-02-14",
                "time": "21:05",
                "end_time": "00:35",
                "reference": "XKQZPL",
            },
        )
        bus = self.booking(
            "Your booking is confirmed",
            "Your bus leaves on 14 February 2027, 07:30.\nBooking no. 300-4711",
        )
        self.assertEqual(
            bus,
            {
                "mode": "bus",
                "day": "2027-02-14",
                "time": "07:30",
                "reference": "300-4711",
            },
        )

    def test_a_hotel_starts_with_its_arrival(self):
        body = (
            "Arrival: Sunday, 14 February 2027\nDeparture: Wednesday, 17 February 2027\n"
            "Address: 3 Pier Road, Salt Coast\nConfirmation number: 81.204.7\nTotal: EUR 312.00"
        )
        expected = {
            "mode": "hotel",
            "name": "Harbour House",
            "address": "3 Pier Road, Salt Coast",
            "day": "2027-02-14",
            "end_day": "2027-02-17",
            "reference": "81.204.7",
        }
        subject = "Reservation confirmed: Harbour House"
        sender = "Harbour House Hotel <stay@example.com>"
        self.assertEqual(self.booking(subject, body, sender), expected)
        row = only(mail(subject, body, from_=sender))["suggestion"]
        self.assertEqual((row["day"], row["amount"]), ("2027-02-14", "312.00"))
        # A range has no single time, and a hotel near a station is no train.
        times = self.booking(
            "Booking confirmation",
            "Hotel: Harbour House\nBahnhofstraße 1\nCheck-in: 14.02.2027 from 15:00 to 22:00\nCheck-out: 17.02.2027 until 11:00",
        )
        self.assertEqual(
            (times["mode"], times["name"], times.get("time"), times["end_time"]),
            ("hotel", "Harbour House", None, "11:00"),
        )

    def test_a_booking_that_no_rule_can_read_stays_empty(self):
        both_ways = self.booking(
            "Booking confirmation: ferry",
            "From: Lumen Bay\nTo: Salt Coast\nDeparture: 14.02.2027, 09:05\n\n"
            "From: Salt Coast\nTo: Lumen Bay\nDeparture: 18.02.2027, 17:20",
        )
        self.assertEqual(both_ways, {"mode": "ferry"})
        package = self.booking(
            "Booking confirmation: flight and hotel",
            "14.02.2027 to 18.02.2027\nReference: PLEASE keep it",
        )
        self.assertEqual(package, {})
        forwarded = self.booking(
            "Fwd: Booking confirmation: ferry",
            "From: Mara Lind\nSubject: ferry\nTo: Jon\nFree cancellation until 10 February 2027",
        )
        self.assertEqual(forwarded, {"mode": "ferry"})

    def test_a_source_becomes_a_note_and_routine_mail_nothing(self):
        note = only(mail("The harbour whitepaper"))
        self.assertEqual(
            (note["proposal"], note["suggestion"]["kind"]), ("file", "note")
        )
        self.assertTrue(note["trash_after_saving"])
        routine = only(mail("10 new jobs", from_="Jobs jobs@network.example"))
        self.assertEqual(
            (routine["proposal"], routine["suggestion"]["kind"], routine["sender"]),
            ("archive", "none", "Jobs"),
        )

    def test_unclear_values_stay_empty(self):
        found = self.found(
            "Action required: berth", "Either €10 or €20, on 31.02.2027 or 12/01/2027"
        )
        self.assertEqual(found, {"kind": "task", "name": "Action required: berth"})

    def test_codes_and_login_mails_never_leave_the_tool(self):
        row = only(mail("Your security code", "Your code is 482913"))
        self.assertTrue(row["is_hidden"])
        self.assertEqual((row["preview"], row["suggestion"]), ("", None))
        self.assertNotIn("482913", json.dumps(row))
        text = shown("PIN: 4821 for the gate. Security code is 99-120")
        self.assertEqual(text, "PIN: ••• for the gate. Security code is •••")

    def test_html_is_text_and_links_are_hosts(self):
        html = '<html><style>p{}</style><p>Hello</p><img src="https://pixel.example/x"><a href="https://a.example/t?id=1">Open</a></html>'
        text = body_text(mail("x", html))
        self.assertEqual(text.split(), ["Hello", "Open"])
        self.assertEqual(
            shown(
                "[Open](https://a.example/t?u=1) or https://www.b.example/long/path?u=2"
            ),
            "Open or b.example",
        )
        self.assertTrue(shown("word " * 1000).endswith(" …"))

    def test_a_thread_is_one_row_and_an_answer_protects_it(self):
        first = mail("Berth", email_ts="2026-12-27T09:00:00+01:00")
        sent = mail("Re: Berth", id="m2", labels=["SENT"], from_="me@example.com")
        last = mail("Re: Berth", id="m3", email_ts="2026-12-29T08:00:00+01:00")
        row = only(last, first, sent)
        self.assertEqual(row["message_ids"], ["m1", "m3"])
        self.assertEqual(row["proposal"], "keep")
        self.assertEqual(row["trash_blocked"], "The thread has more than one message")
        self.assertEqual(build([mail("x", labels=[])], AS_OF), {"mails": []})

    def test_the_sample_queue_of_the_mac_tests_is_current(self):
        """`WRITE_SAMPLE=1` writes it again after a change of the rules or the format."""
        folder = Path(__file__).parent
        mails = json.loads((folder / "sample-mails.json").read_text())
        found = build(mails, AS_OF)
        if os.environ.get("WRITE_SAMPLE"):
            text = json.dumps(found, ensure_ascii=False, indent=2) + "\n"
            (folder / "sample-queue.json").write_text(text)
        expected = json.loads((folder / "sample-queue.json").read_text())
        self.assertEqual(found, expected)
        self.assertNotIn("4821", json.dumps(expected))


class GmailTests(TestCase):
    """`run` is the only door to Gmail, so these tests stand in for it."""

    def answer(self, answers):
        calls = []

        def run(arguments, *, token=None, approve_inbox=False):
            self.assertIsNone(token)
            self.assertFalse(approve_inbox)
            calls.append(arguments)
            found = answers[arguments[0]]
            if isinstance(found, Exception):
                raise found
            return found

        replaced = patch.object(gmail, "run", run)
        replaced.start()
        self.addCleanup(replaced.stop)
        return calls

    def test_connection_checks_only_one_id_after_an_explicit_request(self):
        calls = self.answer({"search_threads": {"threads": [{"id": "private"}]}})
        status = gmail.subprocess.CompletedProcess(
            [], 0, "Signed in as mail@example.org", "irrelevant detail"
        )
        with patch.object(gmail, "workspace", return_value=status) as workspace:
            self.assertEqual(
                gmail.connection(False),
                {"state": "unchecked", "account": "mail@example.org"},
            )
            workspace.assert_called_once_with(["auth", "status"])
            self.assertFalse(calls)
            self.assertEqual(
                gmail.connection(True),
                {"state": "connected", "account": "mail@example.org"},
            )
            self.assertEqual(
                calls,
                [
                    [
                        "search_threads",
                        "--query",
                        "in:inbox",
                        "--pageSize",
                        "1",
                        "--view",
                        "THREAD_VIEW_IDS_ONLY",
                    ]
                ],
            )
            status.stdout = "No logged in user found."
            self.assertEqual(
                gmail.connection(True), {"state": "access", "account": None}
            )
            self.assertEqual(len(calls), 1)

    def test_check_does_not_confuse_bad_answers_with_empty_inboxes(self):
        status = gmail.subprocess.CompletedProcess([], 0, "", "")
        with patch.object(gmail, "workspace", return_value=status):
            for answer, state in (
                ({}, "connected"),
                ({"threads": [None]}, "failed"),
                ({"unexpected": []}, "failed"),
                (gmail.GmailError("access", "private"), "access"),
                (gmail.GmailError("offline", "private"), "offline"),
            ):
                with self.subTest(state=state):
                    self.answer({"search_threads": answer})
                    self.assertEqual(
                        gmail.connection(True), {"state": state, "account": None}
                    )

    def test_reads_the_inbox_as_plain_text(self):
        calls = self.answer(
            {
                "search_threads": {"threads": [{"id": "t1"}]},
                "get_thread": {
                    "id": "t1",
                    "messages": [
                        {
                            "id": "m1",
                            "sender": "office@example.com",
                            "subject": "Berth",
                            "date": "2026-12-28T08:12:00Z",
                            "labelIds": ["INBOX"],
                            "plaintextBody": "Hello",
                        }
                    ],
                },
            }
        )
        (message,) = gmail.inbox(20)
        self.assertEqual(
            (message["body"], message["thread_id"], message["has_attachment"]),
            ("Hello", "t1", False),
        )
        self.assertEqual(
            calls[1],
            ["get_thread", "--threadId", "t1", "--messageFormat", "PLAIN_TEXT"],
        )
        self.assertEqual({call[0] for call in calls}, {"search_threads", "get_thread"})
        self.assertEqual(only(message)["preview"], "Hello")

    def test_an_empty_answer_is_an_empty_inbox_and_an_unknown_one_an_error(self):
        self.answer({"search_threads": {}})
        self.assertEqual(gmail.inbox(20), [])
        self.answer({"search_threads": {"items": []}})
        with self.assertRaises(gmail.GmailError):
            gmail.inbox(20)

    def test_archive_touches_only_messages_that_are_still_in_the_inbox(self):
        live = [
            {"id": "m1", "labelIds": ["INBOX", "STARRED"]},
            {"id": "m2", "labelIds": []},
            {"id": "m9", "labelIds": ["INBOX"]},
        ]
        calls = self.answer(
            {"get_thread": {"messages": live}, "update_message_labels": {}}
        )
        self.assertEqual(
            gmail.apply("archive", "t1", ["m1", "m2"]),
            {"changed": ["m1"], "error": None},
        )
        self.assertEqual(
            calls[1:],
            [
                [
                    "update_message_labels",
                    "--messageId",
                    "m1",
                    "--removeLabelIds",
                    "INBOX",
                ]
            ],
        )
        gmail.apply("inbox", "t1", ["m1"])
        self.assertEqual(calls[-1][-2:], ["--addLabelIds", "INBOX"])
        with self.assertRaisesRegex(gmail.GmailError, "star"):
            gmail.apply("trash", "t1", ["m9"])

    def test_trash_and_its_way_back(self):
        calls = self.answer(
            {
                "get_thread": {"messages": [{"id": "m1", "labelIds": ["INBOX"]}]},
                "trash_message": {},
                "untrash_message": {},
                "update_message_labels": {},
            }
        )
        self.assertEqual(gmail.apply("trash", "t1", ["m1"])["changed"], ["m1"])
        gmail.apply("untrash", "t1", ["m1"])
        self.assertEqual(
            [call[0] for call in calls],
            ["get_thread", "trash_message", "untrash_message", "update_message_labels"],
        )

    def test_a_failure_says_what_moved(self):
        self.answer(
            {
                "get_thread": {"messages": [{"id": "m1", "labelIds": ["INBOX"]}]},
                "update_message_labels": gmail.GmailError("offline", "no network"),
            }
        )
        self.assertEqual(
            gmail.apply("archive", "t1", ["m1"]), {"changed": [], "error": "no network"}
        )

    def test_the_command_prints_the_queue_or_the_kind_of_the_error(self):
        def output(arguments, text=""):
            with (
                patch.object(cli.sys, "argv", ["mail-triage", *arguments]),
                patch.object(cli.sys, "stdin", StringIO(text)),
                patch.object(cli.sys, "stdout", StringIO()) as out,
            ):
                try:
                    cli.main()
                    code = 0
                except SystemExit as stop:
                    code = stop.code
            return code, json.loads(out.getvalue())

        code, found = output(
            ["queue", "--as-of", "2026-12-29"], json.dumps([mail("Hi")])
        )
        self.assertEqual((code, found["mails"][0]["subject"]), (0, "Hi"))
        self.answer({"search_threads": gmail.GmailError("access", "Sign in first.")})
        self.assertEqual(
            output(["queue", "--from-gmail", "5"]),
            (3, {"error": {"kind": "access", "message": "Sign in first."}}),
        )

    def test_names_the_kind_of_a_failed_call(self):
        done = gmail.subprocess.CompletedProcess
        with patch.object(gmail, "workspace", return_value=done([], 0, "", "")):
            self.assertEqual(gmail.connection(True)["state"], "failed")
        for stderr, kind in (
            (
                "Auth token: confirmation required. approval_choice private detail",
                "failed",
            ),
            ("Error: invalid_grant, run auth login", "access"),
            ("Error: no valid cached token found\nprivate detail", "access"),
            ("dial tcp: no such host", "offline"),
            ("unknown flag --view", "failed"),
        ):
            with (
                self.subTest(stderr),
                patch.object(gmail.shutil, "which", return_value="/sample/gwscli"),
                patch.object(
                    gmail.subprocess, "run", return_value=done([], 1, "", stderr)
                ),
                self.assertRaises(gmail.GmailError) as caught,
            ):
                gmail.run(["search_threads"])
            self.assertEqual(caught.exception.kind, kind)
            self.assertNotIn("private detail", str(caught.exception))
        with patch.object(gmail.shutil, "which", return_value=None):
            with self.assertRaises(gmail.GmailError) as caught:
                gmail.run([])
        self.assertEqual(caught.exception.kind, "missing")
