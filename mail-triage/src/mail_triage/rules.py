#!/usr/bin/env python3
"""Read Gmail search-summary JSON and print a local triage preview.

Usage: python3 classify-mail.py --as-of YYYY-MM-DD < summaries.json
Input is an array of Gmail search summaries, or an object with an "emails" array.
The output contains IDs and reasons. The script has no Gmail write access.
"""

import argparse
from collections import Counter
from dataclasses import dataclass
from datetime import date
from email.utils import parseaddr
from functools import cache
import json
from pathlib import Path
import re
import sys


HELD_SUBJECT = re.compile(
    r"\b(?:fwd:|fw:|re:|aw:|wg:)|"
    r"\b(?:invoice|receipt|rechnung|quittung|zahlungsbeleg|kontoauszug|"
    r"vorabpauschale|tax notice|annual tax report|online auszug|vertrag\w*|terms\b|nutzungsbedingungen|"
    r"steuer\w*|abrechnung\w*|billing\w*|zahlung\w*|payment\w*|"
    r"buchungsbestätigung|buchung (?:(?:ist|wurde) )?bestätigt|reservation confirmed|"
    r"booking confirmation|confirming your reservation|"
    r"flugplanänderung|cancelled|canceled|storniert|sign-in alert|login alert|"
    r"security alert|postfach|datenauszug|data archive|"
    r"verified|verifiziert|confirm your|bestätigen sie)\b",
    re.IGNORECASE,
)
ACTION_IN_PREVIEW = re.compile(
    r"new document|neues dokument|neue nachricht (?:für sie|in ihrem .*postfach)|"
    r"action (?:required|needed|advised)|handlungsbedarf|payment failed|zahlung fehlgeschlagen|"
    r"if you did not|wenn sie dies nicht|turned off subscription renewal",
    re.IGNORECASE,
)
ADDITIONAL_PROTECTED_SUBJECT = re.compile(
    r"\bagb\b|\b(?:licen[cs]e|subscription|lizenz|mitgliedschaft|abo|abonnement)\b"
    r".{0,45}\b(?:expires?|expiring|läuft (?:bald |demnächst )?(?:ab|aus))\b|"
    r"\bdein service endet am\b|\bkündigung bestätigt\b|"
    r"\bnew sign[ -]in\b|\bverification code\b|\bknow where you are on google maps\b|"
    r"\bbestätige dein newsletter-abo\b|\bmonatsabrechnung\b|"
    r"\byour magic link\b|\bbestätigung (?:deiner|ihrer) kontoregistrierung\b|"
    r"\bchange to your .{1,60} customer account\b|"
    r"\b(?:ein passkey|ihre karte) wurde aus ihrem .{1,40}konto entfernt\b|"
    r"\bzweistufige verifizierung wurde für ihr konto aktiviert\b|"
    r"\bihr konto wird mit einem neuen gerät genutzt\b|\bneuer log[ -]?in\b|"
    r"\b(?:ihre zugangsdaten|phishing[ -]warnung|wechsel des versicherers)\b|"
    r"\bbitte bestätige deine registrierung\b|\bihre zustimmung ist erforderlich\b|"
    r"\b(?:versicherungsschein|deckungszusage|payout has started|tax collection update|pending request)\b|"
    r"\b(?:privacy policy|automatic renewal of your subscription)\b|"
    r"\b(?:you(?:['’]ve| have) been granted access|app store connect api access request approved)\b|"
    r"\b(?:your claude api credits|mit deinem apple account wurde vor kurzem ein artikel geladen)\b|"
    r"\b(?:your project .{0,90} was upgraded to the pay-as-you-go|"
    r"cloud firestore database (?:has expired|is expiring))\b|"
    r"\bbenutzername und passwort erfolgreich vergeben\b|"
    r"\b(?:ihre persönlichen informationen wurden aktualisiert|"
    r"freistellungsauftrag aktualisieren|ihr konto\s*[-–]\s*ihre sicherheit)\b|"
    r"\binkasso\b.{0,90}\bkonto ausgleichen\b|"
    r"\b(?:did you just log in|aktivieren sie ihren account|we got hacked)\b|"
    r"\b(?:änderung ihrer bankverbindung|bestätigung ihrer (?:zahlweise|e-mail-adresse))\b|"
    r"\byour .{1,50} account is ready\b|"
    r"\b(?:eta (?:security code|application|payment confirmation)|bank card update confirmation|"
    r"activa tu cuenta|ihre anmeldung am webshop|dein konto läuft bald ab|"
    r"account was linked to your organization|bitte e-mail-adresse bestätigen|"
    r"verification successful for google student offers|deine kündigungsanfrage|"
    r"rückzahlung zu ihrer bestellung|"
    r"important changes to our t&cs|new tos & plans|"
    r"you(?:['’]ve| have) unlocked monthly google cloud credits)\b|"
    r"^dosv:\s*(?:zulassung liegt vor|abschließen ihrer registrierung)\b",
    re.IGNORECASE,
)
ACCOUNT_ACCESS_SUBJECT = re.compile(
    r"\b(?:security code|sicherheitscode|sicherheitswarnung|bestätigungscode|"
    r"activation code|einmalcode|one[ -]time code|passcode|login code|code zum einloggen|freischaltcode|"
    r"password reset|reset your password|password has been changed|"
    r"passwort (?:geändert|zurücksetzen|zurück)|neues passwort|"
    r"new login to your|login mit neuem gerät|information über login|recent sign-in|"
    r"konto(?:wiederherstellung|sicherheit)|änderung in ihren login-einstellungen)\b|"
    r"\bpasskey\b.{0,85}\b(?:added|hinzugefügt|eingerichtet|aktiviert|entfernt)\b|"
    r"\bset up a passkey for\b|"
    r"\b(?:just checking[—–-]was this you|neue anmeldung (?:auf|mit|in)|"
    r"anmeldung auf neuem gerät|erfolgreiche anmeldung|neue login-aktivität|"
    r"sign-in from new location|new login from|new web login|(?:new|unrecognized) device (?:signed|logged) in|"
    r"sign[ -]in code|confirmation code|digit code|einmaliger code|login attempt|"
    r"verify your (?:recovery )?email|e-mail-adresse verifizieren|new two-factor authentication factor)\b|"
    r"\b(?:oauth application|personal access token(?: \(classic\))?|"
    r"ssh authentication public key|(?:an? )?email address)\s+(?:was|has been) (?:added|removed)\b|"
    r"\b(?:is requesting updated permissions|externes konto hinzugefügt|"
    r"sicherheitsfaktor geändert|neue apps wurden mit ihrem microsoft-konto verbunden|"
    r"passwort(?: wurde)? geändert|(?:das )?passwort.{0,45}wurde aktualisiert|"
    r"lost password|your .{1,25} password is updated|passwort ändern|"
    r"ihr neues .{1,25}passwort|verifizierungscode|email verification|"
    r"recover your .{1,30}account|kontowiederherstellungsanforderung|"
    r"authentifizieren ihrer e-mail-adresse|bestätige (?:bitte )?deine (?:e-)?mail-adresse|"
    r"login ist eingerichtet|please activate your .{1,30}account|"
    r"kundenkonto anlage und passwortwahl bestätigen|"
    r"anwendung wurde zu ihrem konto hinzugefügt|registrierung bestätigen|"
    r"oauth application approval|a third-party github application has been added|"
    r"a google identity was just linked to your github account|"
    r"publicly accessible google api key|(?:secret|deploy token) exposed on github|"
    r"archive of google data requested|couldn['’]t export a copy of your google data)\b|"
    r"\bkarte\b.{0,70}\b(?:zu apple pay hinzugefügt|aus apple pay entfernt)\b|"
    r"\bänderung (?:deines|ihres) .{0,35}kundenkontos\b|"
    r"\b(?:apple-id|apple account) wurde verwendet.{0,70}\banzumelden\b|"
    r"\b(?:wo ist\?.{0,5} wurde deaktiviert|ein ton wurde auf .{0,60} abgespielt)\b|"
    r"\bkonto\b.{0,30}\b(?:geändert|wiederhergestellt)\b|"
    r"^(?:amazon\.(?:de|co\.uk):\s*anmelden|(?:dein|ihr) code lautet:)",
    re.IGNORECASE,
)
RESOURCE = re.compile(
    r"whitepaper|guidebook|cheat[ -]?sheet|\bpdf\b|textbook|benchmark|"
    r"developer newsletter|architecture|architektur|explained|tutorial|playbook|"
    r"evaluation|evals|how (?:it|.+) works|\b(?:free templates?|production-ready code templates?)\b",
    re.IGNORECASE,
)
RESOURCE_TEASER = re.compile(
    r"\b(?:geschenk für dich|gift for you|free e-?book|kostenloses e-?book|free .{0,40}training|"
    r"smart citations? in zotero)\b",
    re.IGNORECASE,
)
OFFER_OR_INVITE = re.compile(
    r"preisverfall|preisalarm|preiswecker|im preis gesunken|wunschpreis|target price|"
    r"price (?:alert|drop)|jetzt ab .+\bvorher\b|"
    r"\b(?:invited|einladung|rsvp|webinar)\b",
    re.IGNORECASE,
)
WEBINAR_IN_PREVIEW = re.compile(r"\blive[- ]webinar\b", re.IGNORECASE)
FLAT_SENDER = re.compile(r"(?:^|\s)([^\s@<>,;]+@[^\s@<>,;]+)$")

CONFIG = Path.home() / ".config/sjel/mail-triage.json"
EXAMPLE = Path(__file__).resolve().parents[2] / "rules.example.json"


@dataclass(frozen=True)
class SenderRules:
    """Private rules by sender address. Each pattern applies to the subject, without case."""

    # Newsletters that collect links. Only a source scan is useful.
    source_roundups: list[str]
    # Notices from an account that need a look.
    follow_up: dict[str, str]
    # Subjects to file before archiving.
    file_first: dict[str, str]
    # Recurring mail to archive at any age.
    current: dict[str, str]
    # Promotions to archive from the year before.
    older_promotions: dict[str, str]


@cache
def load_sender_rules(path):
    """Read the sender rules. There is no default, so a missing file stops the command."""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        rules = SenderRules(**data)
        for patterns in (
            rules.follow_up,
            rules.file_first,
            rules.current,
            rules.older_promotions,
        ):
            for pattern in patterns.values():
                re.compile(pattern)
    except FileNotFoundError:
        raise ValueError(
            f"no sender rules in {path}. Copy {EXAMPLE} there and edit it."
        ) from None
    except (ValueError, TypeError, AttributeError, re.error) as error:
        raise ValueError(f"check the sender rules in {path}: {error}") from error
    return rules


def matches(patterns, sender, subject):
    pattern = patterns.get(sender)
    return bool(pattern and re.search(pattern, subject, re.IGNORECASE))


def sender_address(header):
    header = header.strip()
    # Gmail summaries may flatten "Display Name <address>" to "Display Name address".
    flat_sender = (
        FLAT_SENDER.search(header)
        if "<" not in header and header.count("@") == 1
        else None
    )
    return (flat_sender[1] if flat_sender else parseaddr(header)[1]).lower()


def classify(message, as_of):
    rules = load_sender_rules(CONFIG)
    required = (
        "id",
        "thread_id",
        "from_",
        "subject",
        "labels",
        "has_attachment",
        "email_ts",
    )
    if any(key not in message for key in required):
        return "review", "incomplete_metadata"

    subject = message["subject"]
    sender = sender_address(message["from_"])
    labels = set(message["labels"])
    received = date.fromisoformat(message["email_ts"][:10])
    preview = message.get("snippet", "")
    if "INBOX" not in labels or received > as_of or "@" not in sender:
        return "review", "check_message_state"
    if (
        labels & {"STARRED", "SENT", "DRAFT"}
        or message["has_attachment"]
        or message.get("attachments")
    ):
        return "keep", "star_thread_activity_or_attachment"
    if (
        HELD_SUBJECT.search(subject)
        or ADDITIONAL_PROTECTED_SUBJECT.search(subject)
        or ACCOUNT_ACCESS_SUBJECT.search(subject)
        or ACTION_IN_PREVIEW.search(subject)
        or ACTION_IN_PREVIEW.search(preview)
    ):
        return "keep", "possible_action_or_evidence"
    if matches(rules.follow_up, sender, subject):
        return "keep", "check_account_follow_up"
    if (
        RESOURCE.search(subject)
        or RESOURCE.search(preview)
        or RESOURCE_TEASER.search(subject)
        or matches(rules.file_first, sender, subject)
    ):
        return "file_then_archive", "inspect_source_and_existing_owner"
    if OFFER_OR_INVITE.search(subject) or WEBINAR_IN_PREVIEW.search(preview):
        return "review", "check_offer_or_invitation"

    if sender in rules.source_roundups:
        return "review", "scan_roundup_for_sources"

    if matches(rules.current, sender, subject):
        return "archive", "matched_recurring_template"
    if received.year < as_of.year and "CATEGORY_PROMOTIONS" in labels:
        if matches(rules.older_promotions, sender, subject):
            return "archive", "matched_older_promotion"
        return "review", "older_promotion_needs_content_check"

    return "review", "no_known_template"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--as-of", type=date.fromisoformat, required=True)
    args = parser.parse_args()
    payload = json.load(sys.stdin)
    messages = payload["emails"] if isinstance(payload, dict) else payload
    rows = []
    for message in messages:
        try:
            action, reason = classify(message, args.as_of)
        except ValueError as error:
            parser.error(str(error))
        rows.append(
            {
                "message_id": message.get("id"),
                "thread_id": message.get("thread_id"),
                "action": action,
                "reason": reason,
            }
        )
    json.dump(
        {"counts": dict(Counter(row["action"] for row in rows)), "proposals": rows},
        sys.stdout,
        ensure_ascii=False,
        indent=2,
    )
    print()


if __name__ == "__main__":
    main()
