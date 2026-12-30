"""Prepare the mail review of the Sjel app: one row for each thread, with a proposal and what the rules could read.

Fixed rules only. A field that a rule cannot read for sure stays empty, and the owner corrects the rest.
"""

from datetime import date
import re
from urllib.parse import quote

from .body_review import SIGNALS, mime_text
from .gmail import PROTECTED
from .rules import (
    ACCOUNT_ACCESS_SUBJECT,
    ACTION_IN_PREVIEW,
    OFFER_OR_INVITE,
    classify,
    sender_address,
)
from .trash import block_reason


PREVIEW_LENGTH = 1200
MOST_CAREFUL = ("keep", "review", "file_then_archive", "archive")
PROPOSAL = {"file_then_archive": "file"}
REASONS = {
    "incomplete_metadata": "Gmail left out a detail",
    "check_message_state": "Check where this mail is",
    "star_thread_activity_or_attachment": "It has a star, an answer or an attachment",
    "possible_action_or_evidence": "It can need an action or be a receipt",
    "check_account_follow_up": "A notice from an account that you follow",
    "inspect_source_and_existing_owner": "It can hold a source to keep",
    "check_offer_or_invitation": "An offer or an invitation",
    "scan_roundup_for_sources": "A newsletter with links",
    "matched_recurring_template": "Routine mail that you archive",
    "matched_older_promotion": "An old promotion",
    "older_promotion_needs_content_check": "An old promotion that no rule knows",
    "no_known_template": "No rule knows this mail",
}
# Says more than the two broad reasons above, when a rule knows what the mail can become.
RESULT_REASONS = {
    "task": "It asks for something",
    "event": "It names an event and its day",
    "gear": "An order with its price",
    "booking": "A booking",
}
TRASH_REASONS = {
    "thread_changed_or_multiple_messages": "The thread has more than one message",
    "attachment_or_unchecked_metadata": "It has an attachment",
    "protected_or_outside_inbox": "It has a star or an own message",
    "source_signal_requires_filing": "Save what is useful first",
}

# --- Text ------------------------------------------------------------------------------------------

HTML = re.compile(r"<(?:html|body|div|table|p|br|span|a)\b", re.I)
INVISIBLE = re.compile(r"[\u00ad\u034f\u200b-\u200f\u2060\ufeff]")
LONG_LINK = re.compile(r"https?://(?:www\.)?([^\s/<>\"')\]]+)[^\s<>\"')\]]*")
MARKDOWN_LINK = re.compile(r"!?\[([^\[\]]*)\]\(\s*https?://[^)]*\)")
SECRET = re.compile(
    r"\b(pin|tan|passcode|password|passwort|einmalcode|(?:security|verification|login|sign-in|sicherheits|bestätigungs) ?-?code)"
    r"(\s*(?:is|lautet|ist)?\s*[:=]?\s*)(?=[\w-]*\d)[\w-]{4,12}\b",
    re.I,
)


def body_text(message):
    """The text of a message, line by line. HTML loses its tags, and nothing is loaded."""
    parts = []
    if message.get("payload"):
        payload = message["payload"]
        parts = [text for text, _ in mime_text(payload)]
    elif body := message.get("body"):
        kind = "text/html" if HTML.search(body) else "text/plain"
        parts = [
            t for t, _ in mime_text({"mime_type": kind, "body": {"content": body}})
        ]
    # A mail often holds the same text twice, as plain text and as HTML. The first one reads better.
    text = next((part for part in parts if part.strip()), message.get("snippet", ""))
    lines = [" ".join(line.split()) for line in INVISIBLE.sub("", text).splitlines()]
    return re.sub(r"\n{3,}", "\n\n", "\n".join(lines)).strip()


def shown(text):
    """Short text for the screen: a link is its host, and a code is hidden."""
    text = MARKDOWN_LINK.sub(lambda match: match[1], text)
    text = LONG_LINK.sub(lambda match: match[1], text)
    text = SECRET.sub(lambda match: f"{match[1]}{match[2]}•••", text)
    if len(text) <= PREVIEW_LENGTH:
        return text
    return text[:PREVIEW_LENGTH].rsplit(maxsplit=1)[0] + " …"


# --- Facts -----------------------------------------------------------------------------------------

MONTHS = {
    name: number
    for number, names in enumerate(
        (
            "january januar jan",
            "february februar feb",
            "march märz mar mär",
            "april apr",
            "may mai",
            "june juni jun",
            "july juli jul",
            "august aug",
            "september sept sep",
            "october oktober oct okt",
            "november nov",
            "december dezember dec dez",
        ),
        1,
    )
    for name in names.split()
}
MONTH = "|".join(sorted(MONTHS, key=len, reverse=True))
DAY = re.compile(
    r"\b(?P<iso>\d{4}-\d\d-\d\d)\b|"
    r"\b(?P<d1>\d{1,2})\.\s?(?P<m1>\d{1,2})\.(?P<y1>\d{4}|\d{2}(?!\d|:))?(?!\d)|"
    rf"\b(?P<d2>\d{{1,2}})(?:\.|st|nd|rd|th)?\s(?:of\s)?(?P<n2>{MONTH})\b\.?(?:,?\s(?P<y2>\d{{4}}))?|"
    rf"\b(?P<n3>{MONTH})\.?\s(?P<d3>\d{{1,2}})(?:st|nd|rd|th)?\b(?:,?\s(?P<y3>\d{{4}}))?",
    re.I,
)
CLOCK = re.compile(
    r"\b([01]?\d|2[0-3]):([0-5]\d)(?:\s?([ap]m)\b)?|\b([01]?\d|2[0-3]) uhr\b", re.I
)
AMOUNT = re.compile(
    r"(?P<c1>€|\$|£|\b(?:EUR|USD|GBP|CHF)\b)\s?(?P<n1>\d[\d.,]*\d|\d)|"
    r"(?P<n2>\d[\d.,]*\d|\d)\s?(?P<c2>€|£|(?:EUR|USD|GBP|CHF|Euro)\b)",
    re.I,
)
CURRENCY = {"€": "EUR", "EURO": "EUR", "$": "USD", "£": "GBP"}
TOTAL = re.compile(
    r"\b(?:(?:grand |order )?total|gesamt(?:betrag|summe|preis)?|summe|amount|betrag)\b",
    re.I,
)
DUE = re.compile(
    r"\b(?:due(?: date| by| on)?|before|by|until|no later than|deadline|expires?(?: on)?|"
    r"zahlbar bis|fällig(?: am| bis)?|spätestens|bis(?: zum)?|frist|läuft (?:am )?)\b",
    re.I,
)
WHEN = re.compile(
    r"^\W*(?:when|date(?: and time)?|starts?|datum|wann|beginn|termin|departure|abfahrt|abflug|check-?in|anreise)\b\W",
    re.I | re.M,
)
WHERE = re.compile(
    r"^\W*(?:where|location|venue|address|place|ort|wo|veranstaltungsort|adresse|hotel)\s*:\s*(.{2,120})$",
    re.I | re.M,
)
ITEM = re.compile(
    r"^\W*(?:(?:item|product|artikel|produkt)\s*:\s*|1\s?[x×]\s+)(.{2,120})$",
    re.I | re.M,
)


def days(text, sent):
    """Each date in the text with its place. A date without a year is the next one after the mail."""
    for match in DAY.finditer(text):
        part = match.groupdict()
        try:
            if part["iso"]:
                yield match, date.fromisoformat(part["iso"])
                continue
            day = int(part["d1"] or part["d2"] or part["d3"])
            name = part["n2"] or part["n3"]
            month = MONTHS[name.lower()] if name else int(part["m1"])
            year = part["y1"] or part["y2"] or part["y3"]
            if year:
                yield (
                    match,
                    date(int(year) + (2000 if len(year) == 2 else 0), month, day),
                )
            else:
                found = date(sent.year, month, day)
                yield match, found if found >= sent else date(sent.year + 1, month, day)
        except ValueError:
            continue


def due_day(text, sent):
    """A date counts as a deadline only right after a word that says so."""
    for match, day in days(text, sent):
        if day >= sent and DUE.search(text[max(0, match.start() - 25) : match.start()]):
            return match, day
    return None, None


def event_day(text, sent):
    """The date on a line such as `When: …`, else the only future date of the mail."""
    found = [(match, day) for match, day in days(text, sent) if day >= sent]
    for match, day in found:
        line = text.rfind("\n", 0, match.start()) + 1
        if WHEN.match(text[line : match.end()]):
            return match, day
    return found[0] if len({day for _, day in found}) == 1 else (None, None)


def clock(text, match):
    """The time on the line of a date."""
    end = text.find("\n", match.end())
    found = CLOCK.search(text[match.end() : end if end >= 0 else len(text)])
    return found and clock_text(found)


def clock_text(found):
    """A match of `CLOCK` as `HH:MM`."""
    hour, minute = int(found[1] or found[4]), int(found[2] or 0)
    if found[3]:
        hour = hour % 12 + (12 if found[3].lower() == "pm" else 0)
    return f"{hour:02}:{minute:02}"


def number(text):
    """`1.234,50` and `1,234.50` as `1234.50`. Nil when the separators do not decide it."""
    decimal = re.search(r"[.,](\d{2})$", text)
    whole = text[: decimal.start()] if decimal else text
    if not re.fullmatch(r"\d{1,3}(?:[.,]\d{3})*|\d+", whole):
        return None
    return re.sub(r"[.,]", "", whole) + (f".{decimal[1]}" if decimal else "")


def amount(text):
    """The amount after a word such as Total, else the only amount of the mail."""
    found = []
    for match in AMOUNT.finditer(text):
        sign = (match["c1"] or match["c2"]).upper()
        if value := number(match["n1"] or match["n2"]):
            line = text.rfind("\n", 0, match.start()) + 1
            total = bool(TOTAL.search(text[line : match.start()]))
            found.append((total, value, CURRENCY.get(sign, sign)))
    totals = [row[1:] for row in found if row[0]]
    if totals:
        return totals[-1]
    return found[0][1:] if len({row[1:] for row in found}) == 1 else (None, None)


# --- The result ------------------------------------------------------------------------------------

BOOKING = re.compile(
    r"\b(?:buchungsbestätigung|booking confirm\w+|reservation confirm\w+|confirming your reservation|"
    r"buchung (?:(?:ist|wurde) )?bestätigt|booking is confirmed|e-?ticket|online-?ticket|boarding pass|bordkarte|fahrkarte|itinerary|reiseplan|"
    r"your (?:flight|train|ferry|hotel|stay) (?:to|in|at)|(?:ihre?|deine?) (?:reise|fahrt|flug|bahnreise) (?:nach|am))\b",
    re.I,
)
EVENT = re.compile(
    r"\b(?:invit(?:ed|ation)|einladung|rsvp|webinar|meetup|concert|konzert|workshop|conference|konferenz|"
    r"your (?:event )?tickets?|registration confirmed|anmeldebestätigung|save the date|registered for)\b",
    re.I,
)
PURCHASE = re.compile(
    r"\b(?:order confirm\w+|your order|thanks for your (?:order|purchase)|purchase confirm\w+|"
    r"bestellbestätigung|(?:ihre?|deine?) bestellung|kaufbestätigung|kaufbeleg)\b",
    re.I,
)
CHANGED = re.compile(
    r"\b(?:cancelled|canceled|storniert|stornierung|refund|rückerstattung|rückzahlung|flugplanänderung|rescheduled|verschoben)\b",
    re.I,
)
REPLY = re.compile(r"^\s*(?:(?:re|fwd?|aw|wg)\s*:\s*)+", re.I)
SHOP_WORDS = re.compile(
    r"^(?:(?:order confirm\w+|purchase confirm\w+|bestellbestätigung|kaufbestätigung)\s*(?:for|für|:|–|-)?\s*)",
    re.I,
)
UNSAFE_NAME = re.compile(r"[\[\]|#^\r\n]+")


def record_name(text):
    """A record takes no signs of a link in its name."""
    return " ".join(UNSAFE_NAME.sub(" ", REPLY.sub("", text)).split())[:160]


# --- A booking --------------------------------------------------------------------------------------

# A subject names one kind, else the sender, else the text. Two kinds in one of them decide nothing.
MODES = {
    "train": re.compile(
        r"\b(?:trains?|rail(?:way)?|zug|zugfahrt|bahn(?:reise|fahrt|ticket)?|eurostar)\b",
        re.I,
    ),
    "flight": re.compile(
        r"\b(?:flights?|flug(?:reise|ticket|buchung|nummer)?|airlines?|airways|abflug|boarding pass|bordkarte)\b",
        re.I,
    ),
    "bus": re.compile(r"\b(?:bus|fernbus|busfahrt|flixbus)\b", re.I),
    "ferry": re.compile(r"\b(?:ferry|fähre|crossing|überfahrt)\b", re.I),
    "hotel": re.compile(
        r"\b(?:hotel|hostel|guest ?house|apartment|ferienwohnung|unterkunft|accommodation|"
        r"your stay|übernachtung(?:en)?|nights|check-?out|abreise)\b",
        re.I,
    ),
}
# In a hotel mail, the arrival is the start and the departure is the end.
START, END = r"departure|departs?|abfahrt|abflug", r"arriv(?:al|es)|ankunft"
STAY_START = r"check-?in|arrival|anreise|ankunft"
STAY_END = r"check-?out|departure|abreise"
FROM, TO = r"from|von|origin|startbahnhof", r"to|nach|destination|zielbahnhof|ziel"
HOTEL = r"hotel(?:name)?|property|accommodation|unterkunft"
ADDRESS = r"where|location|address|ort|adresse"
FORWARDED = re.compile(r"^\W*(?:subject|betreff|sent|gesendet)\s*:", re.I | re.M)
REFERENCE = re.compile(
    r"\b(?i:(?:booking|reservation|confirmation) (?:reference|code|number|no\.?|id)(?: (?:number|code))?|"
    r"reference(?: (?:number|code|no\.?))?|record locator|pnr|buchungs(?:nummer|code)|buchungsreferenz|"
    r"reservierungs(?:nummer|code)|bestätigungsnummer|auftragsnummer)"
    r"\s*(?i:is|ist|lautet)?\s*[:#]?\s*(?P<value>[A-Z0-9][A-Z0-9.-]{3,22}[A-Z0-9])\b"
)
NUMBERS = {
    "train": re.compile(
        r"\b(?P<value>(?:ICE|IC|ECE|EC|RJX|RJ|NJ|EN|TGV|FLX|IRE|RE|RB) ?\d{1,5})\b"
    ),
    "flight": re.compile(
        r"\b(?i:flight(?: number| no\.?)?|flug(?:nummer)?)\s*[:#]?\s*(?P<value>(?:[A-Z]{2}|[A-Z]\d|\d[A-Z]) ?\d{1,4})\b"
    ),
}
# Each word has a capital, so that the end of a sentence never counts as a place.
PLACE = (
    r"[A-ZÄÖÜ][^\W\d]+(?:[ -](?:(?:de|la|le|of|upon|der|den) )?[A-ZÄÖÜ][^\W\d]+){0,3}"
)
ROUTE = re.compile(
    rf"(?:^|[:|–-] |\b(?:from|von|for|für) )(?P<start>{PLACE}) (?:to|nach|→|->) (?P<end>{PLACE})$"
)
TARGET = re.compile(
    rf"\b(?i:flight|train|ferry|bus|flug|zugfahrt|fahrt|reise) (?:to|nach) (?P<end>{PLACE})$"
)


def single(values):
    """The value when there is exactly one, however often the mail says it."""
    found = set(values)
    return found.pop() if len(found) == 1 else None


def labelled(text, label, needs_colon=True):
    """What stands after a label at the start of a line, or on the next line when the label stands alone."""
    pattern = re.compile(
        rf"^\W*(?:{label})(?: (?:date|time|datum))?\b(?P<colon>\W*?:)?(?P<rest>.*)$",
        re.I,
    )
    lines = [line for line in text.splitlines() if line.strip()]
    for index, line in enumerate(lines):
        if not (match := pattern.match(line)):
            continue
        rest = match["rest"].strip(" *_")
        if not rest:
            yield " ".join(lines[index + 1 : index + 2]).strip(" *_")
        elif match["colon"] or not needs_colon:
            yield rest


def spot(text, label):
    """The only place after a label. A line with a time, a mail address or a long text is none."""
    return single(
        " ".join(LONG_LINK.sub("", value).split())
        for value in labelled(text, label)
        if value and len(value) <= 80 and "@" not in value and not CLOCK.search(value)
    )


def moment(lines, sent):
    """The only day and the only time in some lines, each one alone."""
    lines = list(lines)
    return (
        single(day for line in lines for _, day in days(line, sent) if day >= sent),
        single(
            time
            for line in lines
            for match in CLOCK.finditer(line)
            if (time := clock_text(match))
        ),
    )


def travel_mode(subject, sender, text):
    for part in (subject, sender, text):
        if found := [mode for mode, words in MODES.items() if words.search(part)]:
            return found[0] if len(found) == 1 else None
    return None


def booking_facts(message, subject, text):
    """What the rules can read for a leg or a stay of a trip. Two journeys in one mail leave their fields empty."""
    sent = date.fromisoformat(message["email_ts"][:10])
    whole = f"{subject}\n{text}"
    mode = travel_mode(subject, display_name(message["from_"]), text)
    is_stay = mode == "hotel"
    start = end = (None, None)
    if mode:
        # `Departure Saturday, 14 February` needs no colon, because only a day and a time count.
        labels = (STAY_START, STAY_END) if is_stay else (START, END)
        start, end = (moment(labelled(text, label, False), sent) for label in labels)
    if not start[0] and not any(labelled(text, START, False)):
        # Without a label, the only future day counts, unless it is a deadline.
        found = [(match, day) for match, day in days(whole, sent) if day >= sent]
        day = single(day for _, day in found)
        if day and not due_day(whole, sent)[1]:
            start = (
                day,
                start[1] or single(filter(None, (clock(whole, m) for m, _ in found))),
            )
    if start[0] and end[0] and end[0] < start[0]:
        end = (None, None)

    origin = target = name = None
    if is_stay:
        name = spot(text, HOTEL)
        if not name and (words := BOOKING.search(subject)):
            rest = re.sub(
                r"^\W*(?:(?:at|for|bei|für)\b)?\W*", "", subject[words.end() :]
            )
            name = rest if re.fullmatch(PLACE, rest) else None
    elif mode:
        if not FORWARDED.search(text):
            origin, target = spot(text, FROM), spot(text, TO)
        if route := ROUTE.search(subject):
            origin, target = origin or route["start"], target or route["end"]
        elif route := TARGET.search(subject):
            target = target or route["end"]
    numbers = NUMBERS.get(mode)
    return {
        "mode": mode,
        "number": numbers
        and single(" ".join(m["value"].split()) for m in numbers.finditer(whole)),
        "name": name,
        "from": origin,
        "to": target,
        "address": spot(text, ADDRESS),
        "day": start[0] and start[0].isoformat(),
        "time": start[1],
        "end_day": end[0] and end[0].isoformat(),
        "end_time": end[1],
        # Letters alone can be a word, so they count only as a code of six at the end of a line.
        "reference": single(
            match["value"]
            for match in REFERENCE.finditer(whole)
            if re.search(r"\d", match["value"])
            or re.match(r"[A-Z]{6}[ .]*$", whole[match.start("value") :], re.M)
        ),
    }


def suggest(message, text, action):
    """The record that this mail could become, or `none`, with the fields that a rule could read."""
    sent = date.fromisoformat(message["email_ts"][:10])
    subject = message["subject"]
    whole = f"{subject}\n{text}"
    value, currency = amount(text)
    facts = {
        "name": record_name(subject),
        "place": None,
        "amount": value,
        "currency": currency,
    }

    # Only for a booking and an event. In an order, the address is the one of the owner.
    where = WHERE.search(text)
    place = (
        " ".join(LONG_LINK.sub("", where[1]).split()).strip(" *_") if where else None
    )

    def result(kind, match=None, day=None, **more):
        return {
            "kind": kind,
            **facts,
            "day": day.isoformat() if day else None,
            "time": clock(whole, match) if match else None,
            **more,
        }

    due_match, due = due_day(whole, sent)
    if not CHANGED.search(subject):
        match, day = event_day(whole, sent)
        if BOOKING.search(subject):
            trip = booking_facts(message, record_name(subject), text)
            found = result("booking", match, day, place=place, booking=trip)
            # A hotel mail names its last day `Departure`, so the first day of the booking counts.
            return found | (
                trip["day"] and {key: trip[key] for key in ("day", "time")} or {}
            )
        if PURCHASE.search(subject) and value:
            item = ITEM.search(text)
            name = record_name(item[1]) if item else ""
            return result("gear", name=name or record_name(SHOP_WORDS.sub("", subject)))
        # Without a day it is an advert for events, not an event.
        if day and (
            EVENT.search(subject) or SIGNALS["event_confirmation"].search(text)
        ):
            return result("event", match, day, place=place)
    asks = any(
        SIGNALS[name].search(whole)
        for name in ("account_action", "direct_question", "deadline", "event_change")
    )
    routine = action == "archive" or OFFER_OR_INVITE.search(subject)
    if CHANGED.search(subject) or (
        not routine and (due or asks or ACTION_IN_PREVIEW.search(whole))
    ):
        return result("task", due_match, due)
    if action == "file_then_archive":
        return result("note")
    return result("none")


# --- The queue -------------------------------------------------------------------------------------


def link(message):
    """The thread in Gmail. It stays valid after archiving."""
    return f"https://mail.google.com/mail/#all/{quote(message['thread_id'], safe='')}"


def display_name(header):
    address = sender_address(header)
    name = re.sub(r"<[^<>]*>", "", header).replace('"', "").strip()
    if name.lower().endswith(address):
        name = name[: len(name) - len(address)].strip()
    return name or address


def row(messages, as_of):
    messages = sorted(messages, key=lambda message: message["email_ts"])
    inbox = [m for m in messages if "INBOX" in m["labels"]]
    newest = inbox[-1]
    # An answer or a star anywhere protects the whole thread.
    labels = {label for message in messages for label in message["labels"]}
    protected = labels & PROTECTED
    checked = [{**m, "labels": sorted({*m["labels"], *protected})} for m in inbox]
    action, reason = min(
        (classify(m, as_of) for m in checked),
        key=lambda found: MOST_CAREFUL.index(found[0]),
    )
    hidden = bool(ACCOUNT_ACCESS_SUBJECT.search(newest["subject"]))
    text = "" if hidden else body_text(newest)
    thread = {
        "id": newest["thread_id"],
        "messages": [
            {
                "id": m["id"],
                "label_ids": m["labels"],
                "has_attachment": m["has_attachment"],
            }
            for m in messages
        ],
    }
    blocked = block_reason(
        {
            "thread": thread,
            "review": {"kind": "newsletter", "outcome": "nothing_to_keep"},
        },
        checked[-1],
        as_of,
        "inbox",
    )
    suggestion = None if hidden else suggest(newest, text, action)
    why = REASONS[reason]
    if suggestion and reason in {"no_known_template", "possible_action_or_evidence"}:
        why = RESULT_REASONS.get(suggestion["kind"], why)
    return {
        "id": newest["thread_id"],
        "message_ids": [m["id"] for m in inbox],
        "sender": display_name(newest["from_"]),
        "address": sender_address(newest["from_"]),
        "subject": " ".join(newest["subject"].split()) or "No subject",
        "date": newest["email_ts"],
        "link": link(newest),
        "proposal": PROPOSAL.get(action, action),
        "reason": why,
        "preview": shown(text),
        "is_hidden": hidden,
        "suggestion": suggestion,
        "trash_blocked": blocked
        and (TRASH_REASONS.get(blocked) or REASONS.get(blocked) or "Check it first"),
        "trash_after_saving": blocked == "source_signal_requires_filing",
    }


def build(messages, as_of=None):
    """One row for each thread with a message in the inbox, the newest first."""
    as_of = as_of or date.today()
    threads = {}
    for message in messages:
        threads.setdefault(message["thread_id"], []).append(message)
    rows = [
        row(group, as_of)
        for group in threads.values()
        if any("INBOX" in message["labels"] for message in group)
    ]
    rows.sort(key=lambda found: found["date"], reverse=True)
    return {"mails": rows}
