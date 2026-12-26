"""Find possible Library references locally from Gmail MIME content."""

import os
from pathlib import Path
import re
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit

from .body_review import RESOURCE_URL, SIGNALS, mime_text


URL = re.compile(r"""https?://[^\s<>"'\])]+""", re.I)
SOURCE_TEXT = re.compile(
    r"\b(?:reports?|replays?|recordings?|white\s?papers?|e-?books?|tutorials?|guides?|courses?|"
    r"developer pack|open[ -]source|case stud(?:y|ies)|aufzeichnung|studie|leitfaden|"
    r"(?:read|view|see) (?:the )?(?:original|source|full article|full post)|"
    r"(?:view|watch) (?:on )?youtube)\b",
    re.I,
)
SOURCE_PATH = re.compile(
    r"/(?:articles?|blog|courses?|downloadable|films?|guides?|papers?|publications?|stories|"
    r"recordings?|replays?|reports?|tutorials?|webinars?|p)(?:/|$)",
    re.I,
)
MARKDOWN_LABEL = re.compile(r"\[([^\[\]]+)\]\($")
VIDEO_COUNT = {
    "two": 2,
    "three": 3,
    "four": 4,
    "five": 5,
    "six": 6,
    "seven": 7,
    "eight": 8,
    "nine": 9,
    "ten": 10,
}
VIDEO_COLLECTION = re.compile(
    rf"\b(?:(\d{{1,3}}|{'|'.join(VIDEO_COUNT)})\s+)?free youtube videos\b",
    re.I,
)
YOUTUBE_VIDEO = re.compile(
    r"^https?://(?:(?:www\.|m\.)?youtube\.com/(?:watch\?|shorts/)|youtu\.be/)",
    re.I,
)
YOUTUBE_PLAYLIST = re.compile(
    r"^https?://(?:(?:www\.|m\.)?youtube\.com/playlist\?list=)", re.I
)
SOCIAL_POST = re.compile(r"^https?://(?:www\.)?(?:instagram|facebook)\.com/", re.I)
DUOLINGO_LESSON = re.compile(
    r"^https?://(?:www\.)?duolingo\.com(/course/[a-z-]+/[a-z-]+)/?(?=[?#]|$)", re.I
)
BLOCKED_PATH = re.compile(
    r"/(?:unsubscribe|manage-preferences|email-preferences|preference[_-]center|opt-out|sign-in|signin|log-?in|"
    r"verify|confirmation|password-reset|checkout|web-version)(?:/|$)",
    re.I,
)
REDIRECT_PATH = re.compile(
    r"/(?:ls/click|tr/cl|click|track|tracking|redirect|ctc|wf/open)(?:/|$)", re.I
)
TRACKING_KEYS = {
    "fbclid",
    "gclid",
    "dclid",
    "igshid",
    "mc_cid",
    "mc_eid",
    "mkt_tok",
    "msclkid",
}
PRIVATE_KEYS = {
    "access_token",
    "auth",
    "code",
    "email",
    "email_address",
    "key",
    "session",
    "session_id",
    "signature",
    "sig",
    "token",
    "user_email",
}


def clean_url(raw):
    try:
        url = urlsplit(raw.rstrip(".,;"))
        host = url.hostname
        if (
            url.scheme not in {"http", "https"}
            or not host
            or url.username
            or url.password
        ):
            return None
        if (
            BLOCKED_PATH.search(url.path)
            or REDIRECT_PATH.search(url.path)
            or host.startswith(("click.", "links.", "link.", "trk.", "track."))
            or host.endswith(
                (".hubspotlinks.com", ".list-manage.com", ".kit-mail3.com")
            )
            or (host == "app.alphasignal.ai" and url.path.rstrip("/") == "/c")
        ):
            return None
        query = [
            (key, value)
            for key, value in parse_qsl(url.query, keep_blank_values=True)
            if not key.lower().startswith("utm_")
            and key.lower() not in TRACKING_KEYS
            and not (
                key.lower() == "si"
                and host.removeprefix("www.")
                in {"youtube.com", "m.youtube.com", "youtu.be"}
            )
        ]
        if any(
            key.lower() in PRIVATE_KEYS or key.lower().startswith(("x-amz-", "x-goog-"))
            for key, _ in query
        ):
            return None
        return urlunsplit(
            (url.scheme, url.netloc.lower(), url.path or "/", urlencode(query), "")
        )
    except ValueError:
        return None


def url_key(url):
    parsed = urlsplit(url)
    return (
        parsed.netloc,
        parsed.path.rstrip("/") or "/",
        tuple(sorted(parse_qsl(parsed.query, keep_blank_values=True))),
    )


def library_index(library):
    if not library.is_dir():
        raise ValueError("Library location must be a directory")
    index = {}
    for root, folders, files in os.walk(library):
        folders[:] = sorted(
            name for name in folders if not name.startswith(".") and name != "_private"
        )
        for name in sorted(files):
            note = Path(root) / name
            if note.suffix.lower() != ".md" or note.is_symlink():
                continue
            for raw in URL.findall(note.read_text(encoding="utf-8")):
                if url := clean_url(raw):
                    index.setdefault(url_key(url), []).append(
                        note.relative_to(library).as_posix()
                    )
    return index


def candidate_links(text, anchors):
    for url, label in anchors:
        yield url, " ".join(URL.sub("", label).split())[:160]
    for match in URL.finditer(text):
        # Plain mail often puts the source title on the line above its URL.
        before = text[max(0, match.start() - 180) : match.start()].rstrip()
        label = before.rsplit("\n", maxsplit=1)[-1]
        markdown = MARKDOWN_LABEL.search(label)
        if markdown:
            label = markdown[1].strip("*_ ")
        yield match.group(), " ".join(URL.sub("", label).split())[:160]


def extract_sources(messages, library=None):
    index = library_index(library) if library is not None else {}
    result = []
    seen = set()
    for message in messages:
        message_id = message.get("id")
        if not message_id or message_id in seen:
            raise ValueError("Source scans require unique message IDs")
        seen.add(message_id)
        candidates = {}
        has_body = False
        resource_mentioned = False
        expected_videos = 0
        has_link_placeholder = False
        unresolved = {}
        for text, anchors in mime_text(message.get("payload") or {}):
            has_body |= bool(text.strip() or anchors)
            normalized = " ".join(text.split())
            resource_mentioned |= bool(SIGNALS["resource"].search(normalized))
            has_link_placeholder |= "${articlelink}" in normalized.lower() or any(
                "${articlelink}" in url.lower() for url, _ in anchors
            )
            for match in VIDEO_COLLECTION.finditer(normalized):
                count = (match[1] or "1").lower()
                expected_videos = max(
                    expected_videos,
                    int(count) if count.isdecimal() else VIDEO_COUNT[count],
                )
            links = list(candidate_links(text, anchors))
            lesson_paths = {
                path[1].casefold()
                for raw, title in links
                if title.casefold() == "eine lektion starten"
                and (path := DUOLINGO_LESSON.match(raw))
            }
            for raw, label in links:
                if SOCIAL_POST.match(raw) and not SOURCE_TEXT.search(label):
                    continue
                if (
                    label.casefold() in {"", "eine lektion starten"}
                    and (lesson := DUOLINGO_LESSON.match(raw))
                    and lesson[1].casefold() in lesson_paths
                ):
                    continue
                if not (
                    RESOURCE_URL.search(raw)
                    or SOURCE_TEXT.search(label)
                    or SOURCE_PATH.search(raw)
                    or YOUTUBE_VIDEO.search(raw)
                    or YOUTUBE_PLAYLIST.search(raw)
                ):
                    continue
                url = clean_url(raw)
                if not url:
                    if not BLOCKED_PATH.search(raw):
                        previous_label = unresolved.get(raw, "")
                        if not previous_label or SOURCE_TEXT.search(label):
                            unresolved[raw] = label
                    continue
                key = url_key(url)
                matches = sorted(set(index.get(key, [])))
                candidates.setdefault(
                    key, {"url": url, "label": label, "library_matches": matches}
                )
        hints = [
            {"reason": "original_link_unresolved", "label": label}
            for label in dict.fromkeys(unresolved.values())
        ]
        if has_link_placeholder:
            hints.append(
                {
                    "reason": "source_link_placeholder",
                    "label": "Newsletter article links",
                }
            )
        if expected_videos > sum(
            bool(YOUTUBE_VIDEO.search(row["url"])) for row in candidates.values()
        ):
            hints.append(
                {"reason": "video_links_missing", "label": "Free YouTube videos"}
            )
        elif resource_mentioned and not candidates and not hints:
            hints.append(
                {"reason": "resource_mentioned_without_direct_link", "label": ""}
            )
        result.append(
            {
                "message_id": message_id,
                "body_available": has_body,
                "candidates": list(candidates.values()),
                "unresolved_link_count": len(unresolved),
                "unresolved_sources": hints,
                "source_review_needed": (
                    not has_body
                    or bool(hints)
                    or any(not row["library_matches"] for row in candidates.values())
                ),
            }
        )
    return result
