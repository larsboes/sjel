#!/usr/bin/env python3
"""feed-triage: standalone, zero-daemon RSS/Atom triage CLI for Sjel.

Fetches RSS 2.0 and Atom feeds, ranks unseen items against a Markdown interest
profile and local keep/dismiss feedback using pure-Python TF-IDF cosine
similarity + Naive Bayes log-odds, and writes explicitly saved items as
Markdown notes into $SJEL_VAULT/Inbox/ without ever overwriting.
"""

from __future__ import annotations

import argparse
import email.utils
import hashlib
import html
import json
import math
import os
import re
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
import uuid
import xml.etree.ElementTree as ET
from collections import Counter
from dataclasses import dataclass, field
from datetime import datetime, timezone
from http.client import HTTPException
from pathlib import Path
from typing import Any, Iterable, Sequence

DEFAULT_STATE_DIR = Path.home() / ".local" / "state" / "sjel" / "feed-triage"
USER_AGENT = "sjel-feed-triage/1.0 (+local)"
SYNC_LIMIT = 10

CONTENT_NS = "http://purl.org/rss/1.0/modules/content/"
DC_NS = "http://purl.org/dc/elements/1.1/"

STOPWORDS = frozenset(
    {
        # English
        "a",
        "about",
        "above",
        "after",
        "again",
        "against",
        "all",
        "am",
        "an",
        "and",
        "any",
        "are",
        "as",
        "at",
        "be",
        "because",
        "been",
        "before",
        "being",
        "below",
        "between",
        "both",
        "but",
        "by",
        "can",
        "could",
        "did",
        "do",
        "does",
        "doing",
        "down",
        "during",
        "each",
        "few",
        "for",
        "from",
        "further",
        "had",
        "has",
        "have",
        "having",
        "he",
        "her",
        "here",
        "hers",
        "herself",
        "him",
        "himself",
        "his",
        "how",
        "i",
        "if",
        "in",
        "into",
        "is",
        "it",
        "its",
        "itself",
        "just",
        "me",
        "more",
        "most",
        "my",
        "myself",
        "no",
        "nor",
        "not",
        "now",
        "of",
        "off",
        "on",
        "once",
        "only",
        "or",
        "other",
        "our",
        "ours",
        "out",
        "over",
        "own",
        "same",
        "she",
        "should",
        "so",
        "some",
        "such",
        "than",
        "that",
        "the",
        "their",
        "theirs",
        "them",
        "themselves",
        "then",
        "there",
        "these",
        "they",
        "this",
        "those",
        "through",
        "to",
        "too",
        "under",
        "until",
        "up",
        "very",
        "was",
        "we",
        "were",
        "what",
        "when",
        "where",
        "which",
        "while",
        "who",
        "whom",
        "why",
        "will",
        "with",
        "would",
        "you",
        "your",
        "yours",
        # German
        "aber",
        "alle",
        "als",
        "also",
        "auch",
        "auf",
        "aus",
        "bei",
        "bin",
        "bis",
        "bist",
        "da",
        "damit",
        "dann",
        "das",
        "dass",
        "dem",
        "den",
        "der",
        "des",
        "die",
        "dies",
        "diese",
        "dieser",
        "doch",
        "du",
        "durch",
        "ein",
        "eine",
        "einem",
        "einen",
        "einer",
        "er",
        "es",
        "für",
        "hat",
        "hatte",
        "hier",
        "ich",
        "ihr",
        "ihre",
        "im",
        "ist",
        "ja",
        "kann",
        "man",
        "mehr",
        "mein",
        "mit",
        "nach",
        "nicht",
        "noch",
        "nun",
        "nur",
        "oder",
        "ohne",
        "sehr",
        "sein",
        "seine",
        "sich",
        "sie",
        "sind",
        "über",
        "um",
        "und",
        "uns",
        "unter",
        "vom",
        "von",
        "vor",
        "war",
        "weil",
        "wenn",
        "wer",
        "wie",
        "wir",
        "wird",
        "wo",
        "zu",
        "zum",
        "zur",
        # Web/feed noise
        "http",
        "https",
        "www",
        "com",
        "org",
        "net",
        "html",
        "htm",
        "amp",
        "nbsp",
        "quot",
        "read",
        "post",
        "article",
        "blog",
    }
)

TAG_RE = re.compile(r"<[^>]+>")
TOKEN_RE = re.compile(r"[a-zA-Z0-9äöüßÄÖÜ][a-zA-Z0-9äöüßÄÖÜ_\-+#]{1,}")
MD_LINK_RE = re.compile(r"\[([^\]]+)\]\((https?://[^\s)]+)\)")
BARE_URL_RE = re.compile(r"(https?://[^\s<>)\]]+)")
NEG_HEADING_RE = re.compile(
    r"\b(avoid|mute|muted|disinterest|disinterests|ignore|negative|skip|not\s+interested)\b",
    re.IGNORECASE,
)


@dataclass
class FeedSource:
    url: str
    title: str = ""
    category: str = ""


@dataclass
class FeedItem:
    id: str
    title: str
    link: str
    summary: str
    published: str
    feed_title: str
    feed_url: str
    author: str = ""
    tags: list[str] = field(default_factory=list)
    fetched_at: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "title": self.title,
            "link": self.link,
            "summary": self.summary,
            "published": self.published,
            "feed_title": self.feed_title,
            "feed_url": self.feed_url,
            "author": self.author,
            "tags": list(self.tags),
            "fetched_at": self.fetched_at,
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> "FeedItem":
        return cls(
            id=str(data["id"]),
            title=str(data.get("title", "")),
            link=str(data.get("link", "")),
            summary=str(data.get("summary", "")),
            published=str(data.get("published", "")),
            feed_title=str(data.get("feed_title", "")),
            feed_url=str(data.get("feed_url", "")),
            author=str(data.get("author", "")),
            tags=[str(t) for t in data.get("tags", [])],
            fetched_at=str(data.get("fetched_at", "")),
        )

    def scoring_text(self) -> str:
        # Weight title and tags slightly more strongly by repeating title once
        parts = [
            self.title,
            self.title,
            self.summary,
            self.feed_title,
            " ".join(self.tags),
        ]
        return " ".join(p for p in parts if p)


@dataclass
class InterestProfile:
    positive_tokens: list[str] = field(default_factory=list)
    negative_tokens: list[str] = field(default_factory=list)


@dataclass
class RankedItem:
    item: FeedItem
    score: float
    interest_score: float
    feedback_score: float
    why_matched: list[str]
    negative_matches: list[str] = field(default_factory=list)


def utc_now_iso() -> str:
    return (
        datetime.now(timezone.utc)
        .replace(microsecond=0)
        .isoformat()
        .replace("+00:00", "Z")
    )


def clean_html(raw: str | None) -> str:
    if not raw:
        return ""
    text = TAG_RE.sub(" ", raw)
    text = html.unescape(text)
    return re.sub(r"\s+", " ", text).strip()


def normalize_date(raw: str | None) -> str:
    if not raw:
        return ""
    value = raw.strip()
    if not value:
        return ""
    # Try ISO 8601 first (Atom)
    iso_candidate = value.replace("Z", "+00:00")
    try:
        dt = datetime.fromisoformat(iso_candidate)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return (
            dt.astimezone(timezone.utc)
            .replace(microsecond=0)
            .isoformat()
            .replace("+00:00", "Z")
        )
    except ValueError:
        pass
    # Try RFC 2822 (RSS pubDate)
    try:
        dt = email.utils.parsedate_to_datetime(value)
        if dt is not None:
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
            return (
                dt.astimezone(timezone.utc)
                .replace(microsecond=0)
                .isoformat()
                .replace("+00:00", "Z")
            )
    except (TypeError, ValueError):
        pass
    return value


def make_item_id(guid: str, link: str, feed_url: str, title: str) -> str:
    key = guid.strip() or link.strip() or f"{feed_url.strip()}::{title.strip()}"
    return hashlib.sha256(key.encode("utf-8")).hexdigest()[:12]


def tokenize(text: str) -> list[str]:
    tokens: list[str] = []
    for match in TOKEN_RE.findall(text.lower()):
        tok = match.strip("-_+#")
        if len(tok) < 2:
            continue
        if tok.isdigit():
            continue
        if tok in STOPWORDS:
            continue
        tokens.append(tok)
    return tokens


# ---------------------------------------------------------------------------
# Feed subscription parsing (Markdown list or OPML)
# ---------------------------------------------------------------------------


def parse_feeds_file(path: Path) -> list[FeedSource]:
    content = path.read_text(encoding="utf-8")
    stripped = content.lstrip()
    if (
        path.suffix.lower() in {".opml", ".xml"}
        or stripped.startswith("<?xml")
        or "<opml" in stripped[:300].lower()
    ):
        return parse_opml(content)
    return parse_markdown_feeds(content)


def parse_opml(xml_text: str) -> list[FeedSource]:
    root = ET.fromstring(xml_text)
    sources: list[FeedSource] = []
    seen_urls: set[str] = set()

    def walk(node: ET.Element, category: str = "") -> None:
        for outline in node.findall("outline"):
            xml_url = (
                outline.attrib.get("xmlUrl") or outline.attrib.get("xmlurl") or ""
            ).strip()
            title = (
                outline.attrib.get("title") or outline.attrib.get("text") or ""
            ).strip()
            if xml_url:
                if xml_url not in seen_urls:
                    seen_urls.add(xml_url)
                    sources.append(
                        FeedSource(url=xml_url, title=title, category=category)
                    )
            else:
                next_cat = title or category
                walk(outline, next_cat)

    body = root.find("body")
    walk(body if body is not None else root)
    return sources


def parse_markdown_feeds(md_text: str) -> list[FeedSource]:
    sources: list[FeedSource] = []
    seen_urls: set[str] = set()
    current_category = ""

    for raw_line in md_text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("<!--"):
            continue
        if line.startswith("#"):
            current_category = line.lstrip("#").strip()
            continue

        md_match = MD_LINK_RE.search(line)
        if md_match:
            title, url = md_match.group(1).strip(), md_match.group(2).strip()
            if url not in seen_urls:
                seen_urls.add(url)
                sources.append(
                    FeedSource(url=url, title=title, category=current_category)
                )
            continue

        url_match = BARE_URL_RE.search(line)
        if url_match:
            url = url_match.group(1).rstrip(".,;:")
            prefix = line[: url_match.start()].lstrip("-*+0123456789. ").rstrip(":- ")
            if url not in seen_urls:
                seen_urls.add(url)
                sources.append(
                    FeedSource(url=url, title=prefix, category=current_category)
                )

    return sources


# ---------------------------------------------------------------------------
# RSS 2.0 and Atom XML parsing
# ---------------------------------------------------------------------------


def _local_name(tag: str) -> str:
    if "}" in tag:
        return tag.split("}", 1)[1]
    return tag


def _child_text(element: ET.Element, names: Sequence[str]) -> str:
    for child in element:
        if _local_name(child.tag) in names:
            text = "".join(child.itertext()).strip()
            if text:
                return text
    return ""


def parse_feed_xml(
    xml_text: str, feed_url: str = "", default_title: str = ""
) -> list[FeedItem]:
    root = ET.fromstring(xml_text)
    root_name = _local_name(root.tag).lower()
    now = utc_now_iso()

    if root_name == "rss" or root.find("channel") is not None:
        return _parse_rss(root, feed_url, default_title, now)
    if root_name == "feed":
        return _parse_atom(root, feed_url, default_title, now)
    raise ValueError(f"Unsupported feed root element: <{root.tag}>")


def _parse_rss(
    root: ET.Element, feed_url: str, default_title: str, fetched_at: str
) -> list[FeedItem]:
    channel = root.find("channel")
    if channel is None:
        return []
    feed_title = (
        clean_html(_child_text(channel, ("title",))) or default_title or feed_url
    )
    items: list[FeedItem] = []

    for node in channel.findall("item"):
        title = clean_html(_child_text(node, ("title",)))
        link = _child_text(node, ("link",))
        guid = _child_text(node, ("guid",))
        content_encoded = node.findtext(f"{{{CONTENT_NS}}}encoded") or ""
        description = _child_text(node, ("description",))
        summary = clean_html(description or content_encoded)
        if len(summary) > 1200:
            summary = summary[:1200].rstrip() + "..."
        published = normalize_date(
            _child_text(node, ("pubDate",)) or node.findtext(f"{{{DC_NS}}}date") or ""
        )
        author = clean_html(
            _child_text(node, ("author",)) or node.findtext(f"{{{DC_NS}}}creator") or ""
        )
        tags = [
            clean_html("".join(cat.itertext()))
            for cat in node.findall("category")
            if clean_html("".join(cat.itertext()))
        ]
        if not title and not link:
            continue
        item_id = make_item_id(guid, link, feed_url, title)
        items.append(
            FeedItem(
                id=item_id,
                title=title or link,
                link=link,
                summary=summary,
                published=published,
                feed_title=feed_title,
                feed_url=feed_url,
                author=author,
                tags=tags,
                fetched_at=fetched_at,
            )
        )
    return items


def _pick_atom_link(entry: ET.Element) -> str:
    fallback = ""
    for child in entry:
        if _local_name(child.tag) != "link":
            continue
        href = (child.attrib.get("href") or "").strip()
        if not href:
            continue
        rel = (child.attrib.get("rel") or "alternate").strip().lower()
        if rel == "alternate":
            return href
        if not fallback:
            fallback = href
    return fallback


def _parse_atom(
    root: ET.Element, feed_url: str, default_title: str, fetched_at: str
) -> list[FeedItem]:
    feed_title = clean_html(_child_text(root, ("title",))) or default_title or feed_url
    items: list[FeedItem] = []

    for child in root:
        if _local_name(child.tag) != "entry":
            continue
        title = clean_html(_child_text(child, ("title",)))
        link = _pick_atom_link(child)
        entry_id = _child_text(child, ("id",))
        raw_summary = _child_text(child, ("summary",)) or _child_text(
            child, ("content",)
        )
        summary = clean_html(raw_summary)
        if len(summary) > 1200:
            summary = summary[:1200].rstrip() + "..."
        published = normalize_date(_child_text(child, ("published", "updated")))

        author = ""
        for sub in child:
            if _local_name(sub.tag) == "author":
                author = clean_html(_child_text(sub, ("name",)))
                if author:
                    break

        tags: list[str] = []
        for sub in child:
            if _local_name(sub.tag) == "category":
                term = (sub.attrib.get("term") or sub.attrib.get("label") or "").strip()
                if term:
                    tags.append(term)

        if not title and not link:
            continue
        item_id = make_item_id(entry_id, link, feed_url, title)
        items.append(
            FeedItem(
                id=item_id,
                title=title or link,
                link=link,
                summary=summary,
                published=published,
                feed_title=feed_title,
                feed_url=feed_url,
                author=author,
                tags=tags,
                fetched_at=fetched_at,
            )
        )
    return items


def fetch_url(url: str, timeout: int = 15) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read()
        charset = resp.headers.get_content_charset() or "utf-8"
        return raw.decode(charset, errors="replace")


# ---------------------------------------------------------------------------
# Interest profile parsing
# ---------------------------------------------------------------------------


def parse_interest_profile(path: Path) -> InterestProfile:
    text = path.read_text(encoding="utf-8")
    positive_chunks: list[str] = []
    negative_chunks: list[str] = []

    lines = text.splitlines()
    idx = 0

    # Parse optional YAML frontmatter
    if lines and lines[0].strip() == "---":
        idx = 1
        current_key = ""
        while idx < len(lines) and lines[idx].strip() != "---":
            line = lines[idx].strip()
            if ":" in line and not line.startswith("-"):
                key, val = line.split(":", 1)
                current_key = key.strip().lower()
                val = val.strip().strip("[]")
                if val:
                    if current_key in {"avoid", "mute", "disinterests", "ignore"}:
                        negative_chunks.append(val)
                    elif current_key in {"interests", "topics", "tags", "keywords"}:
                        positive_chunks.append(val)
            elif line.startswith("-"):
                val = line.lstrip("- ").strip()
                if current_key in {"avoid", "mute", "disinterests", "ignore"}:
                    negative_chunks.append(val)
                elif current_key in {"interests", "topics", "tags", "keywords"}:
                    positive_chunks.append(val)
            idx += 1
        if idx < len(lines) and lines[idx].strip() == "---":
            idx += 1

    in_negative = False
    for raw_line in lines[idx:]:
        line = raw_line.strip()
        if not line:
            continue
        if line.startswith("#"):
            heading = line.lstrip("#").strip()
            in_negative = bool(NEG_HEADING_RE.search(heading))
            if not in_negative:
                positive_chunks.append(heading)
            continue
        if in_negative:
            negative_chunks.append(line)
        else:
            positive_chunks.append(line)

    return InterestProfile(
        positive_tokens=tokenize(" ".join(positive_chunks)),
        negative_tokens=tokenize(" ".join(negative_chunks)),
    )


# ---------------------------------------------------------------------------
# Local state management
# ---------------------------------------------------------------------------


def replace_file(path: Path, text: str) -> None:
    """Write a file in one step. A command that ends in the middle leaves the old file."""
    with tempfile.TemporaryDirectory(dir=path.parent) as folder:
        staged = Path(folder) / path.name
        staged.write_text(text, encoding="utf-8")
        staged.replace(path)


class StateStore:
    def __init__(self, state_dir: Path) -> None:
        self.state_dir = state_dir
        self.items_path = state_dir / "items.json"
        self.feedback_path = state_dir / "feedback.json"

    def ensure_dir(self) -> None:
        self.state_dir.mkdir(parents=True, exist_ok=True)

    def load_items(self) -> dict[str, FeedItem]:
        if not self.items_path.exists():
            return {}
        data = json.loads(self.items_path.read_text(encoding="utf-8"))
        return {
            item_id: FeedItem.from_dict(payload) for item_id, payload in data.items()
        }

    def save_items(self, items: dict[str, FeedItem]) -> None:
        self.ensure_dir()
        serialized = {
            item_id: item.to_dict() for item_id, item in sorted(items.items())
        }
        replace_file(
            self.items_path,
            json.dumps(serialized, indent=2, ensure_ascii=False) + "\n",
        )

    def load_feedback(self) -> dict[str, dict[str, Any]]:
        if not self.feedback_path.exists():
            return {}
        return json.loads(self.feedback_path.read_text(encoding="utf-8"))

    def save_feedback(self, feedback: dict[str, dict[str, Any]]) -> None:
        self.ensure_dir()
        replace_file(
            self.feedback_path,
            json.dumps(feedback, indent=2, ensure_ascii=False, sort_keys=True) + "\n",
        )


# ---------------------------------------------------------------------------
# Pure-Python TF-IDF Cosine + Naive Bayes Ranker
# ---------------------------------------------------------------------------


def _build_idf(documents: Sequence[list[str]]) -> dict[str, float]:
    n_docs = len(documents)
    if n_docs == 0:
        return {}
    df: Counter[str] = Counter()
    for doc in documents:
        for term in set(doc):
            df[term] += 1
    return {
        term: math.log((1.0 + n_docs) / (1.0 + count)) + 1.0
        for term, count in df.items()
    }


def _tfidf_vector(tokens: Sequence[str], idf: dict[str, float]) -> dict[str, float]:
    if not tokens:
        return {}
    counts = Counter(tokens)
    total = float(len(tokens))
    return {
        term: (count / total) * idf.get(term, 1.0) for term, count in counts.items()
    }


def _cosine_with_contributions(
    vec_a: dict[str, float], vec_b: dict[str, float]
) -> tuple[float, dict[str, float]]:
    if not vec_a or not vec_b:
        return 0.0, {}
    norm_a = math.sqrt(sum(v * v for v in vec_a.values()))
    norm_b = math.sqrt(sum(v * v for v in vec_b.values()))
    if norm_a == 0.0 or norm_b == 0.0:
        return 0.0, {}
    denom = norm_a * norm_b
    contribs: dict[str, float] = {}
    dot = 0.0
    for term, val_a in vec_a.items():
        val_b = vec_b.get(term)
        if val_b:
            c = (val_a * val_b) / denom
            contribs[term] = c
            dot += c
    return dot, contribs


def rank_items(
    items: Sequence[FeedItem],
    interest_profile: InterestProfile | None = None,
    feedback: dict[str, dict[str, Any]] | None = None,
    top_terms: int = 5,
) -> list[RankedItem]:
    if not items:
        return []

    feedback = feedback or {}
    item_tokens = {item.id: tokenize(item.scoring_text()) for item in items}

    kept_docs: list[list[str]] = []
    dismissed_docs: list[list[str]] = []
    for entry in feedback.values():
        decision = entry.get("decision")
        tokens = entry.get("tokens")
        if not tokens:
            tokens = tokenize(entry.get("text", ""))
        if not tokens:
            continue
        if decision == "kept":
            kept_docs.append(tokens)
        elif decision == "dismissed":
            dismissed_docs.append(tokens)

    corpus: list[list[str]] = list(item_tokens.values()) + kept_docs + dismissed_docs
    if interest_profile:
        if interest_profile.positive_tokens:
            corpus.append(interest_profile.positive_tokens)
        if interest_profile.negative_tokens:
            corpus.append(interest_profile.negative_tokens)

    idf = _build_idf(corpus)

    pos_vec = (
        _tfidf_vector(interest_profile.positive_tokens, idf) if interest_profile else {}
    )
    neg_vec = (
        _tfidf_vector(interest_profile.negative_tokens, idf) if interest_profile else {}
    )

    # Naive Bayes token counts from feedback
    kept_counts: Counter[str] = Counter()
    for doc in kept_docs:
        kept_counts.update(doc)
    dismissed_counts: Counter[str] = Counter()
    for doc in dismissed_docs:
        dismissed_counts.update(doc)

    vocab = set(kept_counts) | set(dismissed_counts)
    vocab_size = max(len(vocab), 1)
    total_kept_tokens = sum(kept_counts.values())
    total_dismissed_tokens = sum(dismissed_counts.values())
    has_feedback = bool(kept_docs or dismissed_docs)

    ranked: list[RankedItem] = []
    for item in items:
        tokens = item_tokens[item.id]
        vec = _tfidf_vector(tokens, idf)

        pos_sim, pos_contribs = _cosine_with_contributions(vec, pos_vec)
        neg_sim, neg_contribs = _cosine_with_contributions(vec, neg_vec)
        interest_score = pos_sim - (0.75 * neg_sim)

        feedback_score = 0.0
        fb_pos_contribs: dict[str, float] = {}
        fb_neg_contribs: dict[str, float] = {}

        if has_feedback and tokens:
            # Multinomial Naive Bayes per-token average log-odds (bounded via tanh)
            unique_tokens = set(tokens)
            log_odds_sum = 0.0
            for term in unique_tokens:
                if term not in vocab:
                    continue
                p_kept = (kept_counts[term] + 1.0) / (total_kept_tokens + vocab_size)
                p_dismissed = (dismissed_counts[term] + 1.0) / (
                    total_dismissed_tokens + vocab_size
                )
                term_lo = math.log(p_kept / p_dismissed)
                log_odds_sum += term_lo
                if term_lo > 0:
                    fb_pos_contribs[term] = term_lo
                elif term_lo < 0:
                    fb_neg_contribs[term] = -term_lo
            norm_lo = log_odds_sum / math.sqrt(len(unique_tokens))
            feedback_score = math.tanh(norm_lo / 2.0)

        # Combine interest and feedback signals cleanly
        if pos_vec or neg_vec:
            if has_feedback:
                combined = (0.65 * interest_score) + (0.35 * feedback_score)
            else:
                combined = interest_score
        elif has_feedback:
            combined = feedback_score
        else:
            combined = 0.0

        # Merge positive explanation terms
        merged_pos: dict[str, float] = {}
        for term, weight in pos_contribs.items():
            merged_pos[term] = merged_pos.get(term, 0.0) + (weight * 2.0)
        for term, weight in fb_pos_contribs.items():
            merged_pos[term] = merged_pos.get(term, 0.0) + (weight * 0.5)

        why_matched = [
            term
            for term, _ in sorted(merged_pos.items(), key=lambda kv: (-kv[1], kv[0]))[
                :top_terms
            ]
        ]

        merged_neg: dict[str, float] = {}
        for term, weight in neg_contribs.items():
            merged_neg[term] = merged_neg.get(term, 0.0) + (weight * 2.0)
        for term, weight in fb_neg_contribs.items():
            merged_neg[term] = merged_neg.get(term, 0.0) + (weight * 0.5)

        neg_matched = [
            term
            for term, _ in sorted(merged_neg.items(), key=lambda kv: (-kv[1], kv[0]))[
                :top_terms
            ]
        ]

        ranked.append(
            RankedItem(
                item=item,
                score=round(combined, 4),
                interest_score=round(interest_score, 4),
                feedback_score=round(feedback_score, 4),
                why_matched=why_matched,
                negative_matches=neg_matched,
            )
        )

    # Deterministic sort: highest score, newest published, then id ascending
    ranked.sort(key=lambda r: r.item.id)
    ranked.sort(key=lambda r: (r.score, r.item.published or ""), reverse=True)
    return ranked


# ---------------------------------------------------------------------------
# Vault note saving (Inbox/, never overwriting)
# ---------------------------------------------------------------------------


def slugify(text: str, max_len: int = 60) -> str:
    lowered = text.lower()
    lowered = re.sub(r"[^a-z0-9]+", "-", lowered).strip("-")
    if not lowered:
        return "item"
    return lowered[:max_len].rstrip("-")


def _yaml_escape(value: str) -> str:
    escaped = value.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


def render_inbox_note(item: FeedItem, saved_date: str) -> str:
    tags = ["feed-triage", "inbox"] + [
        slugify(t, 30) for t in item.tags if slugify(t, 30)
    ]
    # Deduplicate tags preserving order
    unique_tags = list(dict.fromkeys(tags))

    lines = [
        "---",
        f"title: {_yaml_escape(item.title)}",
        f"source: {_yaml_escape(item.link)}",
        f"feed: {_yaml_escape(item.feed_title)}",
        f"published: {_yaml_escape(item.published)}",
        f"saved: {saved_date}",
        f"feed_triage_id: {_yaml_escape(item.id)}",
        "status: inbox",
        "tags:",
    ]
    for tag in unique_tags:
        lines.append(f"  - {tag}")
    lines.append("---")
    lines.append("")
    lines.append(f"# {item.title}")
    lines.append("")
    meta_parts = [f"**Feed:** {item.feed_title}"]
    if item.author:
        meta_parts.append(f"**Author:** {item.author}")
    if item.published:
        meta_parts.append(f"**Published:** {item.published}")
    if item.link:
        meta_parts.append(f"**Link:** {item.link}")
    lines.append(" · ".join(meta_parts))
    lines.append("")
    if item.summary:
        lines.append(item.summary)
        lines.append("")
    return "\n".join(lines)


def write_inbox_note_no_overwrite(
    inbox_dir: Path, item: FeedItem, dry_run: bool = False
) -> Path:
    saved_date = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    date_prefix = (
        item.published[:10]
        if re.match(r"^\d{4}-\d{2}-\d{2}", item.published)
        else saved_date
    )
    base_slug = slugify(item.title)
    candidate = inbox_dir / f"{date_prefix}-{base_slug}.md"
    if candidate.exists():
        candidate = inbox_dir / f"{date_prefix}-{base_slug}-{item.id[:6]}.md"
    if candidate.exists():
        raise FileExistsError(f"Refusing to overwrite existing note: {candidate}")

    if not dry_run:
        inbox_dir.mkdir(parents=True, exist_ok=True)
        content = render_inbox_note(item, saved_date)
        # Exclusive creation ('x') guarantees we never overwrite an existing file
        with candidate.open("x", encoding="utf-8") as fh:
            fh.write(content)
    return candidate


# ---------------------------------------------------------------------------
# Subcommand handlers
# ---------------------------------------------------------------------------


def cmd_fetch(args: argparse.Namespace, store: StateStore) -> int:
    sources: list[FeedSource] = []
    if args.feeds:
        sources.extend(parse_feeds_file(Path(args.feeds)))
    for url in args.url or []:
        sources.append(FeedSource(url=url))

    fixtures: list[Path] = [Path(p) for p in (args.fixture or [])]
    if not sources and not fixtures:
        print("error: provide --feeds, --url, or --fixture", file=sys.stderr)
        return 2

    existing = store.load_items()
    new_count = 0
    updated_count = 0
    errors: list[dict[str, str]] = []

    def ingest(items: Iterable[FeedItem]) -> None:
        nonlocal new_count, updated_count
        for item in items:
            if item.id in existing:
                updated_count += 1
            else:
                new_count += 1
            existing[item.id] = item

    for fixture_path in fixtures:
        try:
            xml_text = fixture_path.read_text(encoding="utf-8")
            parsed = parse_feed_xml(
                xml_text, feed_url=str(fixture_path), default_title=fixture_path.stem
            )
            ingest(parsed)
        except Exception as exc:  # noqa: BLE001
            errors.append({"source": str(fixture_path), "error": str(exc)})

    for source in sources:
        try:
            xml_text = fetch_url(source.url, timeout=args.timeout)
            parsed = parse_feed_xml(
                xml_text, feed_url=source.url, default_title=source.title
            )
            ingest(parsed)
        except (urllib.error.URLError, ET.ParseError, ValueError, OSError) as exc:
            errors.append({"source": source.url, "error": str(exc)})

    store.save_items(existing)

    summary = {
        "new": new_count,
        "updated": updated_count,
        "total_stored": len(existing),
        "errors": errors,
    }
    if args.json:
        print(json.dumps(summary, indent=2, ensure_ascii=False))
    else:
        print(
            f"Fetched items: {new_count} new, {updated_count} refreshed, {len(existing)} total in state."
        )
        for err in errors:
            print(f"  warning: {err['source']}: {err['error']}", file=sys.stderr)
    return 0 if not errors or (new_count + updated_count) > 0 else 1


def cmd_preview(args: argparse.Namespace, store: StateStore) -> int:
    items_map = store.load_items()
    feedback = store.load_feedback()

    if args.include_decided:
        candidates = list(items_map.values())
    else:
        candidates = [
            item for item_id, item in items_map.items() if item_id not in feedback
        ]

    profile = parse_interest_profile(Path(args.interests)) if args.interests else None
    ranked = rank_items(
        candidates,
        interest_profile=profile,
        feedback=feedback,
        top_terms=args.top_terms,
    )
    ranked = ranked[: args.limit]

    if args.json:
        payload = [
            {
                "id": r.item.id,
                "score": r.score,
                "interest_score": r.interest_score,
                "feedback_score": r.feedback_score,
                "why_matched": r.why_matched,
                "negative_matches": r.negative_matches,
                "title": r.item.title,
                "feed": r.item.feed_title,
                "published": r.item.published,
                "link": r.item.link,
                "summary": r.item.summary,
            }
            for r in ranked
        ]
        print(json.dumps(payload, indent=2, ensure_ascii=False))
        return 0

    if not ranked:
        print("No unseen items to preview.")
        return 0

    for idx, r in enumerate(ranked, start=1):
        why = ", ".join(r.why_matched) if r.why_matched else "-"
        pub = r.item.published[:10] if r.item.published else "unknown-date"
        print(f"{idx:>2}. [{r.item.id}] score={r.score:+.4f} | {r.item.title}")
        print(f"    feed: {r.item.feed_title} | date: {pub} | why: {why}")
        if r.item.link:
            print(f"    link: {r.item.link}")
    return 0


def vote(
    item: FeedItem, decision: str, now: str, saved_path: str = ""
) -> dict[str, Any]:
    return {
        "decision": decision,
        "decided_at": now,
        "title": item.title,
        "feed_title": item.feed_title,
        "tokens": tokenize(item.scoring_text()),
        "saved_path": saved_path,
    }


def cmd_decide(args: argparse.Namespace, store: StateStore) -> int:
    keep_ids = list(args.keep or [])
    dismiss_ids = list(args.dismiss or [])
    if not keep_ids and not dismiss_ids:
        print("error: specify at least one --keep ID or --dismiss ID", file=sys.stderr)
        return 2

    items_map = store.load_items()
    feedback = store.load_feedback()
    missing: list[str] = []
    recorded: list[dict[str, str]] = []
    now = utc_now_iso()

    for decision, id_list in (("kept", keep_ids), ("dismissed", dismiss_ids)):
        for item_id in id_list:
            item = items_map.get(item_id)
            if item is None:
                missing.append(item_id)
                continue
            prev = feedback.get(item_id, {})
            feedback[item_id] = vote(item, decision, now, prev.get("saved_path", ""))
            recorded.append({"id": item_id, "decision": decision, "title": item.title})

    store.save_feedback(feedback)

    if args.json:
        print(
            json.dumps(
                {"recorded": recorded, "missing": missing}, indent=2, ensure_ascii=False
            )
        )
    else:
        for entry in recorded:
            print(f"{entry['decision']:>9}: [{entry['id']}] {entry['title']}")
        for item_id in missing:
            print(f"  warning: unknown item id: {item_id}", file=sys.stderr)

    return 1 if missing and not recorded else 0


def cmd_save(args: argparse.Namespace, store: StateStore) -> int:
    vault_raw = args.vault or os.environ.get("SJEL_VAULT") or ""
    if not vault_raw:
        print("error: set SJEL_VAULT or pass --vault PATH", file=sys.stderr)
        return 2

    vault_path = Path(vault_raw).expanduser()
    inbox_dir = vault_path / "Inbox"

    items_map = store.load_items()
    feedback = store.load_feedback()

    if args.id:
        target_ids = list(args.id)
    else:
        target_ids = [
            item_id
            for item_id, entry in sorted(feedback.items())
            if entry.get("decision") == "kept" and not entry.get("saved_path")
        ]

    saved: list[dict[str, str]] = []
    skipped: list[dict[str, str]] = []

    for item_id in target_ids:
        item = items_map.get(item_id)
        if item is None:
            skipped.append({"id": item_id, "reason": "item not found in local state"})
            continue
        fb = feedback.get(item_id)
        if not args.id and (not fb or fb.get("decision") != "kept"):
            skipped.append({"id": item_id, "reason": "not marked kept"})
            continue
        if fb and fb.get("saved_path"):
            skipped.append(
                {"id": item_id, "reason": f"already saved at {fb['saved_path']}"}
            )
            continue
        try:
            dest = write_inbox_note_no_overwrite(inbox_dir, item, dry_run=args.dry_run)
        except FileExistsError as exc:
            skipped.append({"id": item_id, "reason": str(exc)})
            continue

        saved.append({"id": item_id, "path": str(dest), "title": item.title})
        if not args.dry_run:
            entry = feedback.get(item_id) or vote(item, "kept", utc_now_iso())
            entry["saved_path"] = str(dest)
            feedback[item_id] = entry

    if not args.dry_run and saved:
        store.save_feedback(feedback)

    if args.json:
        print(
            json.dumps(
                {"saved": saved, "skipped": skipped, "dry_run": args.dry_run},
                indent=2,
                ensure_ascii=False,
            )
        )
    else:
        prefix = "[dry-run] " if args.dry_run else ""
        for entry in saved:
            print(f"{prefix}saved [{entry['id']}] -> {entry['path']}")
        for entry in skipped:
            print(f"skipped [{entry['id']}]: {entry['reason']}")
        if not saved and not skipped:
            print("No unsaved kept items.")
    return 0


def reading_records(url: str | None, command: str, *args: str) -> Any:
    """Use the same address, access checks and changes as other shell clients."""
    record = Path(__file__).resolve().parents[1] / "web" / "record"
    address = ["--url", url] if url else []
    run = subprocess.run(
        [record, command, "--json", *address, *args], capture_output=True, text=True
    )
    if run.returncode:
        raise ValueError(run.stderr.strip() or "web/record failed")
    return json.loads(run.stdout)


def feed_id(url: str) -> str:
    # A subscription URL may contain a private token. Only the ID travels.
    return hashlib.sha256(url.encode()).hexdigest()[:16]


REPO = r"[A-Za-z0-9-]{1,39}/[A-Za-z0-9_.-]{1,100}"
PROJECT_FEED = re.compile(rf"https://github\.com/({REPO})/commits/[\w./-]+\.atom")
REPO_LINK = re.compile(rf'https://github\.com/({REPO})/?(?=[)"\s]|$)')


def project_title(item: FeedItem) -> str:
    """Only public commits in the subscribed repository can trigger a diff request."""
    feed = PROJECT_FEED.fullmatch(item.feed_url)
    if not feed or not re.fullmatch(
        rf"https://github\.com/{re.escape(feed[1])}/commit/[0-9a-f]{{40}}", item.link
    ):
        return ""
    addition = re.match(
        r"(?:feat(?:\([\w.-]+\))?:\s*)?add (?:resource:\s*)?(.+)", item.title, re.I
    )
    if not addition:
        return ""
    return re.split(
        r"\s+(?:(?:to|for|in|under) |[(-]|– )", addition[1], maxsplit=1, flags=re.I
    )[0].strip()


def project_entry(commit_url: str, title: str) -> dict[str, str]:
    """Accept a single new repository matching the title. Ignore edits and ambiguous changes."""
    if not re.fullmatch(
        rf"https://github\.com/{REPO}/commit/[0-9a-f]{{40}}", commit_url
    ):
        raise ValueError("Invalid public commit address.")
    request = urllib.request.Request(
        commit_url + ".diff", headers={"User-Agent": USER_AGENT}
    )
    # Never follow a redirect from the public commit to another host.
    with urllib.request.build_opener(NoRedirect()).open(
        request, timeout=10
    ) as response:
        diff = response.read(1_000_001)
    if len(diff) > 1_000_000:
        return {}
    patch = diff.decode("utf-8", errors="replace")
    link = added_repository(patch, title)
    if not link:
        return {}
    # Give the comparison a purpose even when the owner never requests GitHub metadata.
    result = {"link": link}
    readme = False
    listing = False
    for line in patch.splitlines():
        if line.startswith("+++ "):
            readme = line.lower() == "+++ b/readme.md"
        if line.startswith(("+++", "@@")) or line[1:].strip().startswith(("{", "}")):
            listing = False
        if not line.startswith("+"):
            continue
        if re.match(r'^\+\s*"repo_url"\s*:', line):
            listing = f'"{link}"' in line
        if listing and re.match(r'^\+\s*"short_description"\s*:', line):
            description = line.partition(":")[2].strip(' ",')
        elif readme and line.startswith(("+* [", "+- [")) and link + ")" in line:
            tail = line.partition(")")[2]
            description = tail.partition(" - ")[2] or tail.lstrip(" -–")
        else:
            continue
        text = re.split(r"[\[<!]|\bhttps?://", description)[0].strip()
        if text:
            result["reason"] = "Listing · " + text[:220]
            break
    return result


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args: object) -> None:
        return None


def added_repository(diff: str, title: str) -> str:
    def key(name: str) -> str:
        return re.sub(r"[\W_]", "", name.lower())

    removed = set()
    added = {}
    for line in diff.splitlines():
        if line.startswith("-"):
            removed.update(
                repo.lower().removesuffix(".git") for repo in REPO_LINK.findall(line)
            )
        elif line.startswith("+"):
            for repo in REPO_LINK.findall(line):
                repo = repo.removesuffix(".git")
                if repo.split("/")[1] in ("", ".", ".."):
                    continue
                if "/" in title and title.lower() != repo.lower():
                    continue
                if key(repo.split("/")[1]) == key(title.split("/")[-1]) or re.search(
                    rf"\[{re.escape(title)}\]\(https://github\.com/{re.escape(repo)}/?\)",
                    line,
                    re.I,
                ):
                    added[repo.lower()] = repo
    matches = added.keys() - removed
    if len(matches) != 1:
        return ""
    return "https://github.com/" + added[matches.pop()]


def send_entry(
    url: str | None,
    feed: str,
    entry: str,
    title: str,
    link: str,
    commit_url: str = "",
    reason: str = "",
) -> bool:
    capture = uuid.uuid5(uuid.NAMESPACE_URL, f"sjel:feed:{feed}:{entry}")
    answer = reading_records(
        url,
        "add",
        "--id",
        str(capture),
        "--",
        "reading",
        title,
        f"url={link}",
        "source=Feed",
        f"feed_id={feed}",
        f"entry_id={entry}",
        *([f"commit_url={commit_url}"] if commit_url else []),
        *([f"reason={reason}"] if reason else []),
    )
    return bool(answer["changes"])


def cmd_sync(args: argparse.Namespace, store: StateStore) -> int:
    """Keep Radar's cache separate from the Reading queue. Checkpoint before sending."""
    path = store.state_dir / "reading.json"
    try:
        sources = parse_opml(Path(args.feeds).expanduser().read_text(encoding="utf-8"))
        if not sources or any(
            s.category not in ("Radar", "Reading", "Projects")
            or not s.url.startswith(("http://", "https://"))
            or (s.category == "Projects" and not PROJECT_FEED.fullmatch(s.url))
            or (s.category == "Reading" and PROJECT_FEED.fullmatch(s.url))
            for s in sources
        ):
            raise ValueError(
                "Use Reading for articles. Put public GitHub commit feeds under Projects or Radar."
            )
        radar = store.load_items()
        state = (
            json.loads(path.read_text(encoding="utf-8"))
            if path.exists()
            else {"seen": {}, "pending": []}
        )
    except (ValueError, OSError, ET.ParseError) as exc:
        print(f"Cannot load subscriptions or local state. {exc}", file=sys.stderr)
        return 2
    seen, pending = state["seen"], state["pending"]
    active = {feed_id(s.url): s.category for s in sources}
    report, errors = [], []
    for source in sources:
        key = feed_id(source.url)
        try:
            items = parse_feed_xml(fetch_url(source.url), source.url, source.title)
        except (ValueError, OSError, ET.ParseError, LookupError, HTTPException) as exc:
            detail = (
                f"HTTP {exc.code}"
                if isinstance(exc, urllib.error.HTTPError)
                else type(exc).__name__
            )
            errors.append(f"{key} fetch failed ({detail})")
            continue
        baseline = source.category != "Radar" and key not in seen
        if source.category != "Reading":
            radar.update((item.id, item) for item in items)
        if source.category != "Radar":
            known = set(seen.get(key, []))
            for item in items:
                if item.id in known or not item.link.startswith(
                    ("http://", "https://")
                ):
                    continue
                known.add(item.id)
                if baseline:
                    continue
                if source.category == "Projects":
                    if title := project_title(item):
                        pending.append(
                            dict(
                                feed=key,
                                entry=item.id,
                                title=title,
                                commit_url=item.link,
                            )
                        )
                else:
                    pending.append(
                        dict(feed=key, entry=item.id, title=item.title, link=item.link)
                    )
            seen[key] = sorted(known)
        report.append(
            dict(
                id=key, category=source.category, entries=len(items), baseline=baseline
            )
        )

    def checkpoint() -> None:
        replace_file(path, json.dumps(state, ensure_ascii=False) + "\n")

    def enabled(p: dict) -> bool:
        return active.get(p["feed"]) == ("Projects" if "commit_url" in p else "Reading")

    batch = [p for p in pending if enabled(p)][:SYNC_LIMIT]
    projects = []
    sent = 0
    if args.write:
        if any(s.category != "Reading" for s in sources):
            store.save_items(radar)
        else:
            store.ensure_dir()
        checkpoint()
    for item in batch:
        try:
            if "commit_url" in item and "link" not in item:
                project = project_entry(item["commit_url"], item["title"])
                if not project:
                    pending.remove(item)
                    continue
                item.update(project)
            if "commit_url" in item:
                projects.append(item)
            if args.write:
                sent += send_entry(None, **item)
                pending.remove(item)
        except (ValueError, KeyError, OSError, HTTPException) as exc:
            errors.append(
                f"{item['feed']}/{item['entry']} delivery failed ({type(exc).__name__})"
            )
            # Retry behind the rest so a rejected entry cannot block the queue.
            pending.remove(item)
            pending.append(item)
    if args.write and batch:
        checkpoint()

    result = dict(
        preview=not args.write,
        feeds=report,
        selected=sum("link" in p for p in batch),
        projects=projects,
        sent=sent,
        pending=sum(enabled(p) for p in pending),
        errors=errors,
    )
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        if not args.write:
            print("Preview only. Nothing was written.")
            for item in batch:
                if "link" in item:
                    print(f"[{item['entry']}] {item['title']}")
                    if "commit_url" in item:
                        print(f"    {item['link']} from {item['commit_url']}")
        print(f"{len(report)} feeds fetched, {sent} sent, {result['pending']} pending.")
        for error in errors:
            print(error, file=sys.stderr)
    return int(bool(errors))


def cmd_reading(args: argparse.Namespace, store: StateStore) -> int:
    """Send ranked items from one subscription or import missing votes from Reading."""
    feeds: dict[str, list[FeedItem]] = {}
    for item in store.load_items().values():
        key = feed_id(item.feed_url)
        feeds.setdefault(key, []).append(item)

    def show(rows: list[dict]) -> None:
        if args.json:
            print(json.dumps(rows, indent=2, ensure_ascii=False))
            return
        if args.feed and not args.write:
            print("Preview only. Nothing was written.")
        if not rows:
            print("No matching entries.")
        for row in rows:
            print(f"[{row['id']}] {row['action']} · {row['title']}")
            if row.get("why_matched"):
                print("    " + ", ".join(row["why_matched"]))
            if "commit_url" in row:
                print(f"    {row['link']} from {row['commit_url']}")

    if not args.feed and not args.write and not args.feedback:
        show(
            [
                {
                    "id": key,
                    "title": items[0].feed_title
                    if items[0].feed_title != items[0].feed_url
                    else "Untitled feed",
                    "action": f"{len(items)} entries",
                }
                for key, items in feeds.items()
            ]
        )
        return 0
    if args.feed not in feeds or args.limit < 1:
        print(
            "Choose a listed feed with --feed ID and a positive limit.", file=sys.stderr
        )
        return 2
    try:
        records = reading_records(args.url, "list", "--all", "reading")
        known = {
            capture["entry_id"]: row["fields"]["status"]
            for row in records
            for capture in row["fields"]["captures"]
            if capture.get("feed_id") == args.feed
        }
        feedback = store.load_feedback()
        rows = []
        if args.feedback:
            now = utc_now_iso()
            for item in feeds[args.feed]:
                decision = known.get(item.id)
                if item.id in feedback or decision not in ("kept", "dismissed"):
                    continue
                rows.append({"id": item.id, "title": item.title, "action": decision})
                feedback[item.id] = vote(item, decision, now)
            if args.write and rows:
                store.save_feedback(feedback)
        else:
            project_feed = PROJECT_FEED.fullmatch(feeds[args.feed][0].feed_url)
            candidates = [
                i
                for i in feeds[args.feed]
                if i.id not in feedback
                and i.link
                and i.feed_url not in (i.link, i.title)
                and (not project_feed or project_title(i))
            ]
            profile = (
                parse_interest_profile(Path(args.interests)) if args.interests else None
            )
            # Cap first. Repeating the same command must not send the next page.
            for rank in rank_items(candidates, profile, feedback)[: args.limit]:
                item = rank.item
                title, details = item.title, {"link": item.link}
                if project_feed:
                    title = project_title(item)
                    details = project_entry(item.link, title)
                    if not details:
                        continue
                    details["commit_url"] = item.link
                action = "In Reading" if item.id in known else "Send"
                if args.write and item.id not in known:
                    changed = send_entry(args.url, args.feed, item.id, title, **details)
                    action = "Sent" if changed else "In Reading"
                rows.append(
                    {
                        "id": item.id,
                        "title": title,
                        **(details if project_feed else {}),
                        "action": action,
                        "score": rank.score,
                        "why_matched": rank.why_matched,
                    }
                )
        show(rows)
        return 0
    except (ValueError, KeyError, OSError, HTTPException) as exc:
        print(f"Reading failed. Preview again before retrying. {exc}", file=sys.stderr)
        return 2


# ---------------------------------------------------------------------------
# CLI parser
# ---------------------------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    root_common = argparse.ArgumentParser(add_help=False)
    root_common.add_argument(
        "--state-dir",
        default=os.environ.get("FEED_TRIAGE_STATE_DIR", str(DEFAULT_STATE_DIR)),
        help="Local state directory (default: ~/.local/state/sjel/feed-triage)",
    )
    root_common.add_argument(
        "--json", action="store_true", help="Output machine-readable JSON"
    )

    sub_common = argparse.ArgumentParser(add_help=False)
    sub_common.add_argument(
        "--state-dir",
        default=argparse.SUPPRESS,
        help="Local state directory (default: ~/.local/state/sjel/feed-triage)",
    )
    sub_common.add_argument(
        "--json",
        action="store_true",
        default=argparse.SUPPRESS,
        help="Output machine-readable JSON",
    )

    parser = argparse.ArgumentParser(
        prog="feed-triage",
        description="Zero-daemon RSS/Atom feed triage CLI with explainable local ranking.",
        parents=[root_common],
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_fetch = sub.add_parser(
        "fetch",
        parents=[sub_common],
        help="Fetch feeds from a list, URL, or XML fixture",
    )
    p_fetch.add_argument("--feeds", help="Path to Markdown feed list or OPML file")
    p_fetch.add_argument(
        "--url", action="append", help="Feed URL to fetch (repeatable)"
    )
    p_fetch.add_argument(
        "--fixture",
        action="append",
        help="Local RSS/Atom XML file to ingest offline (repeatable)",
    )
    p_fetch.add_argument(
        "--timeout", type=int, default=15, help="HTTP timeout in seconds (default: 15)"
    )

    sync = sub.add_parser(
        "sync",
        parents=[sub_common],
        help="Preview Radar feeds, new projects and Reading links",
    )
    sync.add_argument(
        "--feeds", required=True, help="OPML file with Radar and Reading folders"
    )
    sync.add_argument(
        "--write",
        action="store_true",
        help="Update Radar and send new links to Reading",
    )

    p_preview = sub.add_parser(
        "preview", parents=[sub_common], help="Rank and preview unseen items"
    )
    p_preview.add_argument("--interests", help="Path to Markdown interest profile")
    p_preview.add_argument(
        "--limit", type=int, default=20, help="Maximum items to display (default: 20)"
    )
    p_preview.add_argument(
        "--top-terms",
        type=int,
        default=5,
        help="Number of matched terms to show (default: 5)",
    )
    p_preview.add_argument(
        "--include-decided",
        action="store_true",
        help="Include already kept/dismissed items",
    )

    reading = sub.add_parser(
        "reading",
        parents=[sub_common],
        help="List local subscriptions or preview one in Reading",
    )
    reading.add_argument("--feed", help="One subscription ID from the local list")
    reading.add_argument("--interests", help="Path to Markdown interest profile")
    reading.add_argument(
        "--limit", type=int, default=5, help="Top entries to send (default 5)"
    )
    reading.add_argument("--url", help="Use another Sjel app address")
    reading.add_argument(
        "--feedback",
        action="store_true",
        help="Import missing local decisions instead of sending links",
    )
    reading.add_argument(
        "--write", action="store_true", help="Apply the previewed changes"
    )

    p_decide = sub.add_parser(
        "decide", parents=[sub_common], help="Record keep or dismiss decisions"
    )
    p_decide.add_argument("--keep", nargs="+", metavar="ID", help="Item ID(s) to keep")
    p_decide.add_argument(
        "--dismiss", nargs="+", metavar="ID", help="Item ID(s) to dismiss"
    )

    p_save = sub.add_parser(
        "save",
        parents=[sub_common],
        help="Save kept items to $SJEL_VAULT/Inbox/",
    )
    p_save.add_argument("--vault", help="Vault root path (defaults to $SJEL_VAULT)")
    p_save.add_argument(
        "--id", nargs="+", metavar="ID", help="Specific item ID(s) to save"
    )
    p_save.add_argument(
        "--dry-run", action="store_true", help="Show target paths without writing files"
    )

    return parser


def main(argv: Sequence[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    store = StateStore(Path(args.state_dir).expanduser())

    if args.command == "fetch":
        return cmd_fetch(args, store)
    if args.command == "sync":
        return cmd_sync(args, store)
    if args.command == "preview":
        return cmd_preview(args, store)
    if args.command == "reading":
        return cmd_reading(args, store)
    if args.command == "decide":
        return cmd_decide(args, store)
    if args.command == "save":
        return cmd_save(args, store)
    parser.error(f"Unknown command: {args.command}")
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
