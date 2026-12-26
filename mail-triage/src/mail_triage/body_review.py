"""Extract review signals from Gmail MIME content, without opening links."""

from base64 import b64decode
from html import unescape
from html.parser import HTMLParser
import re


SIGNALS = {
    "account_action": re.compile(
        r"\b(?:review your account security|new sign[ -]in|if you (?:do not recognize|did not request)|"
        r"verify your identity|complete your tax (?:details|information)|confirm your (?:signup|subscription)|"
        r"(?:confirm|verify) (?:your student status|(?:that )?you(?:['’]re| are) a student)|"
        r"steuerdaten (?:noch nicht|vervollständigen)|einwilligung (?:läuft|endet)|"
        r"(?:ihre|deine) zustimmung.{0,110}\b(?:eingegangen|erhalten|bestätigt)|"
        r"verlängerung (?:deiner|ihrer) einwilligung|(?:deine|ihre) einwilligung (?:zu )?erneuern|"
        r"personal access token.{0,85}(?:added|created)|"
        r"neues schreiben (?:in|zur)|bestätige deine anmeldung|"
        r"post-box.{0,65}\bkontoauszug|"
        r"monatsabrechnung liegt|automatische verlängerung|kündige vor ablauf|"
        r"(?:submit|complete).{0,55}(?:offer of admission|admission form)|"
        r"accept/decline offer of admission)\b",
        re.I,
    ),
    "personal_share": re.compile(
        r"\b(?:shared (?:new )?(?:photos|a photo|an album) with you|"
        r"(?:fotos|ein album) mit dir geteilt)\b",
        re.I,
    ),
    "direct_question": re.compile(r"\bwhat are you hoping to use it for\b", re.I),
    "event_change": re.compile(
        r"\b(?:the correct dates? (?:are|is)|(?:the event|your booking) (?:has been|was) rescheduled|"
        r"your flights?(?:\(s\))?.{0,85}\b(?:has|have) been (?:<|&lt;)?(?:cancelled|canceled|rescheduled))\b",
        re.I,
    ),
    "event_confirmation": re.compile(
        r"\b(?:you(?:['’]re| are) registered for|your registration (?:is|has been) confirmed|"
        r"thanks for registering for|your event ticket|deine anmeldung wurde bestätigt|"
        r"du bist (?:jetzt )?für .{1,80} angemeldet)\b",
        re.I,
    ),
    "deadline": re.compile(
        r"\b(?:verfallende (?:prämien)?punkte|punkte verfallen|miles (?:will )?expire|"
        r"(?:license|licence|consent|subscription|reward points) (?:will )?expires?|"
        r"(?:reply|respond|rsvp|register|apply|submit) (?:before|by|no later than)|"
        r"(?:anmelden|anmeldung|rückmeldung|bewerbung) (?:bitte )?(?:bis|spätestens)|"
        r"(?:konto|account).{0,55}(?:in \d+ tagen eingeschränkt|will be restricted))\b",
        re.I,
    ),
    "speaker_opportunity": re.compile(
        r"\b(?:call for (?:papers|speakers|proposals) is (?:now )?open|"
        r"(?:submit|send us) your (?:talk|speaker) proposal)\b",
        re.I,
    ),
    "personal_benefit": re.compile(
        r"\b(?:dein|ihr) persönliche[rsn]? guthabencode\b|"
        r"\byour (?:participation|attendance|completion) certificate is ready\b",
        re.I,
    ),
    "order_follow_up": re.compile(
        r"\b(?:um|damit wir) (?:sicherstellen|prüfen).{0,120}\b(?:bestellt|bestellung)\b"
        r".{0,170}\btelefonisch kontaktieren\b",
        re.I,
    ),
    "borrowed_equipment": re.compile(
        r"\b(?:you (?:decided to )?check(?:ed)? out|successfully checking out)"
        r"\s+(?:(?:some|the|your)\s+)?hardware\b",
        re.I,
    ),
    "resource": re.compile(
        r"\b(?:white\s?paper|guidebook|cheat[ -]?sheet|model card|open[ -](?:sourced?|weights?)|arxiv|"
        r"from scratch in (?:python|pytorch)|"
        r"(?:presentation|keynote|workshop) slides|"
        r"(?:repo(?:sitory)?|projekt) (?:on|auf) github|"
        r"(?:test|agent) harness|prd reviewer|[\w-]+kurs ist da|"
        r"lern(?:e)? musik mit|citation statements?|report page.{0,180}\b(?:citations?|citing author)|"
        r"career growth (?:tool|framework)|"
        r"architecture of managed agents|"
        r"hands-on tutorials|watch the (?:recording|replay)|on-demand webinar|aufzeichnung ansehen|"
        r"remote mcp servers?|mcp beta|cash\s*(?:&|and)\s*miles|"
        r"articlelink(?=\})|"
        r"(?:kostenlose[nr]?|free)\s+(?:[\w-]+\s+){0,3}communit(?:y|ies)|"
        r"free (?:[\w-]+ ){0,4}(?:courses?|training|reports?|guides?|videos?)|"
        r"download (?:our |the |this |your )?(?:free )?(?:e[ -]?book|guide|report|paper|pdf)|"
        r"(?:e[ -]?book|leitfaden|pdf)\b.{0,55}\b(?:kostenlos|herunterladen)|"
        r"(?:kostenlos|kostenloses)\b.{0,35}\b(?:e[ -]?book|leitfaden|pdf))\b",
        re.I,
    ),
}
RESOURCE_URL = re.compile(
    r"https?://(?:arxiv\.org/(?:abs|pdf)/|drive\.google\.com/file/d/|"
    r"docs\.google\.com/document/d/)[^\s\"'<>]+|"
    r"https?://[^\s\"'<>]+\.pdf(?:[?#][^\s\"'<>]*)?(?=[\s\"'<>)]|$)",
    re.I,
)


class MessageHTML(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.parts = []
        self.links = []
        self.hidden = None
        self.anchor = None

    def handle_starttag(self, tag, attrs):
        if tag in {"script", "style", "head", "template"} and not self.hidden:
            self.hidden = tag
        if tag == "a" and not self.hidden:
            self.end_anchor()
            href = dict(attrs).get("href")
            if href:
                self.anchor = href, len(self.parts)

    def handle_endtag(self, tag):
        if tag == self.hidden:
            self.hidden = None
        if tag == "a" and not self.hidden:
            self.end_anchor()

    def end_anchor(self):
        if self.anchor:
            href, start = self.anchor
            self.links.append((href, " ".join(self.parts[start:])))
            self.anchor = None

    def handle_data(self, data):
        if not self.hidden:
            self.parts.append(data)


def mime_text(part):
    for child in part.get("parts") or []:
        yield from mime_text(child)
    if part.get("filename") or part.get("mime_type") not in {"text/plain", "text/html"}:
        return
    body = part.get("body") or {}
    content = body.get("content")
    if not isinstance(content, str) or not content.strip():
        encoded = body.get("base64_url_content") or body.get("data")
        if not isinstance(encoded, str) or not encoded:
            return
        try:
            content = b64decode(
                encoded + "=" * (-len(encoded) % 4), altchars=b"-_", validate=True
            ).decode("utf-8")
        except ValueError:
            return
    if not content.strip():
        return
    if part.get("mime_type") == "text/plain":
        yield unescape(content), ()
    elif part.get("mime_type") == "text/html":
        parser = MessageHTML()
        parser.feed(content)
        parser.close()
        parser.end_anchor()
        yield " ".join(parser.parts), parser.links


def check_bodies(messages):
    checked = []
    seen = set()
    for message in messages:
        message_id = message.get("id")
        if not message_id or message_id in seen:
            raise ValueError("Body checks require unique message IDs")
        seen.add(message_id)
        findings = set()
        available = False
        for text, links in mime_text(message.get("payload") or {}):
            normalized = re.sub(
                r"\s+", " ", re.sub(r"[\u00ad\u034f\u200b-\u200f\ufeff]", "", text)
            )
            if not normalized.strip():
                continue
            available = True
            findings.update(
                name for name, pattern in SIGNALS.items() if pattern.search(normalized)
            )
            if RESOURCE_URL.search(normalized) or any(
                RESOURCE_URL.search(link) for link, _ in links
            ):
                findings.add("resource")
        checked.append(
            {
                "message_id": message_id,
                "findings": sorted(findings) if available else None,
            }
        )
    return checked
