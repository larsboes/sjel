"""Commute resilience, road closure status, upstream delay propagation, and P90 scoring.

Zero external dependencies (Python 3 stdlib only). Reuses rail.py's HAFAS client and state dir.
"""

from __future__ import annotations

import datetime as dt
import json
import math
import os
import re
import sqlite3
import statistics
import tempfile
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any, Callable

AUTOBAHN_BASE_URL = "https://verkehr.autobahn.de/o/autobahn"
CONFIG = Path.home() / ".config/sjel/rail.json"
_ROAD_LINE_RE = re.compile(r"\b(bus|sev|ersatz|ers)\b", re.IGNORECASE)
_LINE_NORM_RE = re.compile(r"[^a-z0-9]+")


@dataclass(frozen=True)
class CorridorSpec:
    id: str
    name: str
    origin_id: str
    origin_name: str
    destination_id: str
    destination_name: str
    via_id: str | None = None
    via_name: str | None = None
    direct: bool = False
    upstream_station_id: str | None = None
    upstream_station_name: str | None = None
    upstream_lines: tuple[str, ...] = ()
    # The evening commute can have another upstream station. Without one, both directions use the same.
    reverse_upstream_station_id: str | None = None
    reverse_upstream_station_name: str | None = None
    headway_min: int = 20

    def reversed(self) -> CorridorSpec:
        return CorridorSpec(
            id=self.id,
            name=self.name,
            origin_id=self.destination_id,
            origin_name=self.destination_name,
            destination_id=self.origin_id,
            destination_name=self.origin_name,
            via_id=self.via_id,
            via_name=self.via_name,
            direct=self.direct,
            upstream_station_id=self.reverse_upstream_station_id
            or self.upstream_station_id,
            upstream_station_name=self.reverse_upstream_station_name
            or self.upstream_station_name,
            upstream_lines=self.upstream_lines,
            headway_min=self.headway_min,
        )


@dataclass(frozen=True)
class RoadWatch:
    """The motorway of the commute, and the words that mark a closure of its critical section."""

    highway: str = ""
    section: str = ""
    closure_keywords: tuple[str, ...] = ()


def load_config() -> dict[str, Any]:
    """The private places and commute from CONFIG. Empty when the file does not exist."""
    from rail import RailError

    try:
        config = json.loads(CONFIG.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as exc:
        raise RailError(f"cannot read {CONFIG}: {exc}") from exc
    if not isinstance(config, dict):
        raise RailError(f"{CONFIG} must hold a JSON object")
    return config


def load_road_watch() -> RoadWatch:
    road = load_config().get("commute", {}).get("road", {})
    return RoadWatch(
        highway=road.get("highway", ""),
        section=road.get("section", ""),
        closure_keywords=tuple(k.lower() for k in road.get("closure_keywords", ())),
    )


def load_corridors() -> tuple[CorridorSpec, ...]:
    """The commute corridors from CONFIG. There is no default, so a missing file stops the command."""
    from rail import RailError

    rows = load_config().get("commute", {}).get("corridors")
    if not rows:
        example = Path(__file__).resolve().parent / "config.example.json"
        raise RailError(
            f"no commute corridors in {CONFIG}. Copy {example} there and edit it."
        )
    try:
        return tuple(
            CorridorSpec(
                **row | {"upstream_lines": tuple(row.get("upstream_lines", ()))}
            )
            for row in rows
        )
    except TypeError as exc:
        raise RailError(f"check commute.corridors in {CONFIG}: {exc}") from exc


@dataclass(frozen=True)
class RoadStatus:
    highway: str
    # Sjel for Mac reads this key from commute-latest.json.
    road_closed: bool
    closure_count: int
    warning_count: int
    congestion_factor: float
    headlines: tuple[str, ...] = ()
    section: str = ""
    error: str | None = None

    @property
    def label(self) -> str:
        return f"{self.highway} {self.section}".strip()

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


@dataclass(frozen=True)
class UpstreamSignal:
    station: str
    line: str
    delay_min: int
    cancelled: bool = False

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


@dataclass(frozen=True)
class CorridorAssessment:
    corridor_id: str
    corridor_name: str
    status: str  # recommended, ok, degraded, avoid
    departure: str | None
    arrival: str | None
    legs_summary: str
    scheduled_min: int | None
    expected_min: int | None
    p90_min: int | None
    live_delay_min: int
    transfer_confidence_pct: int
    exclusive_track: bool
    cancelled: bool
    reasons: tuple[str, ...] = ()
    upstream: tuple[UpstreamSignal, ...] = ()

    def to_dict(self) -> dict[str, Any]:
        data = asdict(self)
        data["reasons"] = list(self.reasons)
        data["upstream"] = [u.to_dict() for u in self.upstream]
        return data


@dataclass(frozen=True)
class CommuteReport:
    observed_at: str
    direction: str  # morning, evening
    origin: str
    destination: str
    road_status: RoadStatus
    recommended_id: str | None
    headline: str
    corridors: tuple[CorridorAssessment, ...]

    def to_dict(self) -> dict[str, Any]:
        return {
            "observed_at": self.observed_at,
            "direction": self.direction,
            "origin": self.origin,
            "destination": self.destination,
            "road_status": self.road_status.to_dict(),
            "recommended_id": self.recommended_id,
            "headline": self.headline,
            "corridors": [c.to_dict() for c in self.corridors],
        }


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------


def _norm_line(name: str) -> str:
    return _LINE_NORM_RE.sub("", name.lower())


def is_rush_hour(when: dt.datetime) -> bool:
    hm = when.hour * 60 + when.minute
    return (7 * 60 <= hm <= 9 * 60 + 30) or (16 * 60 <= hm <= 18 * 60 + 30)


def is_exclusive_track_leg(
    product: str | None, line_name: str, walking: bool = False
) -> bool:
    """Return True when a leg runs on dedicated rail/Stadtbahn right-of-way (not road traffic)."""
    if walking:
        return True
    prod = (product or "").strip().lower()
    if prod == "bus":
        return False
    if _ROAD_LINE_RE.search(line_name or ""):
        return False
    return True


def _parse_iso(value: str | None) -> dt.datetime | None:
    if not value:
        return None
    text = value.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        return dt.datetime.fromisoformat(text)
    except ValueError:
        return None


def _percentile(values: list[float], pct: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, max(0, int(math.ceil(pct * len(ordered))) - 1))
    return ordered[idx]


# ---------------------------------------------------------------------------
# Autobahn GmbH Road Status (free, zero API key)
# ---------------------------------------------------------------------------


def parse_road_payloads(
    closures_payload: dict[str, Any] | None,
    warnings_payload: dict[str, Any] | None,
    *,
    now: dt.datetime | None = None,
    highway: str,
    watch: RoadWatch = RoadWatch(),
) -> RoadStatus:
    now = now or dt.datetime.now()
    closures = (closures_payload or {}).get("closure") or []
    warnings = (warnings_payload or {}).get("warning") or []

    headlines: list[str] = []
    road_closed = False

    for item in closures:
        if not isinstance(item, dict):
            continue
        title = str(item.get("title") or "").strip()
        subtitle = str(item.get("subtitle") or "").strip()
        desc = " ".join(str(x) for x in (item.get("description") or []))
        blob = f"{title} {subtitle} {desc}".lower()
        if any(k in blob for k in watch.closure_keywords):
            road_closed = True
        if title:
            headlines.append(
                f"Closure: {title}" + (f" ({subtitle})" if subtitle else "")
            )

    for item in warnings:
        if not isinstance(item, dict):
            continue
        title = str(item.get("title") or "").strip()
        subtitle = str(item.get("subtitle") or "").strip()
        if title:
            headlines.append(
                f"Warning: {title}" + (f" ({subtitle})" if subtitle else "")
            )

    factor = 1.0
    if road_closed:
        factor = 2.2
    elif closures:
        factor = 1.7
    elif warnings:
        factor = 1.4
    if is_rush_hour(now) and factor > 1.0:
        factor = min(3.5, round(factor + 0.4, 2))
    elif is_rush_hour(now):
        factor = 1.25

    return RoadStatus(
        highway=highway,
        road_closed=road_closed,
        closure_count=len(closures),
        warning_count=len(warnings),
        congestion_factor=round(factor, 2),
        headlines=tuple(headlines[:4]),
        section=watch.section,
    )


def fetch_road_status(
    http_get_json: Callable[[str], Any],
    *,
    now: dt.datetime | None = None,
    highway: str,
    watch: RoadWatch = RoadWatch(),
) -> RoadStatus:
    try:
        closures = http_get_json(f"{AUTOBAHN_BASE_URL}/{highway}/services/closure")
        warnings = http_get_json(f"{AUTOBAHN_BASE_URL}/{highway}/services/warning")
        return parse_road_payloads(
            closures, warnings, now=now, highway=highway, watch=watch
        )
    except Exception as exc:
        # Graceful degradation when offline or Autobahn API is unreachable.
        now = now or dt.datetime.now()
        return RoadStatus(
            highway=highway,
            road_closed=False,
            closure_count=0,
            warning_count=0,
            congestion_factor=1.25 if is_rush_hour(now) else 1.0,
            section=watch.section,
            error=str(exc)[:160],
        )


# ---------------------------------------------------------------------------
# Upstream Delay Propagation (station departures)
# ---------------------------------------------------------------------------


def parse_upstream_departures(
    payload: Any,
    station_name: str,
    target_lines: tuple[str, ...],
) -> list[UpstreamSignal]:
    if not target_lines:
        return []
    wanted = {_norm_line(line) for line in target_lines}
    departures = (
        payload.get("departures", [])
        if isinstance(payload, dict)
        else (payload if isinstance(payload, list) else [])
    )
    best_by_line: dict[str, UpstreamSignal] = {}
    for dep in departures:
        if not isinstance(dep, dict):
            continue
        line = dep.get("line") or {}
        line_name = str(line.get("name") or line.get("productName") or "").strip()
        norm = _norm_line(line_name)
        if norm not in wanted:
            continue
        delay_sec = dep.get("delay")
        delay_min = (
            int(round(delay_sec / 60)) if isinstance(delay_sec, (int, float)) else 0
        )
        cancelled = bool(dep.get("cancelled", False))
        prev = best_by_line.get(norm)
        if (
            prev is None
            or (cancelled and not prev.cancelled)
            or delay_min > prev.delay_min
        ):
            best_by_line[norm] = UpstreamSignal(
                station=station_name,
                line=line_name,
                delay_min=max(0, delay_min),
                cancelled=cancelled,
            )
    return sorted(
        best_by_line.values(), key=lambda s: (-int(s.cancelled), -s.delay_min, s.line)
    )


def fetch_upstream_delays(
    client: Any,
    station_id: str,
    station_name: str,
    target_lines: tuple[str, ...],
) -> list[UpstreamSignal]:
    from rail import RailError, Station

    if not station_id or not target_lines:
        return []
    try:
        payload = client.departures(Station(id=station_id, name=station_name))
    except RailError:
        return []
    return parse_upstream_departures(payload, station_name, target_lines)


# ---------------------------------------------------------------------------
# Empirical Commute Recorder (SQLite) & Latest Snapshot JSON
# ---------------------------------------------------------------------------


def resolve_commute_db(state_dir: Path) -> Path:
    return state_dir / "commute.sqlite"


def resolve_commute_latest(state_dir: Path) -> Path:
    return state_dir / "commute-latest.json"


def _init_commute_db(conn: sqlite3.Connection) -> None:
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS commute_samples (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            observed_at TEXT NOT NULL,
            direction TEXT NOT NULL,
            corridor_id TEXT NOT NULL,
            corridor_name TEXT NOT NULL,
            scheduled_min INTEGER,
            expected_min INTEGER,
            p90_min INTEGER,
            delay_min INTEGER NOT NULL,
            transfer_confidence INTEGER NOT NULL,
            road_closed INTEGER NOT NULL,
            congestion_factor REAL NOT NULL,
            cancelled INTEGER NOT NULL,
            status TEXT NOT NULL
        )
        """
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_commute_corridor_time ON commute_samples (corridor_id, observed_at)"
    )


def load_empirical_p90_extra(
    db_path: Path, corridor_id: str, direction: str
) -> float | None:
    """Return empirical P90 delay overhead (minutes) for a corridor if >= 5 samples exist."""
    if not db_path.is_file():
        return None
    try:
        with sqlite3.connect(db_path) as conn:
            rows = conn.execute(
                """
                SELECT delay_min FROM commute_samples
                WHERE corridor_id = ? AND direction = ? AND cancelled = 0
                ORDER BY observed_at DESC LIMIT 200
                """,
                (corridor_id, direction),
            ).fetchall()
    except sqlite3.Error:
        return None
    if len(rows) < 5:
        return None
    delays = [float(max(0, r[0])) for r in rows]
    return round(_percentile(delays, 0.90), 1)


def record_commute_report(db_path: Path, report: CommuteReport) -> int:
    db_path.parent.mkdir(parents=True, exist_ok=True)
    with sqlite3.connect(db_path) as conn:
        _init_commute_db(conn)
        for c in report.corridors:
            conn.execute(
                """
                INSERT INTO commute_samples (
                    observed_at, direction, corridor_id, corridor_name,
                    scheduled_min, expected_min, p90_min, delay_min,
                    transfer_confidence, road_closed, congestion_factor,
                    cancelled, status
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    report.observed_at,
                    report.direction,
                    c.corridor_id,
                    c.corridor_name,
                    c.scheduled_min,
                    c.expected_min,
                    c.p90_min,
                    c.live_delay_min,
                    c.transfer_confidence_pct,
                    1 if report.road_status.road_closed else 0,
                    report.road_status.congestion_factor,
                    1 if c.cancelled else 0,
                    c.status,
                ),
            )
        conn.commit()
    return len(report.corridors)


def write_commute_latest(path: Path, report: CommuteReport) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        "w", dir=path.parent, delete=False, encoding="utf-8"
    ) as tmp:
        json.dump(report.to_dict(), tmp, indent=2)
        tmp.write("\n")
    os.replace(tmp.name, path)


def query_commute_stats(db_path: Path, days: int = 30) -> list[dict[str, Any]]:
    if not db_path.is_file():
        return []
    cutoff = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=days)).isoformat(
        timespec="seconds"
    )
    with sqlite3.connect(db_path) as conn:
        _init_commute_db(conn)
        rows = conn.execute(
            """
            SELECT corridor_id, corridor_name, direction, scheduled_min, expected_min, p90_min,
                   delay_min, transfer_confidence, cancelled
            FROM commute_samples
            WHERE observed_at >= ?
            """,
            (cutoff,),
        ).fetchall()

    grouped: dict[tuple[str, str], list[tuple[Any, ...]]] = {}
    for row in rows:
        grouped.setdefault((row[0], row[2]), []).append(row)

    stats: list[dict[str, Any]] = []
    for (cid, direction), items in sorted(grouped.items()):
        name = items[-1][1]
        p90s = [float(r[5]) for r in items if r[5] is not None and not r[8]]
        delays = [float(r[6]) for r in items if not r[8]]
        confs = [float(r[7]) for r in items]
        cancels = sum(1 for r in items if r[8])
        stats.append(
            {
                "corridor_id": cid,
                "corridor_name": name,
                "direction": direction,
                "samples": len(items),
                "median_delay_min": round(statistics.median(delays), 1)
                if delays
                else 0.0,
                "p90_delay_min": round(_percentile(delays, 0.90), 1) if delays else 0.0,
                "p90_travel_min": round(_percentile(p90s, 0.90), 1) if p90s else None,
                "avg_transfer_confidence_pct": int(round(statistics.mean(confs)))
                if confs
                else 0,
                "cancel_rate_pct": round(100.0 * cancels / len(items), 1),
            }
        )
    return stats


# ---------------------------------------------------------------------------
# P90 & Resilience Scoring Engine
# ---------------------------------------------------------------------------


def _transfer_catch_prob(buffer_min: float) -> float:
    """Smooth logistic transfer-catch probability given effective buffer minutes."""
    # 0m -> ~0.18, 3m -> ~0.50, 8m -> ~0.92, 12m -> ~0.98
    val = 1.0 / (1.0 + math.exp(-0.5 * (buffer_min - 3.0)))
    return max(0.05, min(0.98, val))


def score_journey_for_corridor(
    spec: CorridorSpec,
    journey: Any | None,
    road_status: RoadStatus,
    upstream: list[UpstreamSignal],
    empirical_p90_extra: float | None = None,
    error: str | None = None,
) -> CorridorAssessment:
    if journey is None:
        return CorridorAssessment(
            corridor_id=spec.id,
            corridor_name=spec.name,
            status="avoid",
            departure=None,
            arrival=None,
            legs_summary="No live journey found",
            scheduled_min=None,
            expected_min=None,
            p90_min=None,
            live_delay_min=0,
            transfer_confidence_pct=0,
            exclusive_track=True,
            cancelled=True,
            reasons=(
                f"Lookup failed: {error}"
                if error
                else "No departures returned for this corridor",
            ),
            upstream=tuple(upstream),
        )

    legs = list(journey.legs)
    transit_legs = [leg for leg in legs if not leg.walking]
    cancelled = any(leg.cancelled for leg in transit_legs)
    all_exclusive = all(
        is_exclusive_track_leg(leg.product, leg.line_name, leg.walking) for leg in legs
    )
    upstream_by_line = {_norm_line(u.line): u for u in upstream}

    reasons: list[str] = []
    if cancelled:
        reasons.append("Cancelled leg in journey")

    # Calculate scheduled duration, live delay, road congestion penalty, and upstream propagation.
    scheduled_min = journey.duration_min or 0
    live_delay_min = max(
        [0]
        + [
            leg.arrival_delay_min or leg.departure_delay_min or 0
            for leg in transit_legs
        ]
    )

    road_extra_min = 0.0
    upstream_extra_min = 0.0
    mode_p90_buffer = 0.0

    for leg in transit_legs:
        exclusive = is_exclusive_track_leg(leg.product, leg.line_name, leg.walking)
        dep_dt = _parse_iso(leg.departure)
        arr_dt = _parse_iso(leg.arrival)
        leg_min = (
            max(5.0, (arr_dt - dep_dt).total_seconds() / 60.0)
            if (dep_dt and arr_dt)
            else 15.0
        )

        if not exclusive:
            if road_status.congestion_factor > 1.0:
                extra = leg_min * (road_status.congestion_factor - 1.0)
                road_extra_min += extra
            mode_p90_buffer += 10.0 * road_status.congestion_factor
        else:
            prod = (leg.product or "").lower()
            if prod in ("suburban", "subway", "tram"):
                mode_p90_buffer += 2.0
            else:
                mode_p90_buffer += 7.0

        norm = _norm_line(leg.line_name)
        if norm in upstream_by_line:
            sig = upstream_by_line[norm]
            local_d = max(0, leg.departure_delay_min or leg.arrival_delay_min or 0)
            if sig.cancelled:
                cancelled = True
                reasons.append(f"{sig.line} cancelled upstream at {sig.station}")
            elif sig.delay_min > local_d:
                prop = (sig.delay_min - local_d) * 0.75
                upstream_extra_min += prop
                reasons.append(
                    f"{sig.line} +{sig.delay_min}m upstream at {sig.station}"
                )

    if not all_exclusive and road_status.road_closed:
        reasons.append(
            f"{road_status.label} closed (road penalty ×{road_status.congestion_factor:.1f})"
        )
    elif not all_exclusive and road_status.congestion_factor >= 1.4:
        reasons.append(
            f"{road_status.highway} traffic warnings active (road penalty ×{road_status.congestion_factor:.1f})"
        )

    # Transfer catch probability across consecutive transit legs.
    transfer_prob = 1.0
    missed_penalty_min = 0.0
    walk_buffer = 3.0
    for idx in range(len(transit_legs) - 1):
        prev_leg = transit_legs[idx]
        next_leg = transit_legs[idx + 1]
        prev_arr = _parse_iso(prev_leg.arrival)
        next_dep = _parse_iso(next_leg.departure)
        if prev_arr and next_dep:
            raw_gap = (next_dep - prev_arr).total_seconds() / 60.0
            prev_exclusive = is_exclusive_track_leg(
                prev_leg.product, prev_leg.line_name
            )
            risk_slip = upstream_extra_min if idx == 0 else 0.0
            if not prev_exclusive:
                risk_slip += road_extra_min * 0.5
            effective_buf = raw_gap - walk_buffer - risk_slip
            p_catch = _transfer_catch_prob(effective_buf)
            transfer_prob *= p_catch
            if p_catch < 0.70:
                missed_penalty_min += (1.0 - p_catch) * float(spec.headway_min)
                reasons.append(
                    f"Tight transfer at {prev_leg.destination} ({int(round(raw_gap))}m gap)"
                )

    if cancelled:
        transfer_prob = 0.0

    # Combine expected & P90 arrival times.
    expected_min = int(round(scheduled_min + road_extra_min + upstream_extra_min))
    p90_overhead = (
        empirical_p90_extra if empirical_p90_extra is not None else mode_p90_buffer
    )
    p90_min = int(round(expected_min + p90_overhead + missed_penalty_min))
    conf_pct = int(round(transfer_prob * 100))

    if cancelled:
        status = "avoid"
    elif (not all_exclusive and road_status.road_closed) or conf_pct < 55:
        status = "degraded"
    else:
        status = "ok"

    if all_exclusive and not reasons:
        reasons.append("Dedicated rail right-of-way (immune to bridge traffic)")

    legs_summary = (
        " → ".join(leg.line_name for leg in transit_legs if leg.line_name) or "Direct"
    )
    return CorridorAssessment(
        corridor_id=spec.id,
        corridor_name=spec.name,
        status=status,
        departure=journey.departure,
        arrival=journey.arrival,
        legs_summary=legs_summary,
        scheduled_min=scheduled_min,
        expected_min=expected_min,
        p90_min=p90_min,
        live_delay_min=live_delay_min,
        transfer_confidence_pct=conf_pct,
        exclusive_track=all_exclusive,
        cancelled=cancelled,
        reasons=tuple(reasons),
        upstream=tuple(upstream),
    )


def evaluate_commute(
    client: Any,
    *,
    corridors: tuple[CorridorSpec, ...] | None = None,
    reverse: bool = False,
    when: str | None = None,
    state_dir: Path | None = None,
    road_status_override: RoadStatus | None = None,
    upstream_override: dict[str, list[UpstreamSignal]] | None = None,
    http_get_json: Callable[[str], Any] | None = None,
) -> CommuteReport:
    from rail import RailError

    now = dt.datetime.now(dt.timezone.utc)
    local_now = dt.datetime.now()
    corridors = corridors or load_corridors()
    active_corridors = tuple(c.reversed() for c in corridors) if reverse else corridors
    direction = "evening" if reverse else "morning"

    getter = http_get_json or getattr(client, "http_get_json", None)
    if road_status_override is not None:
        road = road_status_override
    else:
        watch = load_road_watch()
        if getter is not None and watch.highway:
            road = fetch_road_status(
                getter, now=local_now, highway=watch.highway, watch=watch
            )
        else:
            road = RoadStatus(watch.highway, False, 0, 0, 1.0, section=watch.section)

    db_path = resolve_commute_db(state_dir) if state_dir else None

    assessments: list[CorridorAssessment] = []
    for spec in active_corridors:
        try:
            journeys = _search_corridor_journeys(client, spec, when=when)
            error = None
        except RailError as exc:
            journeys, error = [], str(exc)
        best_journey = journeys[0] if journeys else None

        if upstream_override is not None and spec.id in upstream_override:
            up = upstream_override[spec.id]
        elif spec.upstream_station_id and getter is not None:
            up = fetch_upstream_delays(
                client,
                spec.upstream_station_id,
                spec.upstream_station_name or spec.upstream_station_id,
                spec.upstream_lines,
            )
        else:
            up = []

        emp_p90 = (
            load_empirical_p90_extra(db_path, spec.id, direction) if db_path else None
        )
        assessments.append(
            score_journey_for_corridor(spec, best_journey, road, up, emp_p90, error)
        )

    # Rank by: not cancelled, lowest P90 arrival time, highest transfer confidence.
    ranked = sorted(
        assessments,
        key=lambda a: (
            1 if a.cancelled else 0,
            a.p90_min if a.p90_min is not None else 9999,
            -a.transfer_confidence_pct,
        ),
    )

    recommended_id: str | None = None
    final_list: list[CorridorAssessment] = []
    for idx, item in enumerate(ranked):
        if idx == 0 and not item.cancelled and item.p90_min is not None:
            recommended_id = item.corridor_id
            final_list.append(
                CorridorAssessment(
                    corridor_id=item.corridor_id,
                    corridor_name=item.corridor_name,
                    status="recommended",
                    departure=item.departure,
                    arrival=item.arrival,
                    legs_summary=item.legs_summary,
                    scheduled_min=item.scheduled_min,
                    expected_min=item.expected_min,
                    p90_min=item.p90_min,
                    live_delay_min=item.live_delay_min,
                    transfer_confidence_pct=item.transfer_confidence_pct,
                    exclusive_track=item.exclusive_track,
                    cancelled=item.cancelled,
                    reasons=item.reasons,
                    upstream=item.upstream,
                )
            )
        else:
            final_list.append(item)

    if final_list and recommended_id:
        top = final_list[0]
        headline = (
            f"Recommend {top.corridor_name}: {top.scheduled_min}m sched, "
            f"{top.p90_min}m P90 ({top.transfer_confidence_pct}% conf)"
        )
    else:
        headline = "No reliable commute corridor found right now"

    origin_name = active_corridors[0].origin_name if active_corridors else ""
    dest_name = active_corridors[0].destination_name if active_corridors else ""
    return CommuteReport(
        observed_at=now.isoformat(timespec="seconds"),
        direction=direction,
        origin=origin_name,
        destination=dest_name,
        road_status=road,
        recommended_id=recommended_id,
        headline=headline,
        corridors=tuple(final_list),
    )


def _search_corridor_journeys(
    client: Any, spec: CorridorSpec, when: str | None = None
) -> list[Any]:
    """Query journeys for a corridor, supporting optional via-station routing."""
    from rail import Station

    return client.search_journeys(
        Station(id=spec.origin_id, name=spec.origin_name),
        Station(id=spec.destination_id, name=spec.destination_name),
        when=when,
        direct=spec.direct,
        results=3,
        via=Station(id=spec.via_id, name=spec.via_name or "") if spec.via_id else None,
    )


def format_commute_text(report: CommuteReport) -> str:
    lines = [
        f"Commute ({report.direction}): {report.origin} → {report.destination}",
        f"{report.road_status.label.replace(' ', ' / ', 1)}: {'CLOSED' if report.road_status.road_closed else 'open'} "
        f"(congestion ×{report.road_status.congestion_factor:.2f}, "
        f"{report.road_status.closure_count} closures, {report.road_status.warning_count} warnings)",
        f"Verdict: {report.headline}",
        "",
    ]
    for c in report.corridors:
        tag = c.status.upper()
        p90 = f"{c.p90_min}m P90" if c.p90_min is not None else "n/a"
        sched = f"{c.scheduled_min}m sched" if c.scheduled_min is not None else "n/a"
        track = "rail-only" if c.exclusive_track else "road-exposed"
        lines.append(
            f"  [{tag:11}] {c.corridor_name} ({c.legs_summary}) — {sched}, {p90}, "
            f"{c.transfer_confidence_pct}% conf [{track}]"
        )
        for reason in c.reasons:
            lines.append(f"                · {reason}")
    return "\n".join(lines)
