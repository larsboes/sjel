"""The web links in Markdown notes, for `record links`.

A Reel note has one link and its own front matter (see `reels/README.md`). Any other note is a list of
bookmarks: each link counts, and the heading above it says what it is about.
"""

from __future__ import annotations

import re
import uuid
from pathlib import Path

FRONT = re.compile(r"\A---\n(.*?)\n---\n?", re.S)
# A name can hold escaped brackets. An address in <…> can hold round ones.
LINK = re.compile(
    r"(?<!!)\[((?:\\.|[^\]\\])*)\]\((?:<(https?://[^>\s]+)>|(https?://[^)\s]+))\)"
)
HEADING = re.compile(r"^#{2,6}\s+(.+?)\s*$")
# What the state of a Reel note means in Reading.
REEL_STATES = {"rewatch": "kept", "noted": "kept", "archived": "dismissed"}
LONGEST_NAME = 200


def front_matter(text: str) -> dict[str, str]:
    """The plain values of the front matter. Lists stay out."""
    found = FRONT.match(text)
    pairs = re.findall(r"^(\w+):[ \t]*(\S.*)$", found[1] if found else "", re.M)
    return {
        name: re.sub(r"\\(.)", r"\1", value[1:-1]) if value[0] == '"' else value
        for name, value in pairs
    }


def links_in(path: Path, source: str, day: str | None) -> list[dict]:
    """One entry to send for each link. The ID follows from the address, so a second run finds the first."""
    text = path.read_text(encoding="utf-8")
    front = front_matter(text)

    def entry(url: str, name: str, source: str, **more: str | None) -> dict:
        values = {"url": url, "source": source} | {k: v for k, v in more.items() if v}
        name = " ".join(name.split())[:LONGEST_NAME].strip() or url[:LONGEST_NAME]
        return {
            "id": str(uuid.uuid5(uuid.NAMESPACE_URL, url)),
            "name": name,
            "values": values,
        }

    if front.get("type") == "reel":
        if not front.get("source"):
            return []
        reason = " · ".join(filter(None, [front.get("topic"), front.get("reel_note")]))
        return [
            entry(
                front["source"],
                front.get("summary") or path.stem,
                "iPhone",
                reason=reason,
                saved_at=front.get("captured") or day,
                status=REEL_STATES.get(front.get("status", "")),
            )
        ]
    found: dict[str, dict] = {}
    heading = ""
    for line in FRONT.sub("", text).splitlines():
        if title := HEADING.match(line):
            heading = title[1]
        for name, bracketed, bare in LINK.findall(line):
            one = entry(
                bracketed or bare,
                re.sub(r"\\(.)", r"\1", name),
                source,
                reason=heading,
                saved_at=day,
            )
            found.setdefault(one["id"], one)
    return list(found.values())
