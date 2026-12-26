"""Generalized nationwide P90 transit reliability, arrive-by planning, vault places, and bailout checks.

Works for any A -> B in Germany (or Europe), combining:
- Dual-pass search (all modes + rail only)
- Automatic nationwide join against local `punctuality.sqlite`
- Headway-aware missed-transfer penalties & P90/P95 arrival forecasting
- Named places from the local config and the vault (`Atlas/Places/Transit.md`)
- En-route bailout recommendation when a transfer slips below confidence threshold
"""

from __future__ import annotations

import datetime as dt
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any, Callable

import commute

PLACES_RELPATH = Path("Atlas") / "Places" / "Transit.md"

DEFAULT_PLACES: dict[str, str] = {
    "cgn": "Köln/Bonn Flughafen",
    "fra": "Frankfurt(M) Flughafen Fernbf",
}

# These names never go to a journey service as a station name.
PRIVATE_PLACES = ("home", "work")

_HEADWAY_BY_PRODUCT: dict[str, int] = {
    "subway": 10,
    "tram": 10,
    "suburban": 20,
    "bus": 20,
    "ferry": 30,
    "regional": 30,
    "regionalexp": 30,
    "national": 60,
    "nationalexpress": 60,
    "express": 60,
}


@dataclass(frozen=True)
class ReliableJourney:
    rank: int
    status: str  # recommended, meets-deadline, ok, risky, avoid
    departure: str | None
    arrival: str | None
    p90_arrival: str | None
    p95_arrival: str | None
    legs_summary: str
    transfers: int
    scheduled_min: int
    expected_min: int
    p90_min: int
    p95_min: int
    transfer_confidence_pct: int
    exclusive_track: bool
    meets_deadline: bool | None
    weakest_transfer: str | None
    empirical_legs_used: int
    reasons: tuple[str, ...]

    def to_dict(self) -> dict[str, Any]:
        d = asdict(self)
        d["reasons"] = list(self.reasons)
        return d


@dataclass(frozen=True)
class ReliablePlan:
    observed_at: str
    origin: str
    destination: str
    arrive_by: str | None
    confidence_target: int  # 90 or 95
    headline: str
    journeys: tuple[ReliableJourney, ...]

    def to_dict(self) -> dict[str, Any]:
        return {
            "observed_at": self.observed_at,
            "origin": self.origin,
            "destination": self.destination,
            "arrive_by": self.arrive_by,
            "confidence_target": self.confidence_target,
            "headline": self.headline,
            "journeys": [j.to_dict() for j in self.journeys],
        }


# ---------------------------------------------------------------------------
# Vault-owned Named Places
# ---------------------------------------------------------------------------


def load_vault_places(vault_path: Path | None) -> dict[str, str]:
    """Built-in places, then `places` from commute.CONFIG, then the vault note.

    The note is an optional table (`| Place | Station |`) in `Atlas/Places/Transit.md`.
    """
    private = commute.load_config().get("places", {})
    places = DEFAULT_PLACES | {k.lower(): v for k, v in private.items()}
    if vault_path is None:
        return places
    note = vault_path / PLACES_RELPATH
    if not note.is_file():
        return places
    try:
        lines = note.read_text(encoding="utf-8", errors="ignore").splitlines()
    except OSError:
        return places

    headers: list[str] = []
    for raw in lines:
        line = raw.strip()
        if not line.startswith("|"):
            headers = []
            continue
        cells = [c.strip() for c in line.strip("|").split("|")]
        if not headers:
            headers = [c.lower() for c in cells]
            continue
        if all(set(c) <= {"-", ":", " "} for c in cells):
            continue
        if len(cells) >= 2 and "place" in headers and "station" in headers:
            p_idx = headers.index("place")
            s_idx = headers.index("station")
            if p_idx < len(cells) and s_idx < len(cells):
                key = cells[p_idx].strip("` ").lower()
                val = cells[s_idx].strip("` ")
                if key and val:
                    places[key] = val
    return places


def resolve_place(query: str, vault_path: Path | None = None) -> str:
    places = load_vault_places(vault_path)
    key = query.strip().lower()
    if key in PRIVATE_PLACES and key not in places:
        from rail import RailError

        raise RailError(
            f"no station for {query.strip()!r}. Set places.{key} in {commute.CONFIG}."
        )
    return places.get(key, query.strip())


def resolve_nearest_station(coords: str, client: Any) -> Any:
    """Resolve `LAT,LON` to the nearest station."""
    parts = [p.strip() for p in coords.split(",")]
    if len(parts) != 2:
        raise ValueError(f"Expected LAT,LON coordinates, got {coords!r}")
    return client.nearest_station(float(parts[0]), float(parts[1]))


# ---------------------------------------------------------------------------
# Dual-Pass Search & Empirical Scoring
# ---------------------------------------------------------------------------


def _headway_for_leg(product: str | None) -> int:
    return _HEADWAY_BY_PRODUCT.get((product or "").strip().lower(), 25)


def _lookup_punctuality_p90(db_path: Path | None, line_name: str) -> float | None:
    if db_path is None or not db_path.is_file() or not line_name:
        return None
    from rail import query_punctuality

    try:
        stats = query_punctuality(db_path, train=line_name)
    except Exception:
        return None
    if stats.sample_count >= 5 and stats.p90_delay_min is not None:
        return max(0.0, float(stats.p90_delay_min))
    return None


def _parse_deadline(
    arrive_by: str | None, reference_dep: dt.datetime | None
) -> dt.datetime | None:
    if not arrive_by:
        return None
    text = arrive_by.strip()
    parsed = commute._parse_iso(text)
    if parsed is not None:
        if parsed.tzinfo is None and reference_dep and reference_dep.tzinfo:
            return parsed.replace(tzinfo=reference_dep.tzinfo)
        return parsed
    # Accept HH:MM on the same day as reference_dep (or today)
    if ":" in text and len(text) <= 5:
        try:
            hh, mm = (int(x) for x in text.split(":", 1))
            base = reference_dep or dt.datetime.now().astimezone()
            return base.replace(hour=hh, minute=mm, second=0, microsecond=0)
        except ValueError:
            return None
    return None


def score_reliable_journey(
    journey: Any,
    *,
    punctuality_db: Path | None = None,
    road_congestion: float = 1.0,
    arrive_by: str | None = None,
    confidence_target: int = 90,
) -> ReliableJourney:
    legs = list(journey.legs)
    transit_legs = [leg for leg in legs if not leg.walking]
    cancelled = any(leg.cancelled for leg in transit_legs)
    all_exclusive = all(
        commute.is_exclusive_track_leg(leg.product, leg.line_name, leg.walking)
        for leg in legs
    )

    scheduled_min = journey.duration_min or 0
    road_extra = 0.0
    p90_buffer = 0.0
    empirical_used = 0
    reasons: list[str] = []

    if cancelled:
        reasons.append("Cancelled leg")

    for leg in transit_legs:
        exclusive = commute.is_exclusive_track_leg(
            leg.product, leg.line_name, leg.walking
        )
        dep_dt = commute._parse_iso(leg.departure)
        arr_dt = commute._parse_iso(leg.arrival)
        leg_min = (
            max(5.0, (arr_dt - dep_dt).total_seconds() / 60.0)
            if (dep_dt and arr_dt)
            else 15.0
        )

        emp_p90 = _lookup_punctuality_p90(punctuality_db, leg.line_name)
        if emp_p90 is not None:
            empirical_used += 1
            p90_buffer += emp_p90
            if emp_p90 >= 12.0:
                reasons.append(f"{leg.line_name} empirical P90 +{int(round(emp_p90))}m")
        elif not exclusive:
            if road_congestion > 1.0:
                road_extra += leg_min * (road_congestion - 1.0)
            p90_buffer += 9.0 * max(1.0, road_congestion)
        else:
            prod = (leg.product or "").lower()
            if prod in ("suburban", "subway", "tram"):
                p90_buffer += 2.5
            elif prod in ("national", "nationalexpress", "express"):
                p90_buffer += 11.0
            else:
                p90_buffer += 7.0

    if not all_exclusive:
        reasons.append(f"Road-exposed bus/SEV leg (congestion ×{road_congestion:.1f})")

    transfer_prob = 1.0
    missed_penalty = 0.0
    weakest_label: str | None = None
    weakest_prob = 1.0

    for idx in range(len(transit_legs) - 1):
        prev_leg = transit_legs[idx]
        next_leg = transit_legs[idx + 1]
        prev_arr = commute._parse_iso(prev_leg.arrival)
        next_dep = commute._parse_iso(next_leg.departure)
        if prev_arr and next_dep:
            gap = (next_dep - prev_arr).total_seconds() / 60.0
            prev_delay_risk = (
                0.0
                if commute.is_exclusive_track_leg(prev_leg.product, prev_leg.line_name)
                else (road_extra * 0.5)
            )
            eff_buf = gap - 3.0 - prev_delay_risk
            p_catch = commute._transfer_catch_prob(eff_buf)
            transfer_prob *= p_catch
            if p_catch < weakest_prob:
                weakest_prob = p_catch
                weakest_label = f"{prev_leg.destination} ({int(round(gap))}m gap, {int(round(p_catch * 100))}%)"
            if p_catch < 0.75:
                headway = _headway_for_leg(next_leg.product)
                missed_penalty += (1.0 - p_catch) * float(headway)
                reasons.append(
                    f"Fragile transfer at {prev_leg.destination} ({int(round(gap))}m → {headway}m headway)"
                )

    if cancelled:
        transfer_prob = 0.0

    expected_min = int(round(scheduled_min + road_extra))
    p90_min = int(round(expected_min + p90_buffer + missed_penalty))
    p95_min = int(round(expected_min + p90_buffer * 1.35 + missed_penalty * 1.3))
    conf_pct = int(round(transfer_prob * 100))

    dep_dt = commute._parse_iso(journey.departure)
    p90_arr_dt = dep_dt + dt.timedelta(minutes=p90_min) if dep_dt else None
    p95_arr_dt = dep_dt + dt.timedelta(minutes=p95_min) if dep_dt else None

    deadline_dt = _parse_deadline(arrive_by, dep_dt)
    meets_deadline: bool | None = None
    if deadline_dt is not None:
        target_arr = p95_arr_dt if confidence_target >= 95 else p90_arr_dt
        meets_deadline = (
            (not cancelled) and (target_arr is not None) and (target_arr <= deadline_dt)
        )

    if cancelled:
        status = "avoid"
    elif meets_deadline is True:
        status = "meets-deadline"
    elif meets_deadline is False:
        status = "risky"
    elif conf_pct < 60:
        status = "risky"
    else:
        status = "ok"

    if all_exclusive and not reasons:
        reasons.append("Dedicated rail right-of-way")

    legs_summary = (
        " → ".join(leg.line_name for leg in transit_legs if leg.line_name) or "Direct"
    )
    return ReliableJourney(
        rank=0,
        status=status,
        departure=journey.departure,
        arrival=journey.arrival,
        p90_arrival=p90_arr_dt.isoformat(timespec="minutes") if p90_arr_dt else None,
        p95_arrival=p95_arr_dt.isoformat(timespec="minutes") if p95_arr_dt else None,
        legs_summary=legs_summary,
        transfers=max(0, len(transit_legs) - 1),
        scheduled_min=scheduled_min,
        expected_min=expected_min,
        p90_min=p90_min,
        p95_min=p95_min,
        transfer_confidence_pct=conf_pct,
        exclusive_track=all_exclusive,
        meets_deadline=meets_deadline,
        weakest_transfer=weakest_label,
        empirical_legs_used=empirical_used,
        reasons=tuple(reasons),
    )


def search_reliable_routes(
    client: Any,
    origin_query: str,
    dest_query: str,
    *,
    when: str | None = None,
    arrive_by: str | None = None,
    confidence_target: int = 90,
    vault_path: Path | None = None,
    punctuality_db: Path | None = None,
    road_congestion: float = 1.0,
) -> ReliablePlan:
    from rail import RailError

    origin_text = resolve_place(origin_query, vault_path)
    dest_text = resolve_place(dest_query, vault_path)
    origin = client.resolve_station(origin_text)
    dest = client.resolve_station(dest_text)

    # The first search takes every mode. The second leaves out buses, so that rail detours always surface.
    deadline = _parse_deadline(arrive_by, None)
    search = {
        "when": when,
        "arrive_by": deadline.isoformat() if deadline and not when else None,
        "results": 6,
    }
    journeys = list(client.search_journeys(origin, dest, **search))
    try:
        journeys.extend(client.search_journeys(origin, dest, rail_only=True, **search))
    except RailError:
        pass

    # Deduplicate by (departure, arrival, transit line sequence)
    seen: set[tuple[str | None, str | None, str]] = set()
    unique: list[Any] = []
    for j in journeys:
        sig = (
            j.departure,
            j.arrival,
            "→".join(leg.line_name for leg in j.legs if not leg.walking),
        )
        if sig not in seen:
            seen.add(sig)
            unique.append(j)

    scored = [
        score_reliable_journey(
            j,
            punctuality_db=punctuality_db,
            road_congestion=road_congestion,
            arrive_by=arrive_by,
            confidence_target=confidence_target,
        )
        for j in unique
    ]

    if arrive_by:
        # Prefer journeys that meet the confidence deadline, then latest departure (least waiting), then lowest P90.
        scored.sort(
            key=lambda r: (
                0 if r.meets_deadline else 1,
                -(
                    commute._parse_iso(r.departure).timestamp()
                    if commute._parse_iso(r.departure)
                    else 0
                )
                if r.meets_deadline
                else r.p90_min,
                r.p90_min,
            )
        )
    else:
        scored.sort(
            key=lambda r: (
                1 if r.status == "avoid" else 0,
                r.p90_min,
                -r.transfer_confidence_pct,
            )
        )

    ranked: list[ReliableJourney] = []
    for idx, item in enumerate(scored, 1):
        new_status = (
            "recommended"
            if (
                idx == 1 and item.status != "avoid" and item.meets_deadline is not False
            )
            else item.status
        )
        ranked.append(
            ReliableJourney(
                rank=idx,
                status=new_status,
                departure=item.departure,
                arrival=item.arrival,
                p90_arrival=item.p90_arrival,
                p95_arrival=item.p95_arrival,
                legs_summary=item.legs_summary,
                transfers=item.transfers,
                scheduled_min=item.scheduled_min,
                expected_min=item.expected_min,
                p90_min=item.p90_min,
                p95_min=item.p95_min,
                transfer_confidence_pct=item.transfer_confidence_pct,
                exclusive_track=item.exclusive_track,
                meets_deadline=item.meets_deadline,
                weakest_transfer=item.weakest_transfer,
                empirical_legs_used=item.empirical_legs_used,
                reasons=item.reasons,
            )
        )

    if ranked and ranked[0].status == "recommended":
        top = ranked[0]
        arr_tag = (
            top.p95_arrival if confidence_target >= 95 else top.p90_arrival
        ) or ""
        arr_hhmm = arr_tag[11:16] if len(arr_tag) >= 16 else ""
        dep_hhmm = (
            top.departure[11:16] if top.departure and len(top.departure) >= 16 else ""
        )
        headline = (
            f"Take {dep_hhmm} ({top.legs_summary}) — {top.p90_min}m P90"
            + (f", P{confidence_target} arr {arr_hhmm}" if arr_hhmm else "")
            + f" ({top.transfer_confidence_pct}% conf)"
        )
    elif arrive_by:
        headline = f"No departure meets {arrive_by} at P{confidence_target} confidence — leave earlier"
    else:
        headline = "No reliable journeys found"

    return ReliablePlan(
        observed_at=dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        origin=origin.name,
        destination=dest.name,
        arrive_by=arrive_by,
        confidence_target=confidence_target,
        headline=headline,
        journeys=tuple(ranked),
    )


def format_reliable_text(plan: ReliablePlan) -> str:
    lines = [
        f"Reliable Route: {plan.origin} → {plan.destination}"
        + (
            f" (arrive by {plan.arrive_by} @ P{plan.confidence_target})"
            if plan.arrive_by
            else ""
        ),
        f"Verdict: {plan.headline}",
        "",
    ]
    for j in plan.journeys[:8]:
        dep = j.departure[11:16] if j.departure and len(j.departure) >= 16 else "--:--"
        arr = j.arrival[11:16] if j.arrival and len(j.arrival) >= 16 else "--:--"
        p90_arr = (
            j.p90_arrival[11:16]
            if j.p90_arrival and len(j.p90_arrival) >= 16
            else "--:--"
        )
        track = "rail-only" if j.exclusive_track else "bus/road"
        lines.append(
            f"  #{j.rank} [{j.status.upper():11}] {dep}→{arr} ({j.legs_summary}) · "
            f"{j.scheduled_min}m sched / {j.p90_min}m P90 (arr ~{p90_arr}) · "
            f"{j.transfer_confidence_pct}% conf [{track}]"
        )
        if j.weakest_transfer:
            lines.append(f"       weakest transfer: {j.weakest_transfer}")
        for reason in j.reasons:
            lines.append(f"       · {reason}")
    return "\n".join(lines)


def evaluate_bailout(
    remaining_gap_min: float,
    current_delay_min: float,
    fallback_plan: ReliablePlan | None = None,
) -> dict[str, Any]:
    """Decide whether to hold the planned transfer or bail out onto a rail-only fallback."""
    eff_buf = remaining_gap_min - current_delay_min - 3.0
    catch_pct = int(round(commute._transfer_catch_prob(eff_buf) * 100))
    should_bail = catch_pct < 50
    rec = (
        fallback_plan.journeys[0]
        if (fallback_plan and fallback_plan.journeys)
        else None
    )
    action = (
        f"BAIL OUT (transfer catch {catch_pct}%) → {rec.legs_summary} ({rec.p90_min}m P90)"
        if (should_bail and rec)
        else (
            f"BAIL OUT (transfer catch {catch_pct}%) — seek rail-only fallback"
            if should_bail
            else f"HOLD transfer ({catch_pct}% catch probability)"
        )
    )
    return {
        "should_bail": should_bail,
        "catch_probability_pct": catch_pct,
        "effective_buffer_min": round(eff_buf, 1),
        "action": action,
        "fallback": rec.to_dict() if rec else None,
    }


# ---------------------------------------------------------------------------
# Nationwide Autobahn Region Lookup & Personal Door-to-Door Calibration
# ---------------------------------------------------------------------------

_METRO_AUTOBAHNEN: tuple[
    tuple[str, float, float, float, float, tuple[str, ...]], ...
] = (
    ("Köln/Bonn", 50.65, 51.05, 6.80, 7.30, ("A565", "A59", "A555", "A4")),
    ("Düsseldorf", 51.10, 51.35, 6.65, 7.00, ("A46", "A52", "A3")),
    ("Ruhrgebiet", 51.35, 51.60, 6.75, 7.60, ("A40", "A42", "A2")),
    ("Frankfurt/Rhein-Main", 49.95, 50.25, 8.40, 8.90, ("A5", "A3", "A66")),
    ("München", 48.00, 48.30, 11.35, 11.80, ("A9", "A99", "A8")),
    ("Hamburg", 53.40, 53.70, 9.75, 10.25, ("A1", "A7")),
    ("Berlin", 52.35, 52.68, 13.10, 13.70, ("A100", "A115", "A10")),
    ("Stuttgart", 48.65, 48.90, 8.95, 9.35, ("A8", "A81")),
)


def nearby_autobahnen(lat: float, lon: float) -> tuple[str, ...]:
    """Return major Autobahn IDs for the German metro bounding box containing (lat, lon)."""
    for _name, lat_min, lat_max, lon_min, lon_max, roads in _METRO_AUTOBAHNEN:
        if lat_min <= lat <= lat_max and lon_min <= lon <= lon_max:
            return roads
    return ()


def check_regional_road_factor(
    lat: float,
    lon: float,
    http_get_json: Callable[[str], Any],
    *,
    now: dt.datetime | None = None,
) -> tuple[float, list[str]]:
    """Query Autobahn GmbH closures for the region around (lat, lon), returning (factor, headlines)."""
    roads = nearby_autobahnen(lat, lon)
    if not roads:
        return (1.25 if commute.is_rush_hour(now or dt.datetime.now()) else 1.0), []
    watch = commute.load_road_watch()
    max_factor = 1.0
    notes: list[str] = []
    for hw in roads[:2]:
        st = commute.fetch_road_status(http_get_json, now=now, highway=hw, watch=watch)
        if st.congestion_factor > max_factor:
            max_factor = st.congestion_factor
        if st.closure_count > 0:
            notes.append(f"{hw}: {st.closure_count} active closure(s)")
    return max_factor, notes


def record_personal_trip(
    db_path: Path,
    *,
    origin: str,
    destination: str,
    planned_min: int,
    actual_min: int,
    missed_transfer: bool = False,
) -> dict[str, Any]:
    """Record actual door-to-door trip duration to calibrate personal P90/P95 estimates."""
    import sqlite3

    db_path.parent.mkdir(parents=True, exist_ok=True)
    now_iso = dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")
    delta_min = actual_min - planned_min
    with sqlite3.connect(db_path) as conn:
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS personal_trips (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                recorded_at TEXT NOT NULL,
                origin TEXT NOT NULL,
                destination TEXT NOT NULL,
                planned_min INTEGER NOT NULL,
                actual_min INTEGER NOT NULL,
                delta_min INTEGER NOT NULL,
                missed_transfer INTEGER NOT NULL
            )
            """
        )
        conn.execute(
            """
            INSERT INTO personal_trips (recorded_at, origin, destination, planned_min, actual_min, delta_min, missed_transfer)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            (
                now_iso,
                origin,
                destination,
                planned_min,
                actual_min,
                delta_min,
                1 if missed_transfer else 0,
            ),
        )
        conn.commit()
    return {
        "recorded_at": now_iso,
        "origin": origin,
        "destination": destination,
        "planned_min": planned_min,
        "actual_min": actual_min,
        "delta_min": delta_min,
        "missed_transfer": missed_transfer,
    }


def personal_calibration_bias(db_path: Path) -> float | None:
    """Return personal empirical P90 door-to-door overrun (minutes) if >= 5 personal trips exist."""
    import sqlite3

    if not db_path.is_file():
        return None
    try:
        with sqlite3.connect(db_path) as conn:
            rows = conn.execute(
                "SELECT delta_min FROM personal_trips ORDER BY recorded_at DESC LIMIT 100"
            ).fetchall()
    except sqlite3.Error:
        return None
    if len(rows) < 5:
        return None
    overruns = [float(max(0, r[0])) for r in rows]
    return round(commute._percentile(overruns, 0.90), 1)
