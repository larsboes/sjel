from base64 import urlsafe_b64encode
from datetime import date
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase, addModuleCleanup
from unittest.mock import patch
from mail_triage.body_review import check_bodies
from mail_triage.holdout import compare_queues, evaluate_batch, freeze_holdout, heldout

from mail_triage import rules
from mail_triage.cli import preview, scan_review
from mail_triage.model import archive_scores, record, train
from mail_triage.rules import classify
from mail_triage.sources import extract_sources
from mail_triage.trash import trash_checks


AS_OF = date(2026, 11, 23)


def setUpModule():
    """Use the committed example, never the owner's rules."""
    config = patch.object(rules, "CONFIG", rules.EXAMPLE)
    config.start()
    addModuleCleanup(config.stop)


def message(**overrides):
    return {
        "id": "m",
        "thread_id": "t",
        "from_": "Shop offers@shop.example",
        "subject": "Spare bis zu 10 % im Shop",
        "snippet": "",
        "labels": ["INBOX", "CATEGORY_PROMOTIONS"],
        "has_attachment": False,
        "email_ts": "2025-09-03T09:00:00+00:00",
        **overrides,
    }


class TriageTests(TestCase):
    def test_missing_or_broken_sender_rules_name_the_file(self):
        with TemporaryDirectory() as folder:
            path = Path(folder) / "mail-triage.json"
            with patch.object(rules, "CONFIG", path):
                with self.assertRaisesRegex(ValueError, "no sender rules in .*Copy"):
                    classify(message(), AS_OF)
                path.write_text('{"follow_up": {}}')
                with self.assertRaisesRegex(ValueError, "check the sender rules"):
                    classify(message(), AS_OF)

    def test_routes_travel_education_and_equity_notices_to_individual_review(self):
        for sender, subject in (
            ("notifications@example.org", "Your ETA security code"),
            ("notifications@example.org", "ETA application approved"),
            ("notifications@example.org", "DoSV: Zulassung liegt vor"),
            ("notifications@example.org", "Bank card update confirmation"),
            ("admissions@university.example", "Application Update"),
            (
                "shares@equity.example",
                "Share plan: Information about your transfer",
            ),
        ):
            with self.subTest(subject=subject):
                self.assertEqual(
                    classify(message(from_=sender, subject=subject), AS_OF)[0], "keep"
                )
        release = message(
            from_="updates@drawing.example", subject="The drawing app has a CLI now"
        )
        self.assertEqual(classify(release, AS_OF)[0], "file_then_archive")
        reply = {
            "id": "reply",
            "payload": {
                "mime_type": "text/plain",
                "body": {
                    "content": "Thanks for taking a look. What are you hoping to use it for?"
                },
            },
        }
        self.assertEqual(
            check_bodies([reply]),
            [{"message_id": "reply", "findings": ["direct_question"]}],
        )

    def test_routes_utility_payment_changes_and_account_access_notices_to_review(self):
        for subject in (
            "Änderung Ihrer Bankverbindung",
            "Bestätigung Ihrer Zahlweise",
            "Bestätigung Ihrer E-Mail-Adresse für Ihren Auftrag",
            "Aktivieren Sie Ihren Account",
            "Did you just log in?",
            "Your Example account is ready",
            "We got hacked",
        ):
            with self.subTest(subject=subject):
                self.assertEqual(classify(message(subject=subject), AS_OF)[0], "keep")
        login = message(
            from_="service@energy.example", subject="Anmeldung im Online Service"
        )
        self.assertEqual(classify(login, AS_OF)[0], "keep")

    def test_routes_bank_account_changes_and_collection_warnings_to_review(self):
        for subject in (
            "Benutzername und Passwort erfolgreich vergeben",
            "Ihre persönlichen Informationen wurden aktualisiert",
            "Jetzt Freistellungsauftrag aktualisieren",
            "Ihr Konto - Ihre Sicherheit: Sorgen Sie für maximale Sicherheit",
            "Inkasso & Kündigung abwenden: Jetzt Konto ausgleichen",
        ):
            with self.subTest(subject=subject):
                self.assertEqual(classify(message(subject=subject), AS_OF)[0], "keep")
        self.assertEqual(
            classify(
                message(subject="Nur für kurze Zeit: 3 % Aktionszins sichern"), AS_OF
            )[0],
            "review",
        )

    def test_portal_statement_notices_require_individual_review(self):
        for sender, subject in (
            (
                "documents@depot.example",
                'Sie haben ein neues Dokument "Quartalsdepotauszug" im Online-Banking',
            ),
            (
                "statements@card.example",
                "Ihre Online-Monatsrechnung liegt bereit",
            ),
        ):
            with self.subTest(subject=subject):
                self.assertEqual(
                    classify(message(from_=sender, subject=subject), AS_OF)[0], "keep"
                )

    def test_routes_product_action_insurance_payout_and_flight_change_notices(self):
        for subject in (
            "[Reminder] [Action Advised] Enable the API",
            "Action needed: The uploaded build has an issue",
            "Wichtig: Ihre Zustimmung ist erforderlich!",
            "Payout has started",
            "Ihr Versicherungsschein ist online",
            "Your project 'example' was upgraded to the pay-as-you-go Blaze pricing plan",
            "[Firebase] Client access to your Cloud Firestore database has expired",
            "Automatic renewal of your subscription",
        ):
            with self.subTest(subject=subject):
                self.assertEqual(classify(message(subject=subject), AS_OF)[0], "keep")
        messages = [
            {
                "id": "flight",
                "payload": {
                    "mime_type": "text/plain",
                    "body": {
                        "content": "Your flight(s) with Customer Reference example has been &lt;cancelled / rescheduled&gt;."
                    },
                },
            }
        ]
        self.assertEqual(
            check_bodies(messages),
            [{"message_id": "flight", "findings": ["event_change"]}],
        )

    def test_routes_refund_approvals_transit_accounts_and_course_registrations(self):
        cases = (
            (
                "refunds@appstore.example",
                "Your refund has been approved",
                "keep",
            ),
            (
                "tickets@rail.example",
                "Vielen Dank für Ihre Bestellung einer digitalen Kundenkarte 50",
                "keep",
            ),
            (
                "welcome@transit.example",
                "Willkommen beim HandyTicket",
                "keep",
            ),
            (
                "courses@learning.example",
                "Your registration for Introduction to Model Context Protocol",
                "file_then_archive",
            ),
        )
        for sender, subject, expected in cases:
            with self.subTest(subject=subject):
                self.assertEqual(
                    classify(message(from_=sender, subject=subject), AS_OF)[0], expected
                )

    def test_routes_current_reservations_account_notices_and_borrowed_equipment(self):
        for sender, subject in (
            ("bookings@example.org", "Danke! Ihre Buchung ist bestätigt"),
            ("bookings@example.org", "Confirming your reservation at the hotel"),
            ("bookings@example.org", "Ihre Zugangsdaten"),
            ("notices@example.org", "Konto-Aktivität: neuer Log-in mit Chrome"),
            ("notices@example.org", "Ihr Konto wird mit einem neuen Gerät genutzt"),
            ("security@market.example", "Helfen Sie uns, Ihr Konto zu schützen"),
            ("broker@invest.example", "Re-start your Savings Plan"),
            ("stays@holiday.example", "Informationen zu Ihrer Buchung"),
        ):
            with self.subTest(subject=subject):
                self.assertEqual(
                    classify(message(from_=sender, subject=subject), AS_OF)[0], "keep"
                )

        messages = [
            {
                "id": "event",
                "payload": {
                    "mime_type": "text/plain",
                    "body": {
                        "content": "We're glad you decided to check out some hardware from the lab."
                    },
                },
            }
        ]
        self.assertEqual(
            check_bodies(messages),
            [{"message_id": "event", "findings": ["borrowed_equipment"]}],
        )

    def test_protects_tax_notices_wallet_changes_and_personal_benefits(self):
        for subject in (
            "Annual tax report for 2024",
            "Ein Passkey wurde aus Ihrem PayPal-Konto entfernt",
            "Ihre Karte wurde aus Ihrem PayPal-Konto entfernt",
            "Die zweistufige Verifizierung wurde für Ihr Konto aktiviert",
        ):
            with self.subTest(subject=subject):
                self.assertEqual(classify(message(subject=subject), AS_OF)[0], "keep")

        messages = [
            {
                "id": key,
                "payload": {"mime_type": "text/plain", "body": {"content": content}},
            }
            for key, content in (
                ("certificate", "Your Participation Certificate is ready"),
                ("credit", "Ihr persönlicher Guthabencode – EXAMPLE"),
                (
                    "order",
                    "Damit wir sicherstellen können, dass du die Box selbst bestellt hast, "
                    "werden wir dich in den kommenden Tagen telefonisch kontaktieren.",
                ),
                ("promo", "Get up to 50% off your booking"),
            )
        ]
        self.assertEqual(
            check_bodies(messages),
            [
                {"message_id": "certificate", "findings": ["personal_benefit"]},
                {"message_id": "credit", "findings": ["personal_benefit"]},
                {"message_id": "order", "findings": ["order_follow_up"]},
                {"message_id": "promo", "findings": []},
            ],
        )
        for subject in (
            "A free template for your next project",
            "Production-ready code templates",
            "Smart Citation in Zotero and your browser, free",
        ):
            with self.subTest(subject=subject):
                self.assertEqual(
                    classify(message(subject=subject), AS_OF)[0], "file_then_archive"
                )

    def test_active_speaker_calls_account_notices_and_model_releases_need_review(self):
        subjects = (
            (
                "notifications@example.org",
                "Your magic link to claim your tools",
                "keep",
            ),
            (
                "notifications@example.org",
                "Change to your rail customer account",
                "keep",
            ),
            (
                "notifications@example.org",
                "Bestätigung deiner Kontoregistrierung",
                "keep",
            ),
            ("Sleep hello@sleep.example", "Anmeldung überprüfen", "keep"),
            (
                "Models releases@models.example",
                "Clef decision models are now available",
                "file_then_archive",
            ),
        )
        for sender, subject, expected in subjects:
            with self.subTest(subject=subject):
                result, _ = classify(message(from_=sender, subject=subject), AS_OF)
                self.assertEqual(result, expected)

        checked = check_bodies(
            [
                {
                    "id": "speaker",
                    "payload": {
                        "mime_type": "text/plain",
                        "body": {
                            "content": "The conference call for papers is open. We'd love to hear your idea."
                        },
                    },
                }
            ]
        )
        self.assertEqual(
            checked, [{"message_id": "speaker", "findings": ["speaker_opportunity"]}]
        )

    def test_source_scan_skips_repeat_lesson_cta_and_preserves_course_references(self):
        def email(message_id, label):
            return {
                "id": message_id,
                "payload": {
                    "mime_type": "text/html",
                    "body": {
                        "content": (
                            f'<a href="https://www.duolingo.com/course/es/de">{label}</a>'
                            '<a href="https://www.duolingo.com/course/es/de?token=example"></a>'
                        )
                    },
                },
            }

        reminder, article = extract_sources(
            [
                email("reminder", "EINE LEKTION STARTEN"),
                email("source", "Spanish course syllabus"),
            ]
        )
        self.assertFalse(reminder["source_review_needed"])
        self.assertTrue(article["source_review_needed"])

    def test_body_screen_routes_student_verification_and_event_date_corrections(self):
        messages = [
            {
                "id": key,
                "payload": {"mime_type": "text/plain", "body": {"content": content}},
            }
            for key, content in (
                ("student", "Please confirm you're a student to continue."),
                ("event", "The correct dates are 18 and 19 March."),
                (
                    "ticket",
                    "Thanks for registering for DevFest. Your event ticket is ready.",
                ),
                (
                    "recap",
                    "Here are the presentation slides from the event for you to review.",
                ),
            )
        ]
        self.assertEqual(
            check_bodies(messages),
            [
                {"message_id": "student", "findings": ["account_action"]},
                {"message_id": "event", "findings": ["event_change"]},
                {"message_id": "ticket", "findings": ["event_confirmation"]},
                {"message_id": "recap", "findings": ["resource"]},
            ],
        )

    def test_body_screen_routes_consent_evidence_and_source_teasers_to_review(self):
        messages = [
            {
                "id": "consent",
                "payload": {
                    "mime_type": "text/plain",
                    "body": {
                        "content": "Ihre Zustimmung zur Tarifanpassung für Ihren Vertrag ist am 18.10. eingegangen."
                    },
                },
            },
            {
                "id": "repo",
                "payload": {
                    "mime_type": "text/plain",
                    "body": {
                        "content": "The toolkit is the #2 trending repo on GitHub today."
                    },
                },
            },
            {
                "id": "course",
                "payload": {
                    "mime_type": "text/plain",
                    "body": {"content": "Der Schachkurs ist da. Du bist am Zug."},
                },
            },
        ]
        self.assertEqual(
            check_bodies(messages),
            [
                {"message_id": "consent", "findings": ["account_action"]},
                {"message_id": "repo", "findings": ["resource"]},
                {"message_id": "course", "findings": ["resource"]},
            ],
        )

    def test_scan_review_uses_live_state_and_preserves_editorial_links(self):
        def thread(key, html, labels=None, **extra):
            return {
                "id": key,
                "messages": [
                    {
                        "id": key,
                        "label_ids": ["INBOX", "CATEGORY_PROMOTIONS"]
                        if labels is None
                        else labels,
                        "payload": {
                            "mime_type": "text/html",
                            "body": {"content": html},
                            **extra,
                        },
                    }
                ],
            }

        ids = [
            "promo",
            "editorial",
            "playlist",
            "starred",
            "attachment",
            "empty",
            "missing",
        ]
        emails = [message(id=key, thread_id=key) for key in ids]
        threads = [
            thread(
                "promo",
                'Sale today <a href="https://example.com/p/preference_center">Preferences</a>'
                '<a href="https://www.instagram.com/p/test/">Instagram</a>',
            ),
            thread(
                "editorial",
                '<a href="https://example.com/stories/long-ride">Long ride</a>',
            ),
            thread(
                "playlist",
                '<a href="https://www.youtube.com/playlist?list=test&si=share">Sessions</a>',
            ),
            thread("starred", "Sale today", ["INBOX", "STARRED"]),
            thread("attachment", "Sale today", filename="attachment.pdf"),
            thread("empty", ""),
        ]
        with TemporaryDirectory() as folder:
            result = scan_review(Path(folder), emails, threads, AS_OF)
        self.assertEqual(result["cleanup_review"], ["promo"])
        self.assertEqual(
            result["cleanup_groups"],
            [{"sender": "offers@shop.example", "message_ids": ["promo"]}],
        )
        reasons = {
            row["message_id"]: row["reason"] for row in result["individual_review"]
        }
        self.assertEqual(
            reasons,
            {
                "editorial": "source_review",
                "playlist": "source_review",
                "starred": "protected_or_outside_inbox",
                "attachment": "attachment_or_unchecked_metadata",
                "empty": "body_unavailable",
                "missing": "missing_or_multiple_messages",
            },
        )
        playlist = next(
            row
            for row in result["individual_review"]
            if row["message_id"] == "playlist"
        )
        self.assertEqual(
            playlist["sources"]["candidates"][0]["url"],
            "https://www.youtube.com/playlist?list=test",
        )

    def test_group_preview_keeps_mixed_subjects_and_exceptions_visible(self):
        def digest(message_id, **overrides):
            return message(
                id=message_id,
                thread_id=message_id,
                **{
                    "from_": "Digest <news@example.com>",
                    "subject": "  Weekly  Digest  ",
                    **overrides,
                },
            )

        emails = [
            digest("first"),
            digest(
                "newest",
                subject="WEEKLY\u00a0DIGEST",
                email_ts="2025-09-04T10:00:00+00:00",
            ),
            digest("receipt", snippet="Payment failed"),
            digest("flagged"),
            digest("other-sender", from_="news@another.example"),
        ]
        with TemporaryDirectory() as folder:
            state = Path(folder)
            (state / "model.npz").touch()
            with (
                patch(
                    "mail_triage.model.archive_scores",
                    return_value=[0.2, 0.8, 0.9, 0.4],
                ),
                patch("mail_triage.model.source_scores", return_value=None),
            ):
                result = preview(
                    state,
                    emails,
                    AS_OF,
                    group=True,
                    body_findings=[
                        {"message_id": "flagged", "findings": ["resource"]},
                    ],
                )
        (group,) = result["groups"]
        self.assertEqual(group["sender"], "news@example.com")
        self.assertEqual(group["count"], 4)
        self.assertEqual(group["representative_ids"], ["first", "newest"])
        self.assertEqual(group["lowest_rank_score"], 0.2)
        self.assertEqual(group["actions"], {"review": 3, "keep": 1})
        self.assertEqual(
            [row["message_id"] for row in group["exceptions"]], ["receipt", "flagged"]
        )
        self.assertEqual(group["exceptions"][1]["body_findings"], ["resource"])

    def test_source_scan_decodes_html_and_flags_unresolved_links(self):
        html = (
            '<a href="https://example.com/report/?utm_source=mail">The <b>report</b></a>'
            '<a href="https://links.example.com/a1">Watch the replay</a>'
            '<a href="https://example.com/unsubscribe">Unsubscribe</a>'
            '<a href="https://example.com/replay?token=private">Another replay</a>'
        )
        with TemporaryDirectory() as folder:
            note = Path(folder) / "Sources.md"
            note.write_text("[Saved](http://example.com/report?utm_medium=x)\n")
            report, plain, missing = extract_sources(
                [
                    {
                        "id": "html",
                        "payload": {
                            "mime_type": "text/html",
                            "body": {
                                "base64_url_content": urlsafe_b64encode(html.encode())
                                .decode()
                                .rstrip("="),
                            },
                        },
                    },
                    {
                        "id": "plain",
                        "payload": {
                            "mime_type": "text/plain",
                            "body": {
                                "content": "Free course guide\nhttps://example.com/guide.pdf?utm_medium=email",
                            },
                        },
                    },
                    {"id": "missing", "payload": {}},
                ],
                Path(folder),
            )
        self.assertEqual(
            report["candidates"],
            [
                {
                    "url": "https://example.com/report/",
                    "label": "The report",
                    "library_matches": ["Sources.md"],
                },
            ],
        )
        self.assertEqual(report["unresolved_link_count"], 2)
        self.assertTrue(report["source_review_needed"])
        self.assertEqual(plain["candidates"][0]["url"], "https://example.com/guide.pdf")
        self.assertFalse(missing["body_available"])
        self.assertTrue(missing["source_review_needed"])

    def test_batch_evaluation_uses_the_saved_ranking_and_requires_review(self):
        snapshot = {
            "model_loaded": True,
            "review_order": ["routine"],
            "proposals": [
                {"message_id": "routine", "raw_archive_score": 0.3},
                {"message_id": "evidence", "raw_archive_score": 0.9},
                {"message_id": "source", "raw_archive_score": 0.8},
            ],
        }
        reviewed = [
            {
                "message_id": "routine",
                "decision": "archive",
                "findings": [],
                "source_review_needed": False,
            },
            {
                "message_id": "evidence",
                "decision": "keep",
                "findings": ["account_action"],
            },
            {"message_id": "source", "decision": "file_then_archive"},
        ]
        result = evaluate_batch({"preview": snapshot, "reviewed": reviewed}, 3, "raw")
        self.assertEqual(
            result["summary_only"],
            {
                "selected": 3,
                "direct_cleanup": 1,
                "missed_followups": 1,
                "missed_sources": 1,
                "other_review_needed": 0,
            },
        )
        self.assertEqual(result["after_body_check"]["selected"], 1)
        self.assertEqual(result["after_content_check"]["direct_cleanup"], 1)
        with self.assertRaisesRegex(ValueError, "before evaluation: source"):
            evaluate_batch({"preview": snapshot, "reviewed": reviewed[:2]}, 2, "raw")

    def test_source_head_reranks_review_and_content_check_requires_both_scans(self):
        options = (
            ("archive", "Sale discount offers"),
            ("file_then_archive", "Engineering replay and guide"),
            ("keep", "Your account invoice"),
        )
        examples = [
            message(
                thread_id=f"{decision}-{index}",
                decision=decision,
                from_=f"news@sender-{decision}-{index}.example",
                subject=subject,
            )
            for decision, subject in options
            for index in range(4)
        ]
        with TemporaryDirectory() as folder:
            state = Path(folder)
            record(state, examples)
            self.assertTrue(train(state)["source_model_trained"])
            result = preview(
                state,
                [
                    message(
                        id="sale",
                        thread_id="sale",
                        from_="news@fresh.example",
                        subject="Sale discount",
                    ),
                    message(
                        id="guide",
                        thread_id="guide",
                        from_="news@fresh.example",
                        subject="Engineering replay",
                    ),
                    message(
                        id="bill", thread_id="bill", subject="Your account invoice"
                    ),
                ],
                AS_OF,
                body_findings=[
                    {"message_id": "sale", "findings": []},
                    {"message_id": "guide", "findings": []},
                ],
                source_findings=[{"message_id": "sale", "source_review_needed": False}],
            )
        sale, guide, bill = result["proposals"]
        self.assertGreater(guide["source_risk_score"], sale["source_risk_score"])
        self.assertEqual(result["source_guarded_review_order"], ["sale", "guide"])
        self.assertEqual(result["content_checked_review_order"], ["sale"])
        self.assertEqual(bill["action"], "keep")
        self.assertNotIn("source_risk_score", bill)

    def test_source_scan_distinguishes_unresolved_originals_and_video_collections(self):
        def payload(message_id, mime_type, content):
            return {
                "id": message_id,
                "payload": {"mime_type": mime_type, "body": {"content": content}},
            }

        redirected, collection, partial, complete = extract_sources(
            [
                payload(
                    "redirected",
                    "text/plain",
                    "[Read the original](https://newsletter.example/redirect/opaque)",
                ),
                payload(
                    "collection",
                    "text/html",
                    "<p>Five free YouTube videos to learn Claude</p>"
                    '<a href="https://writer.example/p/list">Read more</a>',
                ),
                payload(
                    "partial",
                    "text/plain",
                    "Five free YouTube videos\nhttps://youtu.be/example",
                ),
                payload(
                    "complete",
                    "text/plain",
                    "Free YouTube videos\nhttps://youtu.be/example",
                ),
            ]
        )
        self.assertEqual(redirected["candidates"], [])
        self.assertEqual(
            redirected["unresolved_sources"],
            [
                {"reason": "original_link_unresolved", "label": "Read the original"},
            ],
        )
        self.assertEqual(
            collection["candidates"][0]["url"], "https://writer.example/p/list"
        )
        self.assertEqual(
            collection["unresolved_sources"],
            [
                {"reason": "video_links_missing", "label": "Free YouTube videos"},
            ],
        )
        self.assertTrue(collection["source_review_needed"])
        self.assertEqual(
            partial["unresolved_sources"], collection["unresolved_sources"]
        )
        self.assertEqual(complete["unresolved_sources"], [])

    def test_body_check_flags_html_links_and_plain_deadlines(self):
        def part(kind, content):
            return {"mime_type": kind, "body": {"content": content}}

        result = check_bodies(
            [
                {
                    "id": "report",
                    "payload": {
                        "parts": [
                            part("text/plain", "Our usual offers"),
                            part(
                                "text/html",
                                "<p>Verfallende Prämienpunkte zum 31.12.</p>"
                                '<a href="https://example.com/guide.pdf">Read more</a>',
                            ),
                        ]
                    },
                },
                {
                    "id": "account",
                    "payload": part(
                        "text/plain", "Please review your account security."
                    ),
                },
                {
                    "id": "consent",
                    "payload": part(
                        "text/plain",
                        "Wir benötigen eine Verlängerung Deiner Einwilligung.",
                    ),
                },
                {
                    "id": "photos",
                    "payload": part(
                        "text/html", "<p>A friend shared photos with you</p>"
                    ),
                },
                {
                    "id": "token",
                    "payload": part(
                        "text/plain",
                        "A personal access token has been added to your account.",
                    ),
                },
                {
                    "id": "statement",
                    "payload": part(
                        "text/plain", "Deine aktuelle Monatsabrechnung liegt bereit."
                    ),
                },
                {
                    "id": "trial",
                    "payload": part(
                        "text/plain", "Kündige vor Ablauf des kostenlosen Probe-Abos."
                    ),
                },
                {
                    "id": "admission",
                    "payload": part(
                        "text/plain",
                        'Please submit the "Accept/Decline Offer of Admission Form".',
                    ),
                },
                {"id": "sale", "payload": part("text/plain", "Sale ends tomorrow.")},
                {
                    "id": "community",
                    "payload": part(
                        "text/plain", "Unsere kostenlose Meilenweit Voraus Community."
                    ),
                },
                {
                    "id": "connector",
                    "payload": part("text/plain", "The new MCP Beta is out."),
                },
                {
                    "id": "miles",
                    "payload": part(
                        "text/plain", "An offer for flights with Cash & Miles."
                    ),
                },
                {"id": "missing", "payload": {}},
            ]
        )
        findings = {row["message_id"]: row["findings"] for row in result}
        self.assertEqual(
            findings,
            {
                "report": ["deadline", "resource"],
                "account": ["account_action"],
                "consent": ["account_action"],
                "photos": ["personal_share"],
                "token": ["account_action"],
                "statement": ["account_action"],
                "trial": ["account_action"],
                "admission": ["account_action"],
                "sale": [],
                "missing": None,
                "community": ["resource"],
                "connector": ["resource"],
                "miles": ["resource"],
            },
        )
        report = compare_queues(
            ["report", "account", "sale", "missing"],
            findings,
            {
                "report": "file_then_archive",
                "account": "keep",
                "sale": "archive",
                "missing": "archive",
            },
            4,
        )
        self.assertEqual(report["summary_only"]["missed_followups"], 1)
        self.assertEqual(report["summary_only"]["missed_sources"], 1)
        self.assertEqual(report["after_body_check"]["selected"], 1)
        self.assertEqual(report["after_body_check"]["direct_cleanup"], 1)

    def test_holdout_stays_out_of_training(self):
        with TemporaryDirectory() as folder:
            state = Path(folder)
            example = message(decision="archive")
            row = {"email": example, "decision": "keep", "findings": ["account_action"]}
            self.assertEqual(freeze_holdout(state, [row], AS_OF), {"frozen_threads": 1})
            self.assertEqual(
                heldout(state)[1:], ([["account_action"]], ("keep",), AS_OF)
            )
            with self.assertRaisesRegex(ValueError, "cannot be recorded"):
                record(state, [example])
            with self.assertRaisesRegex(ValueError, "already exists"):
                freeze_holdout(state, [row], AS_OF)
        with TemporaryDirectory() as folder:
            state = Path(folder)
            record(state, [example])
            with self.assertRaisesRegex(ValueError, "overlaps"):
                freeze_holdout(state, [row], AS_OF)

    def test_trash_checks_require_review_and_current_unprotected_message(self):
        def row(
            message_id,
            *,
            subject="A newsletter",
            labels=("INBOX",),
            attachment=False,
            outcome="nothing_to_keep",
            source="",
            replies=(),
        ):
            return {
                "email": message(id=message_id, subject=subject),
                "review": {"kind": "newsletter", "outcome": outcome, "source": source},
                "thread": {
                    "id": "t",
                    "messages": [
                        {
                            "id": message_id,
                            "label_ids": labels,
                            "has_attachment": attachment,
                        },
                        *({"id": reply} for reply in replies),
                    ],
                },
            }

        result = trash_checks(
            [
                row("clear"),
                row("filed", subject="PDF guide", outcome="filed", source="Library.md"),
                row("unfiled", subject="PDF guide"),
                row("gift", subject="Noch ein Geschenk für dich!"),
                row("unverified", outcome="filed"),
                row("receipt", subject="Your receipt"),
                row("starred", labels=("INBOX", "STARRED")),
                row("attachment", attachment=True),
                row("reply", replies=("other",)),
                row("unreviewed", outcome="keep"),
            ],
            AS_OF,
        )
        self.assertEqual(result["message_ids"], ["clear", "filed"])
        self.assertEqual(len(result["blocked"]), 8)

    def test_protected_mail_shields_its_thread(self):
        with TemporaryDirectory() as folder:
            result = preview(
                Path(folder),
                [
                    message(),
                    message(id="reply", subject="Ihre Rechnung", labels=["INBOX"]),
                    message(id="star", thread_id="other", labels=["INBOX", "STARRED"]),
                ],
                AS_OF,
            )
        self.assertEqual(result["counts"], {"review": 1, "keep": 2})
        self.assertFalse(result["model_loaded"])
        self.assertEqual(
            result["proposals"][0]["reason"], "other_message_in_thread_needs_review"
        )

    def test_archive_scan_and_trash_checks_protect_other_mailbox_states(self):
        labels_by_id = {
            "old": ["CATEGORY_PROMOTIONS"],
            "returned": ["INBOX"],
            "starred": ["STARRED"],
            "missing": None,
        }
        emails = [
            message(id=key, thread_id=key, labels=["CATEGORY_PROMOTIONS"])
            for key in labels_by_id
        ]
        threads = [
            {
                "id": key,
                "messages": [
                    {
                        "id": key,
                        "label_ids": labels,
                        "has_attachment": False,
                        "payload": {
                            "mime_type": "text/plain",
                            "body": {"content": "Last month’s sale."},
                        },
                    }
                ],
            }
            for key, labels in labels_by_id.items()
        ]
        with TemporaryDirectory() as folder:
            scan = scan_review(Path(folder), emails, threads, AS_OF, mailbox="archive")
        self.assertEqual(scan["cleanup_review"], ["old"])
        rows = [
            {
                "email": email,
                "thread": thread,
                "review": {"kind": "newsletter", "outcome": "nothing_to_keep"},
            }
            for email, thread in zip(emails, threads, strict=True)
        ]
        self.assertEqual(
            trash_checks(rows, AS_OF, mailbox="archive")["message_ids"], ["old"]
        )
        self.assertEqual(trash_checks(rows, AS_OF)["message_ids"], ["returned"])

    def test_record_train_and_rank_without_overriding_the_rules(self):
        examples = [
            message(
                thread_id=str(index),
                from_=f"news@sender{index}.example",
                decision="archive" if index < 5 else "keep",
                subject="Black Friday discount sale"
                if index < 5
                else "New invoice and account alert",
            )
            for index in range(10)
        ]
        with TemporaryDirectory() as folder:
            state = Path(folder)
            self.assertEqual(record(state, examples), {"recorded": 10})
            record(state, [examples[0]])
            metrics = train(state)
            self.assertEqual(metrics["examples"], 10)
            self.assertEqual(metrics["sender_domains"], 10)
            promo = message(
                id="p",
                thread_id="p",
                from_="Promo <news@new.example>",
                subject="Black Friday discount",
            )
            invoice = message(id="i", thread_id="i", subject="Invoice for your account")
            scores = archive_scores(state, [promo, invoice])
            self.assertGreater(scores[0], scores[1])
            result = preview(state, [promo, invoice, message()], AS_OF)
            self.assertEqual(result["review_order"], ["p"])
            self.assertEqual(result["counts"], {"review": 1, "keep": 1, "archive": 1})
            self.assertNotIn("archive_rank_score", result["proposals"][1])
            self.assertNotIn("raw_archive_score", result["proposals"][1])

            diagnostic = preview(
                state, [promo, invoice, message()], AS_OF, show_raw_scores=True
            )
            self.assertEqual(diagnostic["review_order"], result["review_order"])
            self.assertEqual(diagnostic["counts"], result["counts"])
            self.assertAlmostEqual(
                diagnostic["proposals"][1]["raw_archive_score"], scores[1], places=6
            )
            self.assertNotIn("archive_rank_score", diagnostic["proposals"][1])
            self.assertEqual(diagnostic["evidence_review_order"], ["i"])
            guarded = preview(
                state,
                [
                    invoice,
                    message(
                        id="star",
                        thread_id="star",
                        subject="Invoice",
                        labels=["INBOX", "STARRED"],
                    ),
                    message(
                        id="code",
                        thread_id="code",
                        subject="Security code for your receipt",
                    ),
                    message(
                        id="history", thread_id="history", subject="Receipt", labels=[]
                    ),
                    message(id="german", thread_id="german", subject="Ihre Rechnung"),
                ],
                AS_OF,
                show_raw_scores=True,
            )
            self.assertCountEqual(guarded["evidence_review_order"], ["i", "german"])
            self.assertNotIn("evidence_review_order", result)

    def test_training_rejects_one_sender(self):
        with TemporaryDirectory() as folder:
            state = Path(folder)
            record(
                state,
                [
                    message(decision="archive"),
                    message(thread_id="two", decision="keep"),
                ],
            )
            with self.assertRaisesRegex(ValueError, "two sender domains"):
                train(state)

    def test_price_alerts_and_invites_stay_out_of_ranking(self):
        with TemporaryDirectory() as folder:
            state = Path(folder)
            (state / "model.npz").write_bytes(b"unused")
            result = preview(
                state,
                [
                    message(id="price", subject="Dein Wunschpreis wurde erreicht"),
                    message(id="beta", subject="You're invited to the beta"),
                    message(
                        id="webinar-title",
                        subject="Webinar | Building the Agentic Enterprise",
                    ),
                    message(
                        id="webinar-preview",
                        subject="IBM Db2 weiterdenken",
                        snippet="Live-Webinar am 24. November",
                    ),
                    message(id="terms", subject="Unsere AGB ändern sich"),
                    message(
                        id="renewal",
                        subject="Your CrossOver license expires in 14 days!",
                    ),
                ],
                AS_OF,
            )
        self.assertEqual(result["counts"], {"review": 4, "keep": 2})
        self.assertEqual(result["review_order"], [])

    def test_mixed_roundup_gets_a_source_scan(self):
        with TemporaryDirectory() as folder:
            state = Path(folder)
            # Preview should never open the model for a roundup-only batch.
            (state / "model.npz").write_bytes(b"unused")
            result = preview(
                state,
                [
                    message(
                        from_="Weekly <weekly@news.example>",
                        subject="Three stories this week",
                    ),
                    message(
                        id="weekly",
                        from_="Community <digest@community.example>",
                        subject="Community Weekly - Issue 176",
                    ),
                    message(
                        id="conference",
                        from_="Conference <letters@conference.example>",
                        subject="The first ever conference newsletter!",
                    ),
                ],
                AS_OF,
            )
        self.assertEqual(result["review_order"], [])
        self.assertEqual(
            [row["reason"] for row in result["proposals"]],
            ["scan_roundup_for_sources"] * 3,
        )

    def test_older_templates_require_the_sender_age_and_promotions_label(self):
        book_offer = message(
            from_="Books <books@bookshop.example>", subject="Exklusive eBooks im März!"
        )
        self.assertEqual(
            classify(book_offer, AS_OF), ("archive", "matched_older_promotion")
        )
        for overrides in (
            {"from_": "books@example.com"},
            {"email_ts": "2026-03-12T10:00:00+00:00"},
            {"labels": ["INBOX"]},
        ):
            self.assertEqual(classify({**book_offer, **overrides}, AS_OF)[0], "review")
        self.assertEqual(
            classify({**book_offer, "snippet": "Zahlung fehlgeschlagen"}, AS_OF)[0],
            "keep",
        )
        for subject in ("September ist Lesezeit", "Exklusive eBooks im November!"):
            self.assertEqual(
                classify({**book_offer, "subject": subject}, AS_OF)[0], "archive"
            )
        course = message(
            from_="Learn@courses.example", subject="Empfohlen: Data Science"
        )
        self.assertEqual(classify(course, AS_OF)[0], "archive")
        self.assertEqual(
            classify({**course, "subject": "Your Data Science receipt"}, AS_OF)[0],
            "keep",
        )
        sleep = message(from_="hello@sleep.example", subject="Anmeldung überprüfen")
        self.assertNotEqual(classify(sleep, AS_OF)[0], "archive")

    def test_backlog_templates_preserve_sources_and_account_evidence(self):
        webdesign = message(
            from_="team@webdesign.example",
            subject="Final Countdown! Sale Ends Today.",
        )
        self.assertEqual(classify(webdesign, AS_OF)[0], "archive")
        release = {**webdesign, "subject": "[Release] Dynamic Content in Loop Grids"}
        self.assertEqual(classify(release, AS_OF)[0], "review")
        support = message(
            from_="support@sleep.example",
            subject="Eduardo from Support: One last thing!",
        )
        self.assertEqual(classify(support, AS_OF)[0], "keep")
        training = message(subject="Free Microsoft 365 Copilot training for nonprofits")
        self.assertEqual(classify(training, AS_OF)[0], "file_then_archive")

    def test_german_subscription_expiry_is_protected(self):
        renewal = message(
            from_="Discord <noreply@discord.com>",
            subject="Discord-Abonnement läuft bald aus",
        )
        self.assertEqual(classify(renewal, AS_OF)[0], "keep")
        self.assertEqual(
            classify(
                {**renewal, "subject": "Deine Mitgliedschaft läuft demnächst ab"}, AS_OF
            )[0],
            "keep",
        )
        self.assertEqual(
            classify({**renewal, "subject": "Dein Angebot läuft bald aus"}, AS_OF)[0],
            "review",
        )

    def test_bank_generic_subject_and_statement_body_are_protected(self):
        notice = message(from_="noreply@bank.example", subject="Neuigkeiten für Sie")
        self.assertEqual(classify(notice, AS_OF)[0], "keep")
        self.assertEqual(
            classify({**notice, "from_": "news@example.com"}, AS_OF)[0], "review"
        )
        body = {
            "id": "statement",
            "payload": {
                "mime_type": "text/plain",
                "body": {
                    "content": "In Ihrer Post-Box gibt es Neuigkeiten für Sie: Ihren Kontoauszug.",
                },
            },
        }
        self.assertEqual(check_bodies([body])[0]["findings"], ["account_action"])

    def test_membership_removal_and_sign_up_confirmation_are_protected(self):
        for sender, subject in (
            ("groups@meetups.example", "You've been removed from an example group"),
            ("accounts@careers.example", "CareerTest Anmeldungsüberprüfung"),
        ):
            self.assertEqual(
                classify(message(from_=sender, subject=subject), AS_OF)[0], "keep"
            )

    def test_trial_and_rewards_expiry_notices_are_protected(self):
        cases = (
            (
                "trial@language.example",
                "Deine Probeversion endet in 2 Tagen!",
            ),
            (
                "points@outdoor.example",
                "Alex, nicht vergessen: Deine Punkte verfallen bald!",
            ),
        )
        for sender, subject in cases:
            self.assertEqual(
                classify(message(from_=sender, subject=subject), AS_OF)[0], "keep"
            )
        ordinary = message(from_="points@outdoor.example", subject="Sammle Punkte")
        self.assertEqual(classify(ordinary, AS_OF)[0], "review")

    def test_newsletter_with_broken_article_placeholder_needs_source_review(self):
        rows = [
            {
                "id": "roundup",
                "payload": {
                    "mime_type": "text/plain",
                    "body": {
                        "content": "Terraform state walkthrough <[[${articlelink}]]>",
                    },
                },
            }
        ]
        scan = extract_sources(rows)[0]
        self.assertTrue(scan["source_review_needed"])
        self.assertEqual(
            scan["unresolved_sources"][0]["reason"], "source_link_placeholder"
        )
        self.assertEqual(check_bodies(rows)[0]["findings"], ["resource"])

    def test_account_follow_ups_stay_out_of_ranking(self):
        with TemporaryDirectory() as folder:
            state = Path(folder)
            (state / "model.npz").write_bytes(b"unused")
            result = preview(
                state,
                [
                    message(
                        id="case",
                        from_="Software <support@software.example>",
                        subject="Ihr Kundendienstfall ist geschlossen CRM:123",
                    ),
                    message(
                        id="cancel",
                        subject="Dein Service endet am 16-November-2026 (PT)",
                    ),
                    message(
                        id="bahn",
                        from_="Rail <tickets@rail.example>",
                        subject="Doppelte Statuspunkte zu deinen 100 Punkten",
                    ),
                    message(id="sign-in", subject="New sign-in to your OpenAI account"),
                    message(
                        id="location",
                        subject="Let someone know where you are on Google Maps",
                    ),
                    message(
                        id="points",
                        from_="Rail <tickets@rail.example>",
                        subject="Deine Punkteübersicht.",
                    ),
                    message(
                        id="confirm", subject="Bitte bestätige dein Newsletter-Abo"
                    ),
                    message(id="admission", subject="Action Required | Submit form"),
                    message(
                        id="sound",
                        from_="Sound <account@sound.example>",
                        subject="You are a step away from your account",
                    ),
                    message(
                        id="search",
                        from_="Search API <api@search.example>",
                        subject="Search API verify your email",
                    ),
                    message(
                        id="photos",
                        from_="Photos <photos@cloud.example>",
                        subject="You can no longer back up new photos or videos",
                    ),
                    message(
                        id="rail",
                        from_="Rail <tickets@rail.example>",
                        subject="Fahrgastrechteantrag Eingangsbestätigung 25V12345",
                    ),
                ],
                AS_OF,
            )
        self.assertEqual(result["counts"], {"keep": 12})
        self.assertEqual(result["review_order"], [])

    def test_account_access_alerts_are_protected_across_senders(self):
        subjects = (
            "Login mit neuem Gerät",
            "Hinweis: Example-Passwort geändert",
            "Reset your password",
            "Your IKEA account one-time code.",
            "Passkey added to your account",
            "Ihre Karte wurde aus Apple Pay entfernt",
            "Kritische Sicherheitswarnung für Ihr Konto",
            "amazon.co.uk: Anmelden",
            "„Wo ist?“ wurde deaktiviert auf: iPhone",
            "Deine Apple-ID wurde verwendet, um sich bei iCloud anzumelden",
            "You have set up a passkey for Amazon",
            "Rückzahlung zu Ihrer Bestellung wurde durchgeführt",
            "Neue Anmeldung auf Steam",
            "Anmeldung auf neuem Gerät",
            "Unrecognized device signed in to your account",
            "A third-party OAuth application has been added to your account",
            "Your app is requesting updated permissions",
            "Publicly Accessible Google API Key for a project",
            "Deploy Token exposed on GitHub",
            "Archive of Google data requested",
            "Ihr neues Example-Passwort",
            "Your Reddit password is updated",
            "Bestätige bitte deine Mail-Adresse für Example",
            "Recover your Example account",
            "Ihr Example Login ist eingerichtet",
            "Please activate your Example account",
        )
        for subject in subjects:
            with self.subTest(subject=subject):
                self.assertEqual(classify(message(subject=subject), AS_OF)[0], "keep")
        self.assertEqual(
            classify(message(subject="How to set up a passkey"), AS_OF)[0], "review"
        )
        mailbox_notice = message(
            from_="no-reply@mailbox.example",
            subject="You have 1 new message(s) in your mail account",
        )
        self.assertEqual(classify(mailbox_notice, AS_OF)[0], "keep")
