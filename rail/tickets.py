"""Parse DB/rail tickets (.ics, email/plain text, Gmail MIME JSON). It writes no trip.

Prints the table of Sjel Mac TravelChangeReview (`| Train | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |`).
"""

from __future__ import annotations

import base64
import datetime as dt
import json
import re
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

BERLIN_TZ = ZoneInfo("Europe/Berlin")

TRAIN_TABLE_HEADER = (
    "| Train | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |"
)
TRAIN_TABLE_SEP = "| --- | --- | --- | --- | --- | --- |"

_TRAIN_CODE_RE = re.compile(
    r"\b(ICE|IC|EC|ECE|RJX|RJ|TGV|NJ|EN|RE|RB|MEX|S)\s*([0-9]{1,5})\b"
)
_REF_RE = re.compile(
    r"(?:Auftragsnummer|Buchungscode|Order(?:\s+number)?|Booking\s*(?:ref|code))[:\s#]+([A-Z0-9]{5,12})",
    re.IGNORECASE,
)
_SEAT_RE = re.compile(
    r"(?:Wagen|Coach)\s*(\d+)[^0-9A-Za-z]{1,6}(?:Platz|Seat)\s*(\d+[A-Za-z]?)",
    re.IGNORECASE,
)
_FARE_RE = re.compile(
    r"\b(Super\s*Sparpreis|Sparpreis|Flexpreis(?:\s*Plus)?|Deutschland-?Ticket)\b",
    re.IGNORECASE,
)
_DATE_DMY_RE = re.compile(r"\b(\d{2})\.(\d{2})\.(\d{4})\b")
_DATE_ISO_RE = re.compile(r"\b(\d{4})-(\d{2})-(\d{2})\b")
_TIME_RE = re.compile(r"\b(\d{1,2}):(\d{2})\b")


@dataclass(frozen=True)
class TicketLeg:
    train: str
    origin: str
    destination: str
    departs_iso: str
    arrives_iso: str
    replaces: str = ""
    booking_ref: str = ""
    coach_seat: str = ""
    fare_type: str = ""

    def to_markdown_row(self) -> str:
        safe_origin = self.origin.replace("|", "/").strip()
        safe_dest = self.destination.replace("|", "/").strip()
        return (
            f"| {self.train} | {safe_origin} | {safe_dest} "
            f"| {self.departs_iso} | {self.arrives_iso} | {self.replaces} |"
        )

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


def _berlin_iso(year: int, month: int, day: int, hour: int, minute: int) -> str:
    local = dt.datetime(year, month, day, hour, minute, 0, tzinfo=BERLIN_TZ)
    return local.isoformat(timespec="seconds")


def _parse_ics_dt(raw: str) -> str | None:
    value = raw.strip()
    if ":" in value:
        value = value.rsplit(":", 1)[-1].strip()
    if value.endswith("Z"):
        try:
            utc_dt = dt.datetime.strptime(value, "%Y%m%dT%H%M%SZ").replace(
                tzinfo=dt.timezone.utc
            )
            return utc_dt.astimezone(BERLIN_TZ).isoformat(timespec="seconds")
        except ValueError:
            return None
    for fmt in ("%Y%m%dT%H%M%S", "%Y%m%dT%H%M"):
        try:
            naive = dt.datetime.strptime(value, fmt)
            return naive.replace(tzinfo=BERLIN_TZ).isoformat(timespec="seconds")
        except ValueError:
            continue
    return None


def parse_ics_tickets(ics_text: str) -> list[TicketLeg]:
    """Parse VEVENT blocks from a DB / transit .ics calendar attachment."""
    # Unfold RFC 5545 folded lines
    unfolded = re.sub(r"\r?\n[ \t]", "", ics_text)
    blocks = re.findall(r"BEGIN:VEVENT(.*?)END:VEVENT", unfolded, re.DOTALL)
    legs: list[TicketLeg] = []

    for block in blocks:
        props: dict[str, str] = {}
        for line in block.splitlines():
            if ":" not in line:
                continue
            key, val = line.split(":", 1)
            base_key = key.split(";", 1)[0].strip().upper()
            props[base_key] = val.strip().replace("\\n", "\n").replace("\\,", ",")

        summary = props.get("SUMMARY", "")
        desc = props.get("DESCRIPTION", "")
        blob = f"{summary}\n{desc}"

        dep_iso = _parse_ics_dt(props.get("DTSTART", ""))
        arr_iso = _parse_ics_dt(props.get("DTEND", ""))
        if not dep_iso or not arr_iso:
            continue
        if dt.datetime.fromisoformat(arr_iso) <= dt.datetime.fromisoformat(dep_iso):
            continue

        m_train = _TRAIN_CODE_RE.search(blob)
        if not m_train:
            continue
        train = f"{m_train.group(1)} {m_train.group(2)}"

        # Extract origin -> destination from SUMMARY or DESCRIPTION
        origin, dest = (
            _extract_route_pair(summary)
            or _extract_route_pair(desc)
            or (props.get("LOCATION", ""), "")
        )
        if not origin or not dest:
            continue

        ref_m = _REF_RE.search(blob)
        seat_m = _SEAT_RE.search(blob)
        fare_m = _FARE_RE.search(blob)
        legs.append(
            TicketLeg(
                train=train,
                origin=origin,
                destination=dest,
                departs_iso=dep_iso,
                arrives_iso=arr_iso,
                booking_ref=ref_m.group(1).upper() if ref_m else "",
                coach_seat=f"Coach {seat_m.group(1)} Seat {seat_m.group(2)}"
                if seat_m
                else "",
                fare_type=fare_m.group(1) if fare_m else "",
            )
        )
    return legs


def _extract_route_pair(text: str) -> tuple[str, str] | None:
    """Match patterns like `Köln Hbf -> München Hbf`, `Köln Hbf → München Hbf`, or `Köln Hbf - München Hbf`."""
    cleaned = re.sub(r"\b(ICE|IC|EC|ECE|RE|RB|S)\s*\d+\b[:\s-]*", "", text)
    for sep in ("→", "->", " nach ", " to ", " - "):
        if sep in cleaned:
            left, right = cleaned.split(sep, 1)
            left = left.rsplit("|", 1)[-1].strip(" -|,:()[]\t\r\n")
            right = right.split("\n", 1)[0].split("|", 1)[0].strip(" -|,:()[]\t\r\n")
            # Strip trailing parentheticals or times
            right = re.sub(r"\s*\(.*$", "", right).strip()
            if left and right and len(left) <= 60 and len(right) <= 60:
                return left, right
    return None


def parse_ticket_text(text: str) -> list[TicketLeg]:
    """Parse DB confirmation email, DB Navigator share text, or PDF text into TicketLeg entries."""
    if "BEGIN:VEVENT" in text:
        ics_legs = parse_ics_tickets(text)
        if ics_legs:
            return ics_legs

    ref_m = _REF_RE.search(text)
    seat_m = _SEAT_RE.search(text)
    fare_m = _FARE_RE.search(text)
    booking_ref = ref_m.group(1).upper() if ref_m else ""
    coach_seat = f"Coach {seat_m.group(1)} Seat {seat_m.group(2)}" if seat_m else ""
    fare_type = fare_m.group(1) if fare_m else ""

    # Determine date from DD.MM.YYYY or YYYY-MM-DD
    date_tuple: tuple[int, int, int] | None = None
    m_dmy = _DATE_DMY_RE.search(text)
    if m_dmy:
        date_tuple = (int(m_dmy.group(3)), int(m_dmy.group(2)), int(m_dmy.group(1)))
    else:
        m_iso = _DATE_ISO_RE.search(text)
        if m_iso:
            date_tuple = (int(m_iso.group(1)), int(m_iso.group(2)), int(m_iso.group(3)))
    if date_tuple is None:
        return []

    year, month, day = date_tuple
    legs: list[TicketLeg] = []
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]

    # Pattern 1: single-line legs like `ICE 572 | Köln Hbf -> München Hbf | 08:12 - 12:34`
    for line in lines:
        m_tr = _TRAIN_CODE_RE.search(line)
        times = _TIME_RE.findall(line)
        if m_tr and len(times) >= 2:
            pair = _extract_route_pair(re.sub(r"\b\d{1,2}:\d{2}\b", "", line))
            if pair:
                dep_h, dep_m = int(times[0][0]), int(times[0][1])
                arr_h, arr_m = int(times[1][0]), int(times[1][1])
                dep_iso = _berlin_iso(year, month, day, dep_h, dep_m)
                arr_dt = dt.datetime(
                    year, month, day, arr_h, arr_m, 0, tzinfo=BERLIN_TZ
                )
                dep_dt = dt.datetime.fromisoformat(dep_iso)
                if arr_dt <= dep_dt:
                    arr_dt += dt.timedelta(days=1)
                legs.append(
                    TicketLeg(
                        train=f"{m_tr.group(1)} {m_tr.group(2)}",
                        origin=pair[0],
                        destination=pair[1],
                        departs_iso=dep_iso,
                        arrives_iso=arr_dt.isoformat(timespec="seconds"),
                        booking_ref=booking_ref,
                        coach_seat=coach_seat,
                        fare_type=fare_type,
                    )
                )

    if legs:
        return legs

    # Pattern 2: multi-line DB confirmation block (train on one line, route & times across nearby lines)
    m_tr = _TRAIN_CODE_RE.search(text)
    times = _TIME_RE.findall(text)
    pair = _extract_route_pair(text)
    if m_tr and len(times) >= 2 and pair:
        dep_h, dep_m = int(times[0][0]), int(times[0][1])
        arr_h, arr_m = int(times[1][0]), int(times[1][1])
        dep_iso = _berlin_iso(year, month, day, dep_h, dep_m)
        arr_dt = dt.datetime(year, month, day, arr_h, arr_m, 0, tzinfo=BERLIN_TZ)
        dep_dt = dt.datetime.fromisoformat(dep_iso)
        if arr_dt <= dep_dt:
            arr_dt += dt.timedelta(days=1)
        legs.append(
            TicketLeg(
                train=f"{m_tr.group(1)} {m_tr.group(2)}",
                origin=pair[0],
                destination=pair[1],
                departs_iso=dep_iso,
                arrives_iso=arr_dt.isoformat(timespec="seconds"),
                booking_ref=booking_ref,
                coach_seat=coach_seat,
                fare_type=fare_type,
            )
        )
    return legs


def extract_text_from_gmail_json(raw_json: str) -> list[str]:
    """Extract plain-text bodies and .ics attachments from Gmail MIME JSON (mail-triage format)."""
    data = json.loads(raw_json)
    messages = (
        data.get("messages", [])
        if isinstance(data, dict)
        else (data if isinstance(data, list) else [])
    )
    texts: list[str] = []

    def walk(part: dict[str, Any]) -> None:
        mime = str(part.get("mimeType") or "").lower()
        body = part.get("body") or {}
        b64 = body.get("data")
        if (
            isinstance(b64, str)
            and b64
            and mime in ("text/plain", "text/calendar", "application/ics")
        ):
            padded = b64 + "=" * (-len(b64) % 4)
            try:
                decoded = base64.urlsafe_b64decode(padded.encode("ascii")).decode(
                    "utf-8", errors="ignore"
                )
                if decoded.strip():
                    texts.append(decoded)
            except Exception:
                pass
        for sub in part.get("parts") or []:
            if isinstance(sub, dict):
                walk(sub)

    for msg in messages:
        if isinstance(msg, dict) and isinstance(msg.get("payload"), dict):
            walk(msg["payload"])
    return texts


def list_vault_trips(vault_path: Path) -> list[dict[str, Any]]:
    trips_dir = vault_path / "Atlas" / "Events" / "Trips"
    if not trips_dir.is_dir():
        return []
    results: list[dict[str, Any]] = []
    for note in sorted(trips_dir.glob("*.md")):
        text = note.read_text(encoding="utf-8", errors="ignore")
        lines = [ln.strip() for ln in text.splitlines()]
        confirmed = 0
        if TRAIN_TABLE_HEADER in lines:
            idx = lines.index(TRAIN_TABLE_HEADER) + 2
            while idx < len(lines) and lines[idx].startswith("|"):
                confirmed += 1
                idx += 1
        results.append(
            {
                "name": note.stem,
                "path": str(note),
                "confirmed_trains": confirmed,
            }
        )
    return results
