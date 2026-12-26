"""Historical stop-event distributions shared by evaluation and the Rail CLI."""

from __future__ import annotations

import datetime as dt
import json
import re
import sqlite3
from contextlib import closing, contextmanager
from dataclasses import dataclass
from pathlib import Path
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

CACHE = Path.home() / ".cache" / "sjel-rail"
HISTORY_PATH = CACHE / "history.sqlite"
BOOSTED_HISTORY_PATH = CACHE / "boosted-history.sqlite"
SCHEMA_VERSION = 1
BOARDING_MINUTES = 5
MAX_GAP_MINUTES = 30

RAIL_TYPES = frozenset(
    (
        "ICE IC EC ECE EN NJ RJ RJX TGV FLX RE RB IRE S R MEX D IR TER "
        "HLB ARV BRB ERB OE NWB NX AG SBH SWE VIA VLX EB AVG MRB NBE NEB ABR RRB "
        "SBB ERX STB TR CAN ME VBG WFB TL RT OPB CB ENO WBA TLX BOB HAN EVB TD FEG "
        "WEG AKN ALX RTB MDS TRI REX WB NEG DB CLR DAB BE EUR PRE OS HSB MBB LE "
        "SAB SVG EX SOE DWE ES UEX LEO KD ÖBA KTB MSM RBP UEF DBK"
    ).split()
)
NUMBERED_LONG_DISTANCE = frozenset("ICE IC EC ECE EN NJ RJ RJX TGV FLX".split())

# Each level drops at least one feature. The minimum refers to scheduled events
# with a usable outcome, including cancellations.
LEVELS = (
    (1, ("eva", "kind", "number", "hour", "weekday"), 6),
    (2, ("eva", "kind", "number", "hour"), 15),
    (3, ("eva", "kind", "hour", "weekday"), 30),
    (4, ("eva", "kind", "hour"), 30),
    (5, ("eva", "kind"), 30),
    (6, ("kind",), 30),
)
FEATURE_DEFAULTS = {"eva": 0, "kind": "", "number": "", "hour": -1, "weekday": 0}
FEATURES = tuple(FEATURE_DEFAULTS)


@dataclass(frozen=True)
class Distribution:
    bins: tuple[tuple[int, int], ...]
    cancelled: int
    level: int = 0

    @property
    def observations(self) -> int:
        return self.cancelled + sum(count for _, count in self.bins)


def arrival_only_hold(incoming: Distribution, slack_minutes: float) -> float:
    return (
        sum(count for delay, count in incoming.bins if delay <= slack_minutes)
        / incoming.observations
    )


def connection_hold(
    incoming: Distribution, outgoing: Distribution, slack_minutes: float
) -> float:
    """P(arrival delay - departure delay <= slack, neither event cancelled)."""
    accepted = incoming_index = combinations = 0
    for departure_delay, departures in outgoing.bins:
        while incoming_index < len(incoming.bins):
            arrival_delay, arrivals = incoming.bins[incoming_index]
            if arrival_delay - departure_delay > slack_minutes:
                break
            accepted += arrivals
            incoming_index += 1
        combinations += departures * accepted
    return combinations / (incoming.observations * outgoing.observations)


def train_identity(
    product_name: str, display_name: str, run_number: str
) -> tuple[str, str]:
    for label in (product_name, display_name):
        prefix = re.match(r"[^\W\d_]+", label.strip().upper())
        if prefix and prefix[0] in RAIL_TYPES:
            kind = prefix[0]
            break
    else:
        return "", ""
    number = run_number.strip().lstrip("0")
    if not number and kind in NUMBERED_LONG_DISTANCE:
        published = re.fullmatch(rf"{kind}\s*([0-9]+)", display_name.strip().upper())
        if published:
            number = published[1].lstrip("0")
    return kind, number


def station_number(value: object) -> int | None:
    key = str(value).strip()
    if key.isascii() and key.isdecimal() and len(key) <= 8:
        return int(key) or None
    return None


@dataclass(frozen=True)
class StopEvent:
    eva: int | None
    planned: str | None
    kind: str
    number: str
    cancelled: bool


@dataclass(frozen=True)
class TransferRisk:
    station: str
    status: str
    planned_gap_minutes: float | None = None
    hold_probability: float | None = None
    lookup_levels: tuple[int, int] | None = None


def berlin_time(timestamp: str | None, zone: ZoneInfo) -> dt.datetime | None:
    try:
        time = dt.datetime.fromisoformat(timestamp) if timestamp else None
    except (TypeError, ValueError):
        return None
    if time is None:
        return None
    return time.astimezone(zone) if time.tzinfo else time.replace(tzinfo=zone)


def estimate_transfer(
    history: Lookup | None,
    station: str,
    arrival: StopEvent,
    departure: StopEvent,
    *,
    walking: bool = False,
) -> TransferRisk:
    if arrival.cancelled or departure.cancelled:
        return TransferRisk(station, "cancelled", hold_probability=0.0)
    if walking or arrival.eva is None or arrival.eva != departure.eva:
        return TransferRisk(station, "station_or_walk")
    if not arrival.kind or not departure.kind:
        return TransferRisk(station, "unsupported_service")
    try:
        zone = ZoneInfo("Europe/Berlin")
    except ZoneInfoNotFoundError:
        return TransferRisk(station, "timezone_unavailable")
    arriving = berlin_time(arrival.planned, zone)
    departing = berlin_time(departure.planned, zone)
    if arriving is None or departing is None:
        return TransferRisk(station, "missing_timetable")
    gap = (
        departing.astimezone(dt.timezone.utc) - arriving.astimezone(dt.timezone.utc)
    ).total_seconds() / 60
    if any(
        time.replace(fold=0).utcoffset() != time.replace(fold=1).utcoffset()
        for time in (arriving, departing)
    ):
        return TransferRisk(station, "clock_change", gap)
    if not BOARDING_MINUTES <= gap <= MAX_GAP_MINUTES:
        return TransferRisk(station, "outside_evaluated_gap", gap)
    if history is None:
        return TransferRisk(station, "history_unavailable", gap)
    incoming = history.distribution(
        "arrival",
        arrival.eva,
        arrival.kind,
        arrival.number,
        arriving.hour,
        arriving.isoweekday(),
    )
    outgoing = history.distribution(
        "departure",
        departure.eva,
        departure.kind,
        departure.number,
        departing.hour,
        departing.isoweekday(),
    )
    if incoming is None or outgoing is None:
        return TransferRisk(station, "no_history", gap)
    return TransferRisk(
        station,
        "estimated",
        gap,
        connection_hold(incoming, outgoing, gap - BOARDING_MINUTES),
        (incoming.level, outgoing.level),
    )


@contextmanager
def lookup(path: Path):
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        (version,) = db.execute("PRAGMA user_version").fetchone()
        if version != SCHEMA_VERSION:
            raise ValueError(f"Unsupported Rail history format {version}")
        db.execute(
            f"SELECT level, event, {', '.join(FEATURES)}, bins, cancelled FROM distributions LIMIT 0"
        )
        yield Lookup(db)


class Lookup:
    def __init__(self, db: sqlite3.Connection):
        self.db = db

    def distribution(
        self,
        event: str,
        eva: int | None,
        kind: str,
        number: str | None,
        hour: int,
        weekday: int,
    ) -> Distribution | None:
        values = dict(zip(FEATURES, (eva, kind, number, hour, weekday)))
        for level, features, _ in LEVELS:
            if any(
                values[feature] is None or values[feature] == "" for feature in features
            ):
                continue
            key = tuple(
                values[feature] if feature in features else FEATURE_DEFAULTS[feature]
                for feature in FEATURES
            )
            found = self.db.execute(
                """SELECT bins, cancelled FROM distributions
                   WHERE level = ? AND event = ? AND eva = ? AND kind = ?
                     AND number = ? AND hour = ? AND weekday = ?""",
                (level, event, *key),
            ).fetchone()
            if found:
                bins, cancelled = found
                return Distribution(
                    tuple(map(tuple, json.loads(bins))), cancelled, level
                )
        return None
