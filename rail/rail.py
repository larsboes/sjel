#!/usr/bin/env python3
"""Standalone German Rail search, empirical punctuality, and Sparpreis watch CLI.

Zero-daemon, pure Python 3 standard library (optional duckdb for Parquet ingest).
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import http.client
import json
import math
import os
import re
import sqlite3
import statistics
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from contextlib import ExitStack
from dataclasses import asdict, dataclass, replace
from pathlib import Path
from typing import Any, Callable
from zoneinfo import ZoneInfo

from connection_risk import (
    BOARDING_MINUTES,
    BOOSTED_HISTORY_PATH,
    HISTORY_PATH,
    Lookup,
    StopEvent,
    TransferRisk,
    estimate_transfer,
    lookup,
    station_number,
    train_identity,
)

DEFAULT_STATE_DIR = Path.home() / ".local" / "state" / "sjel" / "rail"
TRIPS_SUBDIR = Path("Atlas") / "Events" / "Trips"
TRIPS_MOVED = (
    "Trips live in the Sjel web app now, so rail writes no trip note. Make or change the trip on its page /trips. "
    "`rail trip import` without --trip and --write still shows the legs of a ticket."
)
DEFAULT_PUNCTUALITY_THRESHOLD_MIN = 6.0
NON_RAIL_MODES = frozenset(
    {"bus", "ferry", "watercraft", "taxi", "aircraft", "plane", "oncall"}
)
HTTP_TIMEOUT_SECONDS = 20
# With a deadline, the recommended train arrives at least this long before it when one does.
MIN_MARGIN_MINUTES = 30
# Operators whose trains are not on a DB ticket, by the start of the operator name in the timetable.
# bahn.de sells FlixTrain, but gives a separate ticket for each part of a journey (rail/README.md#tickets).
OWN_TICKETS = {"flixtrain": "FlixTrain"}
USER_AGENT = "rail-client/1.0"


class RailError(RuntimeError):
    """User-facing CLI error."""


class StationNotFound(RailError):
    """The provider answered, but knows no such station."""


# ---------------------------------------------------------------------------
# Paths & Environment
# ---------------------------------------------------------------------------


def resolve_state_dir(override: str | Path | None = None) -> Path:
    if override is not None:
        return Path(override).expanduser()
    env_dir = os.environ.get("SJEL_RAIL_STATE_DIR")
    if env_dir:
        return Path(env_dir).expanduser()
    return DEFAULT_STATE_DIR


def resolve_punctuality_db(override: str | Path | None = None) -> Path:
    if override is not None:
        return Path(override).expanduser()
    return resolve_state_dir() / "punctuality.sqlite"


def resolve_sparpreis_state(override: str | Path | None = None) -> Path:
    if override is not None:
        return Path(override).expanduser()
    return resolve_state_dir() / "sparpreis-state.json"


def app_trips() -> list[dict[str, Any]]:
    """Read only the trip index. A transport entry is not necessarily a train."""
    try:
        address = (Path.home() / ".config/sjel/web-url").read_text().strip()
        url = urllib.parse.urlsplit(address)
        local = url.scheme == "http" and url.hostname in ("localhost", "127.0.0.1")
        if (
            not url.hostname
            or url.username is not None
            or not (url.scheme == "https" or local)
        ):
            raise RailError("Set the HTTPS address in ~/.config/sjel/web-url.")
        endpoint = f"{url.scheme}://{url.netloc}/api/trips"
        with urllib.request.urlopen(endpoint, timeout=HTTP_TIMEOUT_SECONDS) as response:
            trips = json.load(response)["trips"]
        if not isinstance(trips, list) or not all(
            isinstance(t, dict)
            and isinstance(t.get("id"), str)
            and isinstance(t.get("title"), str)
            for t in trips
        ):
            raise RailError("Unexpected trip index. Check the Sjel release.")
        return trips
    except (OSError, ValueError, KeyError, TypeError, http.client.HTTPException):
        raise RailError(
            "Cannot read the Sjel trip index. Check ~/.config/sjel/web-url and the connection."
        ) from None


def resolve_journey_base_url(override: str | None = None) -> str | None:
    for candidate in (override, os.environ.get("SJEL_RAIL_JOURNEY_URL")):
        if candidate and candidate.strip():
            return candidate.strip()
    return None


# ---------------------------------------------------------------------------
# Time & Formatting Helpers
# ---------------------------------------------------------------------------


def parse_iso_datetime(value: str | None) -> dt.datetime | None:
    if not value:
        return None
    text = value.strip()
    if not text:
        return None
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        return dt.datetime.fromisoformat(text)
    except ValueError:
        return None


def format_hhmm(value: str | None) -> str:
    parsed = parse_iso_datetime(value)
    if parsed is None:
        return "--:--"
    return parsed.strftime("%H:%M")


def format_duration(minutes: int | float | None) -> str:
    if minutes is None:
        return "-"
    total = max(0, int(round(minutes)))
    hours, mins = divmod(total, 60)
    if hours:
        return f"{hours}h {mins:02d}m"
    return f"{mins}m"


def format_eur(amount: float | None) -> str:
    if amount is None:
        return "-"
    return f"{amount:.2f} EUR"


def _format_eur_ceiling(amount: float) -> str:
    if amount.is_integer():
        return f"€{int(amount)}"
    return f"€{amount:.2f}"


def evaluate_budget_status(
    price_eur: float | None, max_eur: float | None
) -> str | None:
    if max_eur is None:
        return None
    if price_eur is None:
        return "unpriced"
    return "within_budget" if price_eur <= max_eur else "over_budget"


def format_budget_status(
    budget_status: str | None, max_eur: float | None
) -> str | None:
    if budget_status is None:
        return None
    ceiling = _format_eur_ceiling(max_eur) if max_eur is not None else None
    if budget_status == "within_budget":
        return f"within budget <= {ceiling}" if ceiling else "within budget"
    if budget_status == "over_budget":
        return f"over budget > {ceiling}" if ceiling else "over budget"
    if budget_status == "unpriced":
        return (
            f"unpriced — budget <= {ceiling} not verified"
            if ceiling
            else "unpriced — budget not verified"
        )
    return budget_status


def normalize_space(text: str) -> str:
    return " ".join(text.strip().split())


def parse_price_eur(raw: str) -> float | None:
    text = raw.strip()
    if not text:
        return None
    cleaned = re.sub(r"(?i)\b(?:eur|euro)\b", "", text)
    cleaned = cleaned.replace("€", "").strip()
    if "," in cleaned and "." not in cleaned:
        cleaned = cleaned.replace(",", ".")
    elif "," in cleaned and "." in cleaned:
        if cleaned.rfind(",") > cleaned.rfind("."):
            cleaned = cleaned.replace(".", "").replace(",", ".")
        else:
            cleaned = cleaned.replace(",", "")
    try:
        value = float(cleaned)
    except ValueError as exc:
        raise RailError(f"Invalid EUR amount: {raw!r}") from exc
    if value < 0:
        raise RailError(f"Negative EUR amount is not allowed: {raw!r}")
    return round(value, 2)


# ---------------------------------------------------------------------------
# HAFAS Client & Offline Fixture Support
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class Station:
    id: str
    name: str


@dataclass(frozen=True)
class JourneyLeg:
    origin: str
    destination: str
    departure: str | None
    arrival: str | None
    line_name: str
    product: str | None
    walking: bool
    cancelled: bool
    departure_delay_min: int | None
    arrival_delay_min: int | None
    origin_eva: int | None = None
    destination_eva: int | None = None
    planned_departure: str | None = None
    planned_arrival: str | None = None
    train_type: str = ""
    train_number: str = ""
    trip_id: str | None = None
    station_transfer_placeholder: bool = False
    origin_ref: str | None = None
    destination_ref: str | None = None
    operator: str | None = None

    @property
    def ticket_issuer(self) -> str:
        operator = (self.operator or "").casefold()
        for start, issuer in OWN_TICKETS.items():
            if operator.startswith(start):
                return issuer
        return "DB"


@dataclass(frozen=True)
class Journey:
    origin: str
    destination: str
    departure: str | None
    arrival: str | None
    duration_min: int | None
    transfers: int
    price_eur: float | None
    currency: str | None
    legs: tuple[JourneyLeg, ...]
    transfer_risks: tuple[TransferRisk, ...] | None = None
    booking_url: str | None = None
    fare_name: str | None = None
    arrival_margin_minutes: int | None = None
    budget_status: str | None = None

    @property
    def lines_summary(self) -> str:
        names = [
            leg.line_name for leg in self.legs if not leg.walking and leg.line_name
        ]
        return " -> ".join(names) if names else "-"

    @property
    def cancelled(self) -> bool:
        return any(leg.cancelled for leg in self.legs)

    @property
    def ticket_issuers(self) -> list[str]:
        """More than one means separate tickets, so no protection for a missed change between them."""
        return list(
            dict.fromkeys(leg.ticket_issuer for leg in self.legs if not leg.walking)
        )

    def to_dict(self) -> dict[str, Any]:
        data = {
            "origin": self.origin,
            "destination": self.destination,
            "departure": self.departure,
            "arrival": self.arrival,
            "duration_min": self.duration_min,
            "transfers": self.transfers,
            "price_eur": self.price_eur,
            "currency": self.currency,
            "lines": self.lines_summary,
            "ticket_issuers": self.ticket_issuers,
            "legs": [asdict(leg) for leg in self.legs],
        }
        if self.booking_url is not None:
            data["booking_url"] = self.booking_url
        if self.fare_name is not None:
            data["fare_name"] = self.fare_name
        if self.arrival_margin_minutes is not None:
            data["arrival_margin_minutes"] = self.arrival_margin_minutes
        if self.budget_status is not None:
            data["budget_status"] = self.budget_status
        if self.transfer_risks is not None:
            data["transfer_risks"] = [asdict(risk) for risk in self.transfer_risks]
        return data


def default_http_get_json(
    url: str, timeout: int = HTTP_TIMEOUT_SECONDS, *, data=None
) -> Any:
    headers = {"Accept": "application/json", "User-Agent": USER_AGENT}
    body = None
    if data is not None:
        headers["Content-Type"] = "application/json"
        body = json.dumps(data).encode("utf-8")
    request = urllib.request.Request(url, data=body, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            raw = response.read().decode("utf-8")
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")[:300]
        raise RailError(f"HTTP {exc.code} from {url}: {body}") from exc
    except (OSError, http.client.HTTPException, UnicodeDecodeError) as exc:
        reason = getattr(exc, "reason", None) or exc
        raise RailError(f"Network error querying {url}: {reason}") from exc
    try:
        return json.loads(raw)
    except json.JSONDecodeError as exc:
        raise RailError(f"Invalid JSON from {url}: {exc}") from exc


def parse_hafas_journeys(payload: dict[str, Any]) -> list[Journey]:
    raw_journeys = payload.get("journeys")
    if not isinstance(raw_journeys, list):
        return []
    parsed: list[Journey] = []
    for item in raw_journeys:
        if not isinstance(item, dict):
            continue
        raw_legs = item.get("legs") or []
        legs: list[JourneyLeg] = []
        for raw_leg in raw_legs:
            if not isinstance(raw_leg, dict):
                continue
            origin = raw_leg.get("origin") or {}
            destination = raw_leg.get("destination") or {}
            origin_name = str(origin.get("name") or "")
            dest_name = str(destination.get("name") or "")
            dep = raw_leg.get("departure") or raw_leg.get("plannedDeparture")
            arr = raw_leg.get("arrival") or raw_leg.get("plannedArrival")
            line = raw_leg.get("line") or {}
            walking = bool(raw_leg.get("walking", False))
            line_name = (
                "Walk"
                if walking
                else str(line.get("name") or line.get("productName") or "")
            )
            product = line.get("product")
            operator = line.get("operator")
            if isinstance(operator, dict):
                operator = operator.get("name")
            dep_delay = raw_leg.get("departureDelay")
            arr_delay = raw_leg.get("arrivalDelay")
            origin_eva = station_number(origin.get("id"))
            destination_eva = station_number(destination.get("id"))
            product_name = str(line.get("productName") or "")
            if walking or NON_RAIL_MODES.intersection(
                str(value).strip().lower()
                for value in (product, line.get("mode"), product_name)
            ):
                kind, number = "", ""
            else:
                kind, number = train_identity(
                    product_name, line_name, str(line.get("fahrtNr") or "")
                )
            legs.append(
                JourneyLeg(
                    origin=origin_name,
                    destination=dest_name,
                    departure=dep,
                    arrival=arr,
                    line_name=line_name,
                    product=str(product) if product is not None else None,
                    walking=walking,
                    cancelled=bool(raw_leg.get("cancelled", False)),
                    departure_delay_min=(
                        int(round(dep_delay / 60))
                        if isinstance(dep_delay, (int, float))
                        else None
                    ),
                    arrival_delay_min=(
                        int(round(arr_delay / 60))
                        if isinstance(arr_delay, (int, float))
                        else None
                    ),
                    origin_eva=origin_eva,
                    destination_eva=destination_eva,
                    planned_departure=raw_leg.get("plannedDeparture"),
                    planned_arrival=raw_leg.get("plannedArrival"),
                    train_type=kind,
                    train_number=number,
                    trip_id=raw_leg.get("tripId"),
                    origin_ref=str(origin.get("providerId") or origin.get("id") or "")
                    or None,
                    destination_ref=str(
                        destination.get("providerId") or destination.get("id") or ""
                    )
                    or None,
                    operator=operator if isinstance(operator, str) else None,
                    station_transfer_placeholder=bool(
                        walking
                        and raw_leg.get("transfer")
                        and (raw_leg.get("plannedDeparture") or dep) is not None
                        and (raw_leg.get("plannedDeparture") or dep)
                        == (raw_leg.get("plannedArrival") or arr)
                        and origin_eva is not None
                        and origin_eva == destination_eva
                    ),
                )
            )
        if not legs:
            continue
        dep_iso = legs[0].departure
        arr_iso = legs[-1].arrival
        dep_dt = parse_iso_datetime(dep_iso)
        arr_dt = parse_iso_datetime(arr_iso)
        duration_min = (
            int(round((arr_dt - dep_dt).total_seconds() / 60))
            if dep_dt is not None and arr_dt is not None
            else None
        )
        transit_legs = [leg for leg in legs if not leg.walking]
        transfers = max(0, len(transit_legs) - 1)
        price_obj = item.get("price")
        price_eur: float | None = None
        currency: str | None = None
        if isinstance(price_obj, dict) and price_obj.get("amount") is not None:
            try:
                amount = float(price_obj["amount"])
            except (TypeError, ValueError):
                amount = None
            currency = str(price_obj.get("currency") or "EUR")
            if (
                amount is not None
                and math.isfinite(amount)
                and amount >= 0
                and currency.upper() == "EUR"
            ):
                price_eur = round(amount, 2)
        parsed.append(
            Journey(
                origin=legs[0].origin,
                destination=legs[-1].destination,
                departure=dep_iso,
                arrival=arr_iso,
                duration_min=duration_min,
                transfers=transfers,
                price_eur=price_eur,
                currency=currency,
                legs=tuple(legs),
                booking_url=item.get("bookingUrl"),
                fare_name=price_obj.get("fareName")
                if isinstance(price_obj, dict)
                else None,
            )
        )
    return parsed


class HafasClient:
    """Thin client for a HAFAS REST provider (or a local JSON fixture)."""

    def __init__(
        self,
        base_url: str = "",
        http_get_json: Callable[[str], Any] = default_http_get_json,
        fixture: dict[str, Any] | None = None,
    ) -> None:
        self.base_url = base_url.rstrip("/")
        self._http_get_json = http_get_json
        self._fixture = fixture
        self._station_cache: dict[str, Station] = {}

    @classmethod
    def from_fixture_path(cls, path: str | Path) -> "HafasClient":
        fixture_path = Path(path).expanduser()
        if not fixture_path.is_file():
            raise RailError(f"Fixture file not found: {fixture_path}")
        try:
            data = json.loads(fixture_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            raise RailError(f"Invalid fixture JSON in {fixture_path}: {exc}") from exc
        if not isinstance(data, dict):
            raise RailError(f"Fixture JSON must be an object: {fixture_path}")
        return cls(fixture=data)

    def resolve_station(self, query: str) -> Station:
        cleaned = normalize_space(query)
        if not cleaned:
            raise RailError("Station query cannot be empty.")
        cache_key = cleaned.lower()
        if cache_key in self._station_cache:
            return self._station_cache[cache_key]
        if cleaned.isdigit():
            station = Station(id=cleaned, name=cleaned)
            self._station_cache[cache_key] = station
            return station

        if self._fixture is not None:
            station = self._resolve_station_from_fixture(cleaned)
            self._station_cache[cache_key] = station
            return station

        params = urllib.parse.urlencode(
            {
                "query": cleaned,
                "results": "5",
                "stops": "true",
                "addresses": "false",
                "poi": "false",
            }
        )
        url = f"{self.base_url}/locations?{params}"
        payload = self._http_get_json(url)
        if not isinstance(payload, list):
            raise RailError(f"Unexpected station lookup response for {cleaned!r}")
        for entry in payload:
            if not isinstance(entry, dict):
                continue
            if entry.get("type") in ("stop", "station") and entry.get("id"):
                station = Station(
                    id=str(entry["id"]), name=str(entry.get("name") or cleaned)
                )
                self._station_cache[cache_key] = station
                return station
        raise RailError(f"No Deutsche Bahn station found for {cleaned!r}")

    def _resolve_station_from_fixture(self, query: str) -> Station:
        assert self._fixture is not None
        locations = self._fixture.get("locations")
        if isinstance(locations, dict):
            for key, value in locations.items():
                if normalize_space(key).lower() == query.lower():
                    if isinstance(value, dict) and value.get("id"):
                        return Station(
                            id=str(value["id"]), name=str(value.get("name") or key)
                        )
                    if isinstance(value, str):
                        return Station(id=value, name=key)
        # Fallback for single-route fixtures that omit locations map
        return Station(id=query, name=query)

    def nearest_station(self, latitude: float, longitude: float) -> Station:
        query = urllib.parse.urlencode(
            {"latitude": latitude, "longitude": longitude, "results": 1}
        )
        data = self._http_get_json(f"{self.base_url}/locations/nearby?{query}")
        if isinstance(data, list) and data and data[0].get("id"):
            return Station(str(data[0]["id"]), str(data[0].get("name") or ""))
        raise RailError(f"No station found near {latitude},{longitude}")

    def departures(self, station: Station, results: int = 30) -> Any:
        query = urllib.parse.urlencode({"duration": 60, "results": results})
        stop = urllib.parse.quote(station.id)
        return self._http_get_json(f"{self.base_url}/stops/{stop}/departures?{query}")

    def search_journeys(
        self,
        origin: Station,
        destination: Station,
        *,
        when: str | None = None,
        arrive_by: str | None = None,
        direct: bool = False,
        results: int = 5,
        via: Station | None = None,
        rail_only: bool = False,
    ) -> list[Journey]:
        if self._fixture is not None:
            return self._search_journeys_from_fixture(
                origin, destination, when=when, direct=direct, results=results
            )

        params_dict: dict[str, str] = {
            "from": origin.id,
            "to": destination.id,
            "results": str(max(1, results)),
            "tickets": "true",
        }
        if when:
            params_dict["departure"] = when
        if arrive_by:
            params_dict["arrival"] = arrive_by
        if direct:
            params_dict["transfers"] = "0"
        if via:
            params_dict["via"] = via.id
        if rail_only:
            params_dict["bus"] = "false"
        url = f"{self.base_url}/journeys?{urllib.parse.urlencode(params_dict)}"
        payload = self._http_get_json(url)
        if not isinstance(payload, dict):
            raise RailError("Unexpected journey search response.")
        journeys = parse_hafas_journeys(payload)
        if direct:
            journeys = [j for j in journeys if j.transfers == 0]
        return journeys[:results]

    def _search_journeys_from_fixture(
        self,
        origin: Station,
        destination: Station,
        *,
        when: str | None = None,
        direct: bool = False,
        results: int = 5,
    ) -> list[Journey]:
        assert self._fixture is not None
        routes = self._fixture.get("routes")
        payload: dict[str, Any] | None = None
        if isinstance(routes, dict):
            candidate_keys = [
                f"{origin.name}->{destination.name}",
                f"{origin.id}->{destination.id}",
                f"{origin.name} -> {destination.name}",
                f"{origin.id} -> {destination.id}",
            ]
            if when:
                date_part = when[:10]
                candidate_keys = [
                    f"{origin.name}->{destination.name}@{date_part}",
                    f"{origin.id}->{destination.id}@{date_part}",
                    f"{origin.name} -> {destination.name} | {date_part}",
                ] + candidate_keys
            lower_map = {k.lower(): v for k, v in routes.items()}
            for key in candidate_keys:
                if key.lower() in lower_map:
                    candidate = lower_map[key.lower()]
                    if isinstance(candidate, dict):
                        payload = candidate
                        break
        elif "journeys" in self._fixture:
            payload = self._fixture

        if payload is None:
            return []
        journeys = parse_hafas_journeys(payload)
        if direct:
            journeys = [j for j in journeys if j.transfers == 0]
        return journeys[:results]


def same_train(incoming: JourneyLeg, outgoing: JourneyLeg) -> bool:
    return bool(
        not incoming.walking
        and not outgoing.walking
        and incoming.trip_id
        and incoming.trip_id == outgoing.trip_id
        and any(
            arrival is not None and arrival == departure
            for arrival, departure in (
                (incoming.destination_eva, outgoing.origin_eva),
                (incoming.destination_ref, outgoing.origin_ref),
            )
        )
    )


def _pick_best_journey(journeys: list[Journey]) -> Journey | None:
    if not journeys:
        return None
    return min(
        journeys,
        key=lambda j: (
            j.price_eur is None,
            j.price_eur if j.price_eur is not None else float("inf"),
            j.duration_min if j.duration_min is not None else 10**9,
            j.transfers,
        ),
    )


def score_transfer(
    incoming: JourneyLeg,
    outgoing: JourneyLeg,
    history: Lookup | None,
    *,
    walking: bool = False,
) -> TransferRisk:
    station = incoming.destination
    if (
        not walking
        and not incoming.cancelled
        and not outgoing.cancelled
        and same_train(incoming, outgoing)
    ):
        return TransferRisk(station, "same_train")
    risk = estimate_transfer(
        history,
        station,
        StopEvent(
            incoming.destination_eva,
            incoming.planned_arrival,
            incoming.train_type,
            incoming.train_number,
            incoming.cancelled,
        ),
        StopEvent(
            outgoing.origin_eva,
            outgoing.planned_departure,
            outgoing.train_type,
            outgoing.train_number,
            outgoing.cancelled,
        ),
        walking=walking,
    )
    if risk.planned_gap_minutes is None:
        arrival = search_time(incoming.planned_arrival)
        departure = search_time(outgoing.planned_departure)
        if arrival and departure:
            risk = replace(
                risk, planned_gap_minutes=(departure - arrival).total_seconds() / 60
            )
    return risk


def score_journey(journey: Journey, history: Lookup | None) -> Journey:
    indices = [index for index, leg in enumerate(journey.legs) if not leg.walking]
    return replace(
        journey,
        transfer_risks=tuple(
            score_transfer(
                journey.legs[incoming],
                journey.legs[outgoing],
                history,
                walking=any(
                    not leg.station_transfer_placeholder
                    for leg in journey.legs[incoming + 1 : outgoing]
                ),
            )
            for incoming, outgoing in zip(indices, indices[1:])
        ),
    )


# ---------------------------------------------------------------------------
# Empirical Punctuality Cache (SQLite + CSV / JSON / SQLite / optional Parquet)
# ---------------------------------------------------------------------------

PUNCTUALITY_SCHEMA = """
CREATE TABLE IF NOT EXISTS observations (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    station TEXT NOT NULL,
    train_name TEXT NOT NULL,
    delay_min REAL,
    is_cancelled INTEGER NOT NULL DEFAULT 0,
    observed_at TEXT
);
CREATE INDEX IF NOT EXISTS idx_observations_station ON observations (LOWER(station));
CREATE INDEX IF NOT EXISTS idx_observations_train ON observations (LOWER(train_name));
"""

STATION_KEYS = ("station", "station_name", "stop_name", "stop", "eva_name", "bahnhof")
TRAIN_KEYS = ("train_name", "train", "line", "train_number", "zug", "line_name")
DELAY_KEYS = (
    "delay_in_min",
    "delay_min",
    "arrival_delay_m",
    "arrival_delay_min",
    "departure_delay_m",
    "delay",
)
CANCEL_KEYS = ("is_canceled", "is_cancelled", "canceled", "cancelled", "ausfall")
TIME_KEYS = (
    "time",
    "planned_time",
    "arrival_planned_time",
    "departure_planned_time",
    "date",
    "observed_at",
)


@dataclass(frozen=True)
class PunctualityStats:
    query: str
    match_scope: str
    sample_count: int
    cancelled_count: int
    on_time_count: int
    threshold_min: float
    on_time_pct: float
    cancellation_pct: float
    median_delay_min: float | None
    p90_delay_min: float | None
    mean_delay_min: float | None

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


def _pick_first_key(row: dict[str, Any], candidates: tuple[str, ...]) -> Any:
    lower_map = {str(k).strip().lower(): v for k, v in row.items()}
    for key in candidates:
        if key in lower_map and lower_map[key] not in (None, ""):
            return lower_map[key]
    return None


def _parse_bool_flag(value: Any) -> int:
    if isinstance(value, bool):
        return 1 if value else 0
    if isinstance(value, (int, float)):
        return 1 if value != 0 else 0
    if isinstance(value, str):
        return 1 if value.strip().lower() in ("1", "true", "t", "yes", "y") else 0
    return 0


def _parse_optional_float(value: Any) -> float | None:
    if value is None or value == "":
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def _normalize_observation_row(
    row: dict[str, Any],
) -> tuple[str, str, float | None, int, str | None] | None:
    station_raw = _pick_first_key(row, STATION_KEYS)
    train_raw = _pick_first_key(row, TRAIN_KEYS)
    if station_raw is None and train_raw is None:
        return None
    station = normalize_space(str(station_raw or ""))
    train_name = normalize_space(str(train_raw or ""))
    delay_min = _parse_optional_float(_pick_first_key(row, DELAY_KEYS))
    is_cancelled = _parse_bool_flag(_pick_first_key(row, CANCEL_KEYS))
    observed_raw = _pick_first_key(row, TIME_KEYS)
    observed_at = str(observed_raw).strip() if observed_raw is not None else None
    return (station, train_name, delay_min, is_cancelled, observed_at)


def _iter_rows_from_file(path: Path) -> list[dict[str, Any]]:
    suffix = path.suffix.lower()
    if suffix == ".csv":
        with path.open("r", encoding="utf-8-sig", newline="") as handle:
            reader = csv.DictReader(handle)
            return [dict(row) for row in reader]
    if suffix in (".json", ".jsonl", ".ndjson"):
        raw = path.read_text(encoding="utf-8").strip()
        if not raw:
            return []
        if suffix in (".jsonl", ".ndjson") or not raw.startswith(("[", "{")):
            rows: list[dict[str, Any]] = []
            for line in raw.splitlines():
                line = line.strip()
                if not line:
                    continue
                obj = json.loads(line)
                if isinstance(obj, dict):
                    rows.append(obj)
            return rows
        parsed = json.loads(raw)
        if isinstance(parsed, list):
            return [r for r in parsed if isinstance(r, dict)]
        if isinstance(parsed, dict):
            for key in ("rows", "data", "observations", "records"):
                if isinstance(parsed.get(key), list):
                    return [r for r in parsed[key] if isinstance(r, dict)]
            return [parsed]
        return []
    if suffix in (".sqlite", ".db"):
        conn = sqlite3.connect(str(path))
        conn.row_factory = sqlite3.Row
        try:
            tables = [
                r[0]
                for r in conn.execute(
                    "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'"
                ).fetchall()
            ]
            if not tables:
                return []
            target_table = "observations" if "observations" in tables else tables[0]
            return [
                dict(row) for row in conn.execute(f'SELECT * FROM "{target_table}"')
            ]
        finally:
            conn.close()
    if suffix == ".parquet":
        try:
            import duckdb  # type: ignore[import-not-found]
        except ImportError as exc:
            raise RailError(
                "Parquet ingest requires optional 'duckdb'. Install it (e.g. `uv pip install duckdb`) "
                "or convert the extract to CSV/JSON/SQLite."
            ) from exc
        rel = duckdb.read_parquet(str(path))
        columns = rel.columns
        return [dict(zip(columns, record)) for record in rel.fetchall()]
    raise RailError(
        f"Unsupported punctuality file format: {path.name} (use .csv, .json, .jsonl, .sqlite, or .parquet)"
    )


def ingest_punctuality_files(
    input_paths: list[str | Path],
    db_path: Path,
    *,
    replace: bool = False,
) -> dict[str, Any]:
    if not input_paths:
        raise RailError(
            "Provide at least one CSV, JSON, JSONL, SQLite, or Parquet file to ingest."
        )
    resolved_inputs: list[Path] = []
    for raw in input_paths:
        p = Path(raw).expanduser()
        if not p.is_file():
            raise RailError(f"Input file not found: {p}")
        resolved_inputs.append(p)

    db_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(db_path))
    try:
        conn.executescript(PUNCTUALITY_SCHEMA)
        if replace:
            conn.execute("DELETE FROM observations")
        inserted = 0
        skipped = 0
        batch: list[tuple[str, str, float | None, int, str | None]] = []
        for file_path in resolved_inputs:
            for row in _iter_rows_from_file(file_path):
                normalized = _normalize_observation_row(row)
                if normalized is None:
                    skipped += 1
                    continue
                batch.append(normalized)
                if len(batch) >= 5000:
                    conn.executemany(
                        "INSERT INTO observations (station, train_name, delay_min, is_cancelled, observed_at) "
                        "VALUES (?, ?, ?, ?, ?)",
                        batch,
                    )
                    inserted += len(batch)
                    batch.clear()
        if batch:
            conn.executemany(
                "INSERT INTO observations (station, train_name, delay_min, is_cancelled, observed_at) "
                "VALUES (?, ?, ?, ?, ?)",
                batch,
            )
            inserted += len(batch)
        conn.commit()
        total_rows = int(
            conn.execute("SELECT COUNT(*) FROM observations").fetchone()[0]
        )
    finally:
        conn.close()

    return {
        "db_path": str(db_path),
        "files_ingested": [str(p) for p in resolved_inputs],
        "inserted_rows": inserted,
        "skipped_rows": skipped,
        "total_rows": total_rows,
        "replaced": replace,
    }


def _percentile(sorted_values: list[float], pct: float) -> float | None:
    if not sorted_values:
        return None
    if len(sorted_values) == 1:
        return round(sorted_values[0], 2)
    rank = (pct / 100.0) * (len(sorted_values) - 1)
    low = int(rank)
    high = min(low + 1, len(sorted_values) - 1)
    frac = rank - low
    return round(
        sorted_values[low] + frac * (sorted_values[high] - sorted_values[low]), 2
    )


def query_punctuality(
    db_path: Path,
    *,
    query: str | None = None,
    station: str | None = None,
    train: str | None = None,
    threshold_min: float = DEFAULT_PUNCTUALITY_THRESHOLD_MIN,
) -> PunctualityStats:
    if not db_path.is_file():
        raise RailError(
            f"Punctuality database not found at {db_path}. "
            f"Run `rail punctuality ingest <file.csv>` first."
        )

    conn = sqlite3.connect(str(db_path))
    try:
        if station and train:
            scope = "station+train"
            label = f"{normalize_space(train)} @ {normalize_space(station)}"
            rows = conn.execute(
                "SELECT delay_min, is_cancelled FROM observations "
                "WHERE LOWER(station) = LOWER(?) AND LOWER(train_name) = LOWER(?)",
                (normalize_space(station), normalize_space(train)),
            ).fetchall()
        elif train:
            scope = "train"
            label = normalize_space(train)
            rows = conn.execute(
                "SELECT delay_min, is_cancelled FROM observations WHERE LOWER(train_name) = LOWER(?)",
                (label,),
            ).fetchall()
        elif station:
            scope = "station"
            label = normalize_space(station)
            rows = conn.execute(
                "SELECT delay_min, is_cancelled FROM observations WHERE LOWER(station) = LOWER(?)",
                (label,),
            ).fetchall()
            if not rows:
                rows = conn.execute(
                    "SELECT delay_min, is_cancelled FROM observations WHERE LOWER(station) LIKE LOWER(?)",
                    (f"%{label}%",),
                ).fetchall()
        elif query:
            label = normalize_space(query)
            # Try exact train match first, then exact station, then substring station/train
            rows = conn.execute(
                "SELECT delay_min, is_cancelled FROM observations WHERE LOWER(train_name) = LOWER(?)",
                (label,),
            ).fetchall()
            if rows:
                scope = "train"
            else:
                rows = conn.execute(
                    "SELECT delay_min, is_cancelled FROM observations WHERE LOWER(station) = LOWER(?)",
                    (label,),
                ).fetchall()
                if rows:
                    scope = "station"
                else:
                    rows = conn.execute(
                        "SELECT delay_min, is_cancelled FROM observations "
                        "WHERE LOWER(station) LIKE LOWER(?) OR LOWER(train_name) LIKE LOWER(?)",
                        (f"%{label}%", f"%{label}%"),
                    ).fetchall()
                    scope = "match"
        else:
            raise RailError(
                "Provide a station or train name (e.g. `rail punctuality 'ICE 572'`)."
            )
    finally:
        conn.close()

    if not rows:
        raise RailError(f"No punctuality records found for {label!r} in {db_path}")

    total = len(rows)
    cancelled = sum(1 for _, is_canc in rows if is_canc)
    non_cancelled_delays = sorted(
        float(delay) if delay is not None else 0.0
        for delay, is_canc in rows
        if not is_canc
    )
    on_time = sum(1 for delay in non_cancelled_delays if delay < threshold_min)
    median_delay = (
        round(statistics.median(non_cancelled_delays), 2)
        if non_cancelled_delays
        else None
    )
    p90_delay = _percentile(non_cancelled_delays, 90.0)
    mean_delay = (
        round(statistics.fmean(non_cancelled_delays), 2)
        if non_cancelled_delays
        else None
    )

    return PunctualityStats(
        query=label,
        match_scope=scope,
        sample_count=total,
        cancelled_count=cancelled,
        on_time_count=on_time,
        threshold_min=threshold_min,
        on_time_pct=round((on_time / total) * 100.0, 1),
        cancellation_pct=round((cancelled / total) * 100.0, 1),
        median_delay_min=median_delay,
        p90_delay_min=p90_delay,
        mean_delay_min=mean_delay,
    )


# ---------------------------------------------------------------------------
# Obsidian Trip Note Sparpreis Watch (Strictly Read-Only on Vault)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class WatchEntry:
    source_file: str
    trip_title: str
    route: str
    origin: str
    destination: str
    date_str: str
    when_str: str
    max_eur: float | None
    direct: bool = False

    @property
    def watch_key(self) -> str:
        return f"{normalize_space(self.origin)} -> {normalize_space(self.destination)} | {self.date_str} | {normalize_space(self.route)}"


@dataclass(frozen=True)
class WatchResult:
    entry: WatchEntry
    status: str
    current_eur: float | None
    previous_eur: float | None
    lowest_eur: float | None
    delta_eur: float | None
    dropped: bool
    target_met: bool
    best_departure: str | None
    best_lines: str | None
    error: str | None = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "source_file": self.entry.source_file,
            "trip_title": self.entry.trip_title,
            "route": self.entry.route,
            "origin": self.entry.origin,
            "destination": self.entry.destination,
            "date": self.entry.date_str,
            "max_eur": self.entry.max_eur,
            "direct": self.entry.direct,
            "status": self.status,
            "current_eur": self.current_eur,
            "previous_eur": self.previous_eur,
            "lowest_eur": self.lowest_eur,
            "delta_eur": self.delta_eur,
            "dropped": self.dropped,
            "target_met": self.target_met,
            "best_departure": self.best_departure,
            "best_lines": self.best_lines,
            "error": self.error,
        }


def _extract_frontmatter_title(markdown: str) -> str | None:
    lines = markdown.splitlines()
    if not lines or lines[0].strip() != "---":
        return None
    for line in lines[1:]:
        if line.strip() == "---":
            break
        match = re.match(r"^\s*title\s*:\s*(.+?)\s*$", line)
        if match:
            value = match.group(1).strip().strip("\"'")
            if value:
                return value
    return None


def _split_markdown_row(line: str) -> list[str] | None:
    stripped = line.strip()
    if "|" not in stripped:
        return None
    if stripped.startswith("|"):
        stripped = stripped[1:]
    if stripped.endswith("|"):
        stripped = stripped[:-1]
    return [cell.strip() for cell in stripped.split("|")]


def _is_separator_row(cells: list[str]) -> bool:
    if not cells:
        return False
    return all(
        bool(re.fullmatch(r":?-{2,}:?", cell.replace(" ", ""))) for cell in cells
    )


def _normalize_header_name(name: str) -> str:
    return re.sub(r"\s+", " ", name.strip().lower())


def parse_rail_watches_from_markdown(
    markdown: str,
    *,
    source_file: str,
    default_title: str,
) -> list[WatchEntry]:
    trip_title = _extract_frontmatter_title(markdown) or default_title
    lines = markdown.splitlines()
    entries: list[WatchEntry] = []
    idx = 0
    while idx < len(lines) - 1:
        header_cells = _split_markdown_row(lines[idx])
        sep_cells = _split_markdown_row(lines[idx + 1])
        if (
            header_cells is None
            or sep_cells is None
            or not _is_separator_row(sep_cells)
        ):
            idx += 1
            continue

        header_map = {
            _normalize_header_name(cell): i for i, cell in enumerate(header_cells)
        }
        has_rail_columns = (
            "route" in header_map
            and "from" in header_map
            and "to" in header_map
            and "date" in header_map
            and any(
                k in header_map
                for k in ("max eur", "max", "max price", "max price eur")
            )
        )
        if not has_rail_columns:
            idx += 2
            continue

        max_col = next(
            header_map[k]
            for k in ("max eur", "max", "max price", "max price eur")
            if k in header_map
        )
        direct_col = header_map.get("direct")
        when_col = header_map.get("time") or header_map.get("when")

        idx += 2
        while idx < len(lines):
            row_cells = _split_markdown_row(lines[idx])
            if row_cells is None or _is_separator_row(row_cells):
                break
            if (
                len(row_cells)
                < max(
                    header_map["route"],
                    header_map["from"],
                    header_map["to"],
                    header_map["date"],
                    max_col,
                )
                + 1
            ):
                idx += 1
                continue

            route = normalize_space(row_cells[header_map["route"]])
            origin = normalize_space(row_cells[header_map["from"]])
            destination = normalize_space(row_cells[header_map["to"]])
            raw_date = normalize_space(row_cells[header_map["date"]])
            raw_max = row_cells[max_col].strip()

            if not (origin and destination and raw_date):
                idx += 1
                continue

            date_match = re.match(r"^(\d{4}-\d{2}-\d{2})(?:[T\s](.+))?$", raw_date)
            if not date_match:
                idx += 1
                continue
            date_str = date_match.group(1)
            time_suffix = date_match.group(2)
            if time_suffix:
                when_str = f"{date_str}T{time_suffix}"
            elif (
                when_col is not None
                and when_col < len(row_cells)
                and row_cells[when_col].strip()
            ):
                when_str = f"{date_str}T{row_cells[when_col].strip()}"
            else:
                when_str = f"{date_str}T08:00:00"

            max_eur = parse_price_eur(raw_max) if raw_max else None
            direct_flag = False
            if direct_col is not None and direct_col < len(row_cells):
                direct_flag = row_cells[direct_col].strip().lower() in (
                    "1",
                    "true",
                    "yes",
                    "direct",
                )

            entries.append(
                WatchEntry(
                    source_file=source_file,
                    trip_title=trip_title,
                    route=route or "Rail",
                    origin=origin,
                    destination=destination,
                    date_str=date_str,
                    when_str=when_str,
                    max_eur=max_eur,
                    direct=direct_flag,
                )
            )
            idx += 1
    return entries


def scan_vault_rail_watches(
    vault_path: Path,
    *,
    today: dt.date | None = None,
    include_past: bool = False,
) -> list[WatchEntry]:
    trips_dir = vault_path / TRIPS_SUBDIR
    if not trips_dir.is_dir():
        raise RailError(f"Trips folder not found in vault: {trips_dir}")

    ref_today = today or dt.date.today()
    entries: list[WatchEntry] = []

    for root, dirs, files in os.walk(trips_dir, followlinks=False):
        dirs[:] = sorted(
            d
            for d in dirs
            if not d.startswith(".")
            and d.lower() not in ("archive", "archives")
            and not (Path(root) / d).is_symlink()
        )
        for filename in sorted(files):
            if not filename.lower().endswith(".md"):
                continue
            note_path = Path(root) / filename
            if note_path.is_symlink():
                continue
            markdown = note_path.read_text(encoding="utf-8")
            rel_path = str(note_path.relative_to(vault_path))
            parsed = parse_rail_watches_from_markdown(
                markdown,
                source_file=rel_path,
                default_title=note_path.stem,
            )
            for entry in parsed:
                entry_date = dt.date.fromisoformat(entry.date_str)
                if include_past or entry_date >= ref_today:
                    entries.append(entry)

    entries.sort(key=lambda e: (e.date_str, e.trip_title.lower(), e.route.lower()))
    return entries


def load_sparpreis_state(state_path: Path) -> dict[str, Any]:
    if not state_path.is_file():
        return {"watches": {}}
    try:
        data = json.loads(state_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise RailError(f"Corrupt state file {state_path}: {exc}") from exc
    if not isinstance(data, dict) or not isinstance(data.get("watches"), dict):
        return {"watches": {}}
    return data


def save_sparpreis_state(state_path: Path, state: dict[str, Any]) -> None:
    state_path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        prefix=".sparpreis-", suffix=".tmp", dir=str(state_path.parent)
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(state, handle, indent=2, sort_keys=True)
            handle.write("\n")
        os.replace(tmp_name, state_path)
    except Exception:
        if os.path.exists(tmp_name):
            os.unlink(tmp_name)
        raise


def escape_applescript_string(text: str) -> str:
    return text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ")


def send_macos_notification(title: str, message: str) -> None:
    safe_title = escape_applescript_string(title)
    safe_message = escape_applescript_string(message)
    script = f'display notification "{safe_message}" with title "{safe_title}"'
    subprocess.run(["osascript", "-e", script], check=True)


def _days_before_departure(
    observed_at_iso: str | None,
    departure_iso: str | None,
    fallback_date: str | None = None,
) -> int | None:
    obs_dt = parse_iso_datetime(observed_at_iso)
    if obs_dt is None:
        return None
    dep_dt = parse_iso_datetime(departure_iso)
    if dep_dt is not None:
        dep_date = dep_dt.date()
    elif fallback_date:
        try:
            dep_date = dt.date.fromisoformat(fallback_date)
        except ValueError:
            return None
    else:
        return None
    return (dep_date - obs_dt.date()).days


def _build_price_observation(
    observed_at_iso: str,
    price_eur: float,
    departure_iso: str | None,
    fallback_date: str | None = None,
) -> dict[str, Any]:
    observation: dict[str, Any] = {
        "observed_at": observed_at_iso,
        "price_eur": price_eur,
    }
    if departure_iso:
        observation["departure"] = departure_iso
    days_before = _days_before_departure(observed_at_iso, departure_iso, fallback_date)
    if days_before is not None:
        observation["days_before"] = days_before
    return observation


def _extract_watch_history(
    prev_record: dict[str, Any], fallback_date: str
) -> list[dict[str, Any]]:
    raw_history = prev_record.get("history")
    if isinstance(raw_history, list):
        return [dict(item) for item in raw_history if isinstance(item, dict)]
    prev_eur = prev_record.get("last_price_eur", prev_record.get("last_eur"))
    prev_checked = prev_record.get("last_checked_at")
    if (
        isinstance(prev_checked, str)
        and prev_checked
        and isinstance(prev_eur, (int, float))
    ):
        return [
            _build_price_observation(
                prev_checked,
                round(float(prev_eur), 2),
                prev_record.get("best_departure"),
                fallback_date,
            )
        ]
    return []


SPARPREIS_PROVIDER_ERROR = (
    "sparpreis-watch requires a fare-capable HAFAS-compatible provider URL. "
    "Pass --base-url URL, set SJEL_RAIL_JOURNEY_URL, or use --fixture PATH "
    "(or --dry-run to inspect trip notes)."
)


def run_sparpreis_watch(
    vault_path: Path,
    state_path: Path,
    client: HafasClient | None,
    *,
    today: dt.date | None = None,
    include_past: bool = False,
    dry_run: bool = False,
    save_state: bool = True,
    notify: bool = False,
    notifier: Callable[[str, str], None] = send_macos_notification,
    observed_at: dt.datetime | None = None,
) -> list[WatchResult]:
    if not dry_run and client is None:
        raise RailError(SPARPREIS_PROVIDER_ERROR)
    entries = scan_vault_rail_watches(
        vault_path, today=today, include_past=include_past
    )
    state = load_sparpreis_state(state_path)
    watches_state: dict[str, Any] = state.setdefault("watches", {})
    now_dt = (
        observed_at if observed_at is not None else dt.datetime.now(dt.timezone.utc)
    )
    if now_dt.tzinfo is None:
        now_dt = now_dt.replace(tzinfo=dt.timezone.utc)
    else:
        now_dt = now_dt.astimezone(dt.timezone.utc)
    now_iso = now_dt.strftime("%Y-%m-%dT%H:%M:%SZ")

    results: list[WatchResult] = []
    for entry in entries:
        prev_record = watches_state.get(entry.watch_key) or {}
        prev_eur = prev_record.get("last_price_eur", prev_record.get("last_eur"))
        prev_lowest = prev_record.get("lowest_price_eur", prev_record.get("min_eur"))

        if dry_run:
            results.append(
                WatchResult(
                    entry=entry,
                    status="DRY_RUN",
                    current_eur=None,
                    previous_eur=prev_eur,
                    lowest_eur=prev_lowest,
                    delta_eur=None,
                    dropped=False,
                    target_met=False,
                    best_departure=prev_record.get("best_departure"),
                    best_lines=prev_record.get("best_lines"),
                )
            )
            continue

        assert client is not None
        try:
            origin_station = client.resolve_station(entry.origin)
            dest_station = client.resolve_station(entry.destination)
            journeys = client.search_journeys(
                origin_station,
                dest_station,
                when=entry.when_str,
                direct=entry.direct,
                results=6,
            )
        except RailError as exc:
            results.append(
                WatchResult(
                    entry=entry,
                    status="ERROR",
                    current_eur=None,
                    previous_eur=prev_eur,
                    lowest_eur=prev_lowest,
                    delta_eur=None,
                    dropped=False,
                    target_met=False,
                    best_departure=None,
                    best_lines=None,
                    error=str(exc),
                )
            )
            continue

        priced = [j for j in journeys if j.price_eur is not None]
        best = _pick_best_journey(priced) if priced else _pick_best_journey(journeys)
        current_eur = best.price_eur if best else None
        delta_eur = (
            round(current_eur - prev_eur, 2)
            if current_eur is not None and prev_eur is not None
            else None
        )
        dropped = (
            current_eur is not None and prev_eur is not None and current_eur < prev_eur
        )
        target_met = (
            current_eur is not None
            and entry.max_eur is not None
            and current_eur <= entry.max_eur
        )

        if current_eur is None:
            status = "NO_PRICE"
            new_lowest = prev_lowest
        else:
            if prev_lowest is None or current_eur < prev_lowest:
                new_lowest = current_eur
            else:
                new_lowest = prev_lowest

            if dropped and target_met:
                status = "DROP+TARGET"
            elif dropped:
                status = "DROP"
            elif target_met:
                status = "TARGET_MET"
            elif prev_eur is None:
                status = "NEW"
            elif current_eur > prev_eur:
                status = "HIGHER"
            else:
                status = "UNCHANGED"

            best_departure = best.departure if best else None
            history = _extract_watch_history(prev_record, entry.date_str)
            observation = _build_price_observation(
                now_iso, current_eur, best_departure, entry.date_str
            )
            if history and history[-1].get("observed_at") == now_iso:
                history[-1] = observation
            else:
                history.append(observation)

            watches_state[entry.watch_key] = {
                "last_price_eur": current_eur,
                "lowest_price_eur": new_lowest,
                "last_checked_at": now_iso,
                "best_departure": best_departure,
                "best_lines": best.lines_summary if best else None,
                "history": history,
            }

        results.append(
            WatchResult(
                entry=entry,
                status=status,
                current_eur=current_eur,
                previous_eur=prev_eur,
                lowest_eur=new_lowest,
                delta_eur=delta_eur,
                dropped=dropped,
                target_met=target_met,
                best_departure=best.departure if best else None,
                best_lines=best.lines_summary if best else None,
            )
        )

    if not dry_run and save_state:
        save_sparpreis_state(state_path, state)

    if notify and not dry_run:
        alerts = [r for r in results if r.dropped or r.target_met]
        if alerts:
            summary_parts = [
                f"{r.entry.origin} -> {r.entry.destination} ({r.entry.date_str}): {format_eur(r.current_eur)}"
                for r in alerts[:3]
            ]
            if len(alerts) > 3:
                summary_parts.append(f"+{len(alerts) - 3} more")
            notifier("Sjel Rail — Sparpreis", "; ".join(summary_parts))

    return results


# ---------------------------------------------------------------------------
# Human-Readable Output Formatters
# ---------------------------------------------------------------------------


def format_transfer_risk(risk: TransferRisk) -> str:
    gap = (
        f" ({risk.planned_gap_minutes:g} min scheduled)"
        if risk.planned_gap_minutes is not None
        else ""
    )
    if risk.status == "estimated":
        outcome = f"{risk.hold_probability:.0%} estimated to hold"
    else:
        outcome = {
            "cancelled": "a train is cancelled",
            "same_train": "same train",
            "station_or_walk": "walking or station change",
            "unsupported_service": "unsupported train category",
            "missing_timetable": "missing planned times",
            "timezone_unavailable": "Europe/Berlin time zone unavailable",
            "clock_change": "ambiguous clock-change hour",
            "outside_evaluated_gap": "outside the evaluated transfer gap",
            "history_unavailable": "local history unavailable",
            "no_history": "missing historical data",
        }[risk.status]
    return f"    Transfer at {risk.station or 'unknown station'}{gap} | {outcome}"


def format_journey_risks(journey: Journey) -> list[str]:
    lines = [format_transfer_risk(risk) for risk in journey.transfer_risks or ()]
    if journey.cancelled:
        lines.append("    Journey includes a cancelled leg")
    return lines


def best_single_transfer_index(journeys: list[Journey]) -> int | None:
    comparable = []
    for index, journey in enumerate(journeys):
        risks = journey.transfer_risks or ()
        if (
            not journey.cancelled
            and len(risks) == 1
            and risks[0].hold_probability is not None
        ):
            comparable.append((risks[0].hold_probability, index))
    if len(comparable) < 2:
        return None
    best, second = sorted(comparable, reverse=True)[:2]
    return best[1] if best[0] > second[0] else None


def format_journeys_text(
    origin: Station,
    destination: Station,
    journeys: list[Journey],
    *,
    max_eur: float | None = None,
) -> str:
    lines = [
        f"Journeys: {origin.name} ({origin.id}) -> {destination.name} ({destination.id})"
    ]
    if not journeys:
        lines.append("  No journeys found.")
        return "\n".join(lines)
    lines.append(f"  {'Dep':<6} {'Arr':<6} {'Dur':<8} {'Chg':<4} {'Price':<12} Lines")
    lines.append("  " + "-" * 66)
    best_index = best_single_transfer_index(journeys)
    for index, j in enumerate(journeys):
        lines.append(
            f"  {format_hhmm(j.departure):<6} "
            f"{format_hhmm(j.arrival):<6} "
            f"{format_duration(j.duration_min):<8} "
            f"{j.transfers:<4} "
            f"{format_eur(j.price_eur):<12} "
            f"{j.lines_summary}"
        )
        lines.extend(format_journey_risks(j))
        if j.arrival_margin_minutes is not None:
            lines.append(
                f"    {j.arrival_margin_minutes} min before the arrival deadline"
            )
        budget_note = format_budget_status(j.budget_status, max_eur)
        if budget_note:
            lines.append(f"    Budget: {budget_note}")
        if len(j.ticket_issuers) > 1:
            lines.append(f"    Separate tickets: {', '.join(j.ticket_issuers)}")
        if j.fare_name:
            lines.append(f"    Fare {j.fare_name}")
        if j.booking_url:
            lines.append(f"    Book {j.booking_url}")
        if index == best_index:
            lines.append("    Highest single-transfer estimate in this search")
    return "\n".join(lines)


def format_punctuality_text(stats: PunctualityStats) -> str:
    median_str = (
        f"{stats.median_delay_min:.1f} min"
        if stats.median_delay_min is not None
        else "-"
    )
    p90_str = (
        f"{stats.p90_delay_min:.1f} min" if stats.p90_delay_min is not None else "-"
    )
    mean_str = (
        f"{stats.mean_delay_min:.1f} min" if stats.mean_delay_min is not None else "-"
    )
    return "\n".join(
        [
            f"Punctuality: {stats.query} ({stats.match_scope}, n={stats.sample_count})",
            f"  On-time (< {stats.threshold_min:g} min, incl. cancellations): {stats.on_time_pct:.1f}% ({stats.on_time_count}/{stats.sample_count})",
            f"  Cancelled: {stats.cancellation_pct:.1f}% ({stats.cancelled_count}/{stats.sample_count})",
            f"  Delay (non-cancelled): median {median_str}, p90 {p90_str}, mean {mean_str}",
        ]
    )


def format_sparpreis_text(results: list[WatchResult]) -> str:
    if not results:
        return "No upcoming rail watch entries found in Atlas/Events/Trips/."
    lines = [
        f"{'Status':<12} {'Date':<11} {'Route':<28} {'Now':<11} {'Prev':<11} {'Max':<11} Trip"
    ]
    lines.append("-" * 102)
    for r in results:
        route_label = f"{r.entry.origin} -> {r.entry.destination}"
        if len(route_label) > 27:
            route_label = route_label[:24] + "..."
        lines.append(
            f"{r.status:<12} "
            f"{r.entry.date_str:<11} "
            f"{route_label:<28} "
            f"{format_eur(r.current_eur):<11} "
            f"{format_eur(r.previous_eur):<11} "
            f"{format_eur(r.entry.max_eur):<11} "
            f"{r.entry.trip_title}"
        )
        if r.error:
            lines.append(f"  ! {r.error}")
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# CLI Entrypoint
# ---------------------------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="rail",
        description="German Rail journey search, empirical punctuality, and Sparpreis watch CLI.",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    # search / journey
    search_parser = sub.add_parser(
        "search",
        aliases=["journey"],
        help="Compare journeys for a through ticket.",
    )
    search_parser.add_argument(
        "--from",
        dest="origin",
        required=True,
        help="Origin station name (EVA ID with --base-url)",
    )
    search_parser.add_argument(
        "--to",
        dest="destination",
        required=True,
        help="Destination station name (EVA ID with --base-url)",
    )
    timing = search_parser.add_mutually_exclusive_group()
    timing.add_argument("--when", help="Earliest departure as an ISO date/time")
    timing.add_argument("--arrive-by", help="Arrival deadline as an ISO date/time")
    search_parser.add_argument(
        "--max-eur", type=float, help="Preferred fare ceiling in euros"
    )
    search_parser.add_argument(
        "--direct", action="store_true", help="Only direct connections (0 transfers)"
    )
    search_parser.add_argument(
        "--results", type=int, default=5, help="Max journeys to return (default: 5)"
    )
    search_parser.add_argument("--base-url", help="Authorized HAFAS REST base URL")
    search_parser.add_argument(
        "--fixture", help="Local JSON fixture file for offline testing"
    )
    search_parser.add_argument(
        "--history",
        help="Local SQLite transfer history (default under ~/.cache/sjel-rail)",
    )
    search_parser.add_argument("--json", action="store_true", help="Output JSON")

    # punctuality
    punc_parser = sub.add_parser(
        "punctuality",
        help="Ingest or query local empirical Deutsche Bahn punctuality statistics.",
    )
    punc_parser.add_argument(
        "target",
        nargs="*",
        help="Either `ingest <files...>` or a train/station name (e.g. 'ICE 572' or 'Hamburg Hbf').",
    )
    punc_parser.add_argument("--station", help="Filter by station name")
    punc_parser.add_argument("--train", help="Filter by train name (e.g. 'ICE 572')")
    punc_parser.add_argument(
        "--threshold",
        type=float,
        default=DEFAULT_PUNCTUALITY_THRESHOLD_MIN,
        help=f"On-time delay threshold in minutes (default: {DEFAULT_PUNCTUALITY_THRESHOLD_MIN:g})",
    )
    punc_parser.add_argument(
        "--replace", action="store_true", help="(ingest) Replace existing cache rows"
    )
    punc_parser.add_argument("--db", help="Override SQLite cache path")
    punc_parser.add_argument("--json", action="store_true", help="Output JSON")

    # sparpreis-watch
    watch_parser = sub.add_parser(
        "sparpreis-watch",
        help="Scan Obsidian trip notes for rail watch tables and check Sparpreis drops.",
    )
    watch_parser.add_argument("--vault", help="Explicit archive with old fare tables")
    watch_parser.add_argument(
        "--state", help="Override local Sparpreis state JSON path"
    )
    watch_parser.add_argument("--today", help="Override reference date (YYYY-MM-DD)")
    watch_parser.add_argument(
        "--include-past", action="store_true", help="Include past trip dates"
    )
    watch_parser.add_argument(
        "--dry-run", action="store_true", help="Parse trip notes without querying fares"
    )
    watch_parser.add_argument(
        "--no-save", action="store_true", help="Do not update local price history state"
    )
    watch_parser.add_argument(
        "--notify",
        action="store_true",
        help="Send a macOS notification via osascript on price drops or target hits",
    )
    watch_parser.add_argument(
        "--base-url",
        help="Fare-capable HAFAS REST base URL (or set SJEL_RAIL_JOURNEY_URL)",
    )
    watch_parser.add_argument(
        "--fixture", help="Local JSON fixture file for offline testing"
    )
    watch_parser.add_argument("--json", action="store_true", help="Output JSON")

    # commute
    commute_parser = sub.add_parser(
        "commute",
        help="Evaluate commute corridors with P90 reliability, road closures, and upstream delay checks.",
    )
    commute_parser.add_argument(
        "action",
        nargs="?",
        choices=["check", "log", "stats"],
        default="check",
        help="check (live P90 verdict), log (record into commute.sqlite), or stats (empirical summary)",
    )
    commute_parser.add_argument(
        "--reverse",
        action="store_true",
        help="Evening direction, from work to home",
    )
    commute_parser.add_argument(
        "--when", help="Departure timestamp ISO-8601 (defaults to now)"
    )
    commute_parser.add_argument(
        "--days", type=int, default=30, help="(stats) Lookback window in days"
    )
    commute_parser.add_argument(
        "--state-dir", help="Override ~/.local/state/sjel/rail state directory"
    )
    commute_parser.add_argument(
        "--notify",
        action="store_true",
        help="Send a macOS notification with the verdict",
    )
    commute_parser.add_argument(
        "--base-url", help="HAFAS REST base URL to use instead of Transitous"
    )
    commute_parser.add_argument(
        "--fixture", help="Local JSON fixture file for offline testing"
    )
    commute_parser.add_argument("--json", action="store_true", help="Output JSON")

    # reliable (alias: go)
    rel_parser = sub.add_parser(
        "reliable",
        aliases=["go"],
        help="Nationwide P90/P95 reliable route planner with rail-only dual search, punctuality join, and arrive-by.",
    )
    rel_parser.add_argument(
        "--from",
        dest="origin",
        help="Origin station or vault place (e.g. Home)",
    )
    rel_parser.add_argument(
        "--from-coords", help="GPS coordinates LAT,LON to resolve nearest stop"
    )
    rel_parser.add_argument(
        "--to",
        dest="destination",
        required=True,
        help="Destination station or vault place",
    )
    rel_parser.add_argument("--when", help="Departure time (ISO-8601)")
    rel_parser.add_argument(
        "--arrive-by", help="Target arrival deadline (HH:MM or ISO-8601)"
    )
    rel_parser.add_argument(
        "--confidence",
        type=int,
        choices=[90, 95],
        default=90,
        help="Confidence target (90 or 95)",
    )
    rel_parser.add_argument(
        "--road-factor",
        type=float,
        default=1.0,
        help="Road congestion multiplier for bus/SEV legs",
    )
    rel_parser.add_argument(
        "--vault", help="Also read a legacy Transit.md from this vault"
    )
    rel_parser.add_argument("--db", help="Override punctuality.sqlite path")
    rel_parser.add_argument(
        "--base-url", help="HAFAS REST base URL to use instead of Transitous"
    )
    rel_parser.add_argument(
        "--fixture", help="Local JSON fixture file for offline testing"
    )
    rel_parser.add_argument("--json", action="store_true", help="Output JSON")

    # bailout
    bail_parser = sub.add_parser(
        "bailout",
        help="En-route transfer risk check: decide whether to hold a transfer or bail out onto a rail-only fallback.",
    )
    bail_parser.add_argument(
        "--from",
        dest="origin",
        required=True,
        help="Next bailout station (or vault place)",
    )
    bail_parser.add_argument(
        "--to",
        dest="destination",
        required=True,
        help="Final destination (or vault place)",
    )
    bail_parser.add_argument(
        "--gap",
        type=float,
        required=True,
        help="Scheduled transfer gap at planned hub (minutes)",
    )
    bail_parser.add_argument(
        "--delay", type=float, default=0.0, help="Current train delay (minutes)"
    )
    bail_parser.add_argument(
        "--vault", help="Also read a legacy Transit.md from this vault"
    )
    bail_parser.add_argument("--db", help="Override punctuality.sqlite path")
    bail_parser.add_argument(
        "--base-url", help="HAFAS REST base URL to use instead of Transitous"
    )
    bail_parser.add_argument(
        "--fixture", help="Local JSON fixture file for offline testing"
    )
    bail_parser.add_argument("--json", action="store_true", help="Output JSON")

    # record-trip
    rec_parser = sub.add_parser(
        "record-trip",
        help="Log an actual door-to-door trip duration to calibrate personal P90/P95 estimates.",
    )
    rec_parser.add_argument(
        "--from", dest="origin", required=True, help="Origin station or place"
    )
    rec_parser.add_argument(
        "--to", dest="destination", required=True, help="Destination station or place"
    )
    rec_parser.add_argument(
        "--planned", type=int, required=True, help="Planned duration in minutes"
    )
    rec_parser.add_argument(
        "--actual",
        type=int,
        required=True,
        help="Actual door-to-door duration in minutes",
    )
    rec_parser.add_argument(
        "--missed", action="store_true", help="Mark if a transfer was missed"
    )
    rec_parser.add_argument(
        "--state-dir", help="Override ~/.local/state/sjel/rail state directory"
    )
    rec_parser.add_argument("--json", action="store_true", help="Output JSON")

    # trip
    trip_parser = sub.add_parser(
        "trip",
        help="Show the legs of a DB ticket (.ics, text, or Gmail JSON), or list trips in Sjel.",
    )
    trip_sub = trip_parser.add_subparsers(dest="trip_action", required=True)

    t_list = trip_sub.add_parser(
        "list", help="List trips and IDs from the Sjel web app"
    )
    t_list.add_argument("--vault", help="Read archived trip notes instead of the app")
    t_list.add_argument("--json", action="store_true", help="Output JSON")

    t_new = trip_sub.add_parser("new", help="Says where to make a trip now")
    t_new.add_argument("rest", nargs=argparse.REMAINDER, help=argparse.SUPPRESS)

    t_imp = trip_sub.add_parser(
        "import",
        help="Parse a DB ticket (.ics, text, or --from-mail JSON) and show its legs",
    )
    t_imp.add_argument(
        "source",
        nargs="?",
        help="Path to .ics or text file (or '-' / omitted with --from-mail)",
    )
    t_imp.add_argument(
        "--from-mail",
        action="store_true",
        help="Read Gmail MIME JSON from stdin or source file",
    )
    # Known only to say where trips are now.
    t_imp.add_argument("--trip", help=argparse.SUPPRESS)
    t_imp.add_argument("--write", action="store_true", help=argparse.SUPPRESS)
    t_imp.add_argument("--json", action="store_true", help="Output parsed legs as JSON")

    return parser


def _make_client(base_url: str | None, fixture_path: str | None) -> Any:
    if fixture_path:
        return HafasClient.from_fixture_path(fixture_path)
    if base_url:
        return HafasClient(base_url=base_url)
    from transitous import TransitousClient

    return TransitousClient()


def search_time(value: str | None) -> dt.datetime | None:
    time = parse_iso_datetime(value)
    if time is not None and time.tzinfo is None:
        return time.replace(tzinfo=ZoneInfo("Europe/Berlin"))
    return time


def misses_reported_connection(journey):
    rides = [leg for leg in journey.legs if not leg.walking]
    for incoming, outgoing in zip(rides, rides[1:]):
        if not same_train(incoming, outgoing):
            arrival = search_time(incoming.arrival)
            departure = search_time(outgoing.departure)
            if arrival and departure and departure <= arrival:
                return True
    return False


def has_short_change(journey):
    """A change with less time than the boarding allowance. Unknown times do not count."""
    return any(
        risk.status != "same_train"
        and risk.planned_gap_minutes is not None
        and risk.planned_gap_minutes < BOARDING_MINUTES
        for risk in journey.transfer_risks or ()
    )


def budget_rank(status):
    return {"unpriced": 1, "over_budget": 2}.get(status, 0)


def rank_by_arrival(journeys, max_eur):
    """Without a deadline: within the budget, one ticket, no short change, then the earliest arrival."""
    eligible = []
    for journey in journeys:
        arrival = search_time(journey.arrival)
        if (
            journey.cancelled
            or arrival is None
            or search_time(journey.departure) is None
            or misses_reported_connection(journey)
        ):
            continue
        status = evaluate_budget_status(journey.price_eur, max_eur)
        key = (
            budget_rank(status),
            len(journey.ticket_issuers) > 1,
            has_short_change(journey),
            arrival,
            journey.transfers,
        )
        eligible.append((key, replace(journey, budget_status=status)))
    return [journey for _, journey in sorted(eligible, key=lambda row: row[0])]


def keeps_margin(journey):
    margin = journey.arrival_margin_minutes
    return margin is not None and margin >= MIN_MARGIN_MINUTES


def rank_by_deadline(journeys, deadline, max_eur):
    """The latest good option that keeps the margin, then the others.

    Good is: within the budget, one ticket, then direct, a measured transfer, no short change.
    Options with a small margin come last, the largest margin first.
    """
    eligible = []
    for journey in journeys:
        arrival = search_time(journey.arrival)
        if (
            journey.cancelled
            or arrival is None
            or arrival > deadline
            or misses_reported_connection(journey)
        ):
            continue
        risks = journey.transfer_risks or ()
        single_hold = risks[0].hold_probability if len(risks) == 1 else None
        if journey.transfers == 0:
            changes = (0, 0)
        elif single_hold is not None:
            changes = (1, -single_hold)
        else:
            changes = (2, has_short_change(journey))
        good = (
            budget_rank(evaluate_budget_status(journey.price_eur, max_eur)),
            len(journey.ticket_issuers) > 1,
            changes,
        )
        price = journey.price_eur
        status = evaluate_budget_status(price, max_eur)
        slack = (deadline - arrival).total_seconds()
        ranked = replace(
            journey, arrival_margin_minutes=int(slack // 60), budget_status=status
        )
        order = (0, good, slack) if keeps_margin(ranked) else (1, -slack, good)
        ties = (journey.transfers, price if price is not None else math.inf)
        eligible.append(((*order, *ties), ranked))
    return [journey for _, journey in sorted(eligible, key=lambda row: row[0])]


def onward_backup(client, origin, destination, journey, deadline, *, direct=False):
    """The next connection after a missed train, or None. Raises RailError when the lookup fails."""
    rides = [leg for leg in journey.legs if not leg.walking]
    if not rides:
        return None
    station, missed = origin, rides[0]
    inbound_arrival = None
    for incoming, outgoing in zip(rides, rides[1:]):
        if not same_train(incoming, outgoing):
            if (
                incoming.destination_ref
                and incoming.destination_ref == outgoing.origin_ref
            ):
                station = Station(incoming.destination_ref, incoming.destination)
            else:
                return None
            missed = outgoing
            inbound_arrival = search_time(incoming.arrival or incoming.planned_arrival)
            break
    departure = search_time(missed.departure or missed.planned_departure)
    if departure is None:
        return None
    after = departure + dt.timedelta(minutes=1)
    if inbound_arrival:
        after = max(after, inbound_arrival + dt.timedelta(minutes=BOARDING_MINUTES))
    replies = client.search_journeys(
        station, destination, when=after.isoformat(), direct=direct, results=6
    )
    alternatives = []
    for reply in replies:
        leaves, arrives = search_time(reply.departure), search_time(reply.arrival)
        if (
            not reply.cancelled
            and leaves
            and arrives
            and leaves >= after
            and not misses_reported_connection(reply)
        ):
            late = deadline is not None and arrives > deadline
            short = has_short_change(score_journey(reply, None))
            alternatives.append(((late, short, arrives, -leaves.timestamp()), reply))
    if not alternatives:
        return None
    _, backup = min(alternatives, key=lambda item: item[0])
    arrives = search_time(backup.arrival)
    return {
        "from": station.name,
        "after": after.isoformat(),
        "journey": backup.to_dict(),
        "within_deadline": arrives <= deadline if deadline else None,
    }


@dataclass(frozen=True)
class SearchResult:
    origin: Station
    destination: Station
    journeys: list[Journey]
    deadline: dt.datetime | None = None
    max_eur: float | None = None
    ranked: bool = False
    backup: dict[str, Any] | None = None
    # False when the backup lookup failed. Then a missing backup says nothing about the timetable.
    backup_checked: bool = False

    def to_dict(self) -> dict[str, Any]:
        journeys = self.journeys
        payload: dict[str, Any] = {
            "origin": asdict(self.origin),
            "destination": asdict(self.destination),
            "journeys": [j.to_dict() for j in journeys],
            "best_single_transfer_index": best_single_transfer_index(journeys),
        }
        if self.deadline:
            payload["arrive_by"] = self.deadline.isoformat()
            payload["min_margin_minutes"] = MIN_MARGIN_MINUTES
        if self.ranked:
            payload.update(
                recommended_index=0 if journeys else None,
                backup=self.backup,
                backup_checked=self.backup_checked,
            )
        if self.max_eur is not None:
            payload["max_eur"] = self.max_eur
            payload["budget_status"] = journeys[0].budget_status if journeys else None
        return payload


def find_journeys(
    client,
    origin,
    destination,
    *,
    history=None,
    when=None,
    deadline=None,
    max_eur=None,
    direct=False,
    results=5,
    rank=False,
    not_before=None,
) -> SearchResult:
    """Search once and look up a backup for the first option.

    A deadline always ranks the options. `rank` also does it for a departure time.
    `not_before` leaves out options that depart earlier.
    """

    def look_up(arrive_by):
        found = client.search_journeys(
            origin,
            destination,
            when=when,
            arrive_by=arrive_by.isoformat() if arrive_by else None,
            direct=direct,
            results=results,
        )
        return [
            score_journey(journey, history)
            for journey in found
            if not not_before
            or (
                (departure := search_time(journey.departure))
                and departure >= not_before
            )
        ]

    journeys = look_up(deadline)
    ranked = rank or deadline is not None
    backup, checked = None, False
    if deadline:
        options = rank_by_deadline(journeys, deadline, max_eur)
        if not any(map(keeps_margin, options)):
            # Where trains run often, all of the first ones can be close to the deadline.
            try:
                earlier = look_up(deadline - dt.timedelta(minutes=MIN_MARGIN_MINUTES))
            except RailError:
                earlier = []
            known = {(j.departure, j.arrival, j.lines_summary) for j in journeys}
            journeys += [
                j
                for j in earlier
                if (j.departure, j.arrival, j.lines_summary) not in known
            ]
            options = rank_by_deadline(journeys, deadline, max_eur)
        journeys = options
    elif ranked:
        journeys = rank_by_arrival(journeys, max_eur)
    if ranked and journeys:
        try:
            backup = onward_backup(
                client, origin, destination, journeys[0], deadline, direct=direct
            )
            checked = True
        except RailError:
            pass
    return SearchResult(
        origin, destination, journeys, deadline, max_eur, ranked, backup, checked
    )


def run_search(args: argparse.Namespace) -> None:
    deadline = search_time(args.arrive_by)
    if args.arrive_by and (deadline is None or "T" not in args.arrive_by):
        raise RailError(
            "--arrive-by needs a full ISO date and time, such as 2026-12-05T04:50"
        )
    if args.results < 1:
        raise RailError("--results must be positive")
    if args.max_eur is not None:
        if not math.isfinite(args.max_eur) or args.max_eur < 0:
            raise RailError("--max-eur must be a nonnegative amount")
        if deadline is None:
            raise RailError("--max-eur requires --arrive-by")
    if args.fixture or args.base_url:
        client = _make_client(args.base_url, args.fixture)
    else:
        from imtakt import ImTaktClient

        client = ImTaktClient()
    origin = client.resolve_station(args.origin)
    destination = client.resolve_station(args.destination)
    with ExitStack() as stack:
        history = None
        paths = (
            (Path(args.history).expanduser(),)
            if args.history
            else (BOOSTED_HISTORY_PATH, HISTORY_PATH)
        )
        for path in paths:
            try:
                history = stack.enter_context(lookup(path))
                break
            except (sqlite3.Error, OSError, ValueError) as exc:
                if args.history:
                    raise RailError(
                        f"Cannot read transfer history {path}: {exc}"
                    ) from exc

        found = find_journeys(
            client,
            origin,
            destination,
            history=history,
            when=args.when,
            deadline=deadline,
            max_eur=args.max_eur,
            direct=args.direct,
            results=args.results,
        )
        journeys, backup = found.journeys, found.backup
        if args.json:
            print(json.dumps(found.to_dict(), indent=2))
        else:
            print(
                format_journeys_text(
                    origin, destination, journeys, max_eur=args.max_eur
                )
            )
            if deadline and journeys:
                rec_line = f"  First option recommended for arrival by {deadline:%Y-%m-%d %H:%M}"
                budget_note = format_budget_status(
                    journeys[0].budget_status, args.max_eur
                )
                if budget_note:
                    rec_line += f" ({budget_note})"
                print(f"{rec_line}.")
                if not keeps_margin(journeys[0]):
                    print(
                        f"  Small margin: no returned option arrives {MIN_MARGIN_MINUTES} min before the deadline."
                    )
                if backup:
                    alternative = backup["journey"]
                    timing = (
                        "within deadline"
                        if backup["within_deadline"]
                        else "after deadline"
                    )
                    print(
                        f"  Next backup from {backup['from']} "
                        f"{format_hhmm(alternative['departure'])} → {format_hhmm(alternative['arrival'])} "
                        f"({timing}) | {alternative['lines']}"
                    )
                elif found.backup_checked:
                    print("  Backup unavailable in the returned timetable.")
                else:
                    print("  The backup lookup failed.")
            elif deadline:
                print(
                    f"  No returned journeys meet the {deadline:%Y-%m-%d %H:%M} deadline."
                )


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        if args.command in ("search", "journey"):
            run_search(args)
            return 0

        if args.command == "punctuality":
            db_path = resolve_punctuality_db(args.db)
            target = list(args.target or [])
            if target and target[0].lower() == "ingest":
                report = ingest_punctuality_files(
                    target[1:], db_path, replace=args.replace
                )
                if args.json:
                    print(json.dumps(report, indent=2))
                else:
                    print(
                        f"Ingested {report['inserted_rows']} rows "
                        f"(skipped {report['skipped_rows']}) into {report['db_path']} "
                        f"[total: {report['total_rows']}]"
                    )
                return 0

            query_text = " ".join(
                target[1:] if target and target[0].lower() == "query" else target
            ).strip()
            stats = query_punctuality(
                db_path,
                query=query_text or None,
                station=args.station,
                train=args.train,
                threshold_min=args.threshold,
            )
            if args.json:
                print(json.dumps(stats.to_dict(), indent=2))
            else:
                print(format_punctuality_text(stats))
            return 0

        if args.command == "sparpreis-watch":
            if not args.vault:
                raise RailError(
                    "Sjel has no fare watch. Give --vault <folder> to check archived tables explicitly."
                )
            vault_path = Path(args.vault).expanduser()
            state_path = resolve_sparpreis_state(args.state)
            if args.fixture:
                client: HafasClient | None = HafasClient.from_fixture_path(args.fixture)
            elif args.dry_run:
                client = None
            else:
                base_url = resolve_journey_base_url(args.base_url)
                if base_url is None:
                    raise RailError(SPARPREIS_PROVIDER_ERROR)
                client = HafasClient(base_url=base_url)
            ref_today = dt.date.fromisoformat(args.today) if args.today else None
            results = run_sparpreis_watch(
                vault_path,
                state_path,
                client,
                today=ref_today,
                include_past=args.include_past,
                dry_run=args.dry_run,
                save_state=not args.no_save,
                notify=args.notify,
            )
            if args.json:
                print(json.dumps({"watches": [r.to_dict() for r in results]}, indent=2))
            else:
                print(format_sparpreis_text(results))
            return 0

        if args.command == "commute":
            import commute as commute_mod

            state_dir = resolve_state_dir(args.state_dir)
            db_path = commute_mod.resolve_commute_db(state_dir)
            if args.action == "stats":
                stats = commute_mod.query_commute_stats(db_path, days=args.days)
                if args.json:
                    print(json.dumps({"days": args.days, "corridors": stats}, indent=2))
                elif not stats:
                    print(
                        "No commute samples recorded yet. Run `rail commute log` to start building empirical P90 stats."
                    )
                else:
                    for row in stats:
                        print(
                            f"{row['corridor_name']} ({row['direction']}): "
                            f"n={row['samples']}, median +{row['median_delay_min']}m, "
                            f"P90 delay +{row['p90_delay_min']}m, "
                            f"P90 travel {row['p90_travel_min'] or '-'}m, "
                            f"transfer conf {row['avg_transfer_confidence_pct']}%, "
                            f"cancel {row['cancel_rate_pct']}%"
                        )
                return 0

            client = _make_client(args.base_url, args.fixture)
            report = commute_mod.evaluate_commute(
                client,
                reverse=args.reverse,
                when=args.when,
                state_dir=state_dir,
                http_get_json=None if args.fixture else default_http_get_json,
            )
            commute_mod.write_commute_latest(
                commute_mod.resolve_commute_latest(state_dir), report
            )
            if args.action == "log":
                commute_mod.record_commute_report(db_path, report)
            if args.notify:
                send_macos_notification("Sjel Commute", report.headline)
            if args.json:
                print(json.dumps(report.to_dict(), indent=2))
            else:
                print(commute_mod.format_commute_text(report))
            return 0

        if args.command in ("reliable", "go"):
            import reliable as rel_mod

            vault_path = Path(args.vault).expanduser() if args.vault else None
            db_path = resolve_punctuality_db(args.db)
            client = _make_client(args.base_url, args.fixture)
            origin_query = args.origin
            if args.from_coords:
                origin_query = rel_mod.resolve_nearest_station(
                    args.from_coords, client
                ).id
            if not origin_query:
                raise RailError("Provide either --from or --from-coords")
            plan = rel_mod.search_reliable_routes(
                client,
                origin_query,
                args.destination,
                when=args.when,
                arrive_by=args.arrive_by,
                confidence_target=args.confidence,
                vault_path=vault_path,
                punctuality_db=db_path,
                road_congestion=args.road_factor,
            )
            if args.json:
                print(json.dumps(plan.to_dict(), indent=2))
            else:
                print(rel_mod.format_reliable_text(plan))
            return 0

        if args.command == "bailout":
            import reliable as rel_mod

            vault_path = Path(args.vault).expanduser() if args.vault else None
            db_path = resolve_punctuality_db(args.db)
            client = _make_client(args.base_url, args.fixture)
            fallback = rel_mod.search_reliable_routes(
                client,
                args.origin,
                args.destination,
                vault_path=vault_path,
                punctuality_db=db_path,
            )
            decision = rel_mod.evaluate_bailout(
                args.gap, args.delay, fallback_plan=fallback
            )
            if args.json:
                print(json.dumps(decision, indent=2))
            else:
                print(decision["action"])
            return 0

        if args.command == "record-trip":
            import commute as commute_mod
            import reliable as rel_mod

            db_path = commute_mod.resolve_commute_db(resolve_state_dir(args.state_dir))
            entry = rel_mod.record_personal_trip(
                db_path,
                origin=args.origin,
                destination=args.destination,
                planned_min=args.planned,
                actual_min=args.actual,
                missed_transfer=args.missed,
            )
            bias = rel_mod.personal_calibration_bias(db_path)
            entry["personal_p90_overrun_min"] = bias
            if args.json:
                print(json.dumps(entry, indent=2))
            else:
                extra = (
                    f" (personal P90 overrun: +{bias}m)"
                    if bias is not None
                    else " (need 5+ trips for calibration)"
                )
                print(
                    f"Recorded {entry['origin']} → {entry['destination']}: "
                    f"planned {entry['planned_min']}m, actual {entry['actual_min']}m "
                    f"({entry['delta_min']:+d}m){extra}"
                )
            return 0

        if args.command == "trip":
            import tickets as tickets_mod

            if args.trip_action == "list":
                trips = (
                    tickets_mod.list_vault_trips(Path(args.vault).expanduser())
                    if args.vault
                    else app_trips()
                )
                if args.json:
                    print(json.dumps({"trips": trips}, indent=2))
                elif not trips:
                    print(
                        "No archived trip notes." if args.vault else "No trips in Sjel."
                    )
                elif not args.vault:
                    for t in trips:
                        print(f"{t['title']} ({t['id']})")
                else:
                    for t in trips:
                        print(
                            f"{t['name']} ({t['confirmed_trains']} confirmed train legs)"
                        )
                return 0

            if args.trip_action == "new" or args.write or args.trip:
                raise RailError(TRIPS_MOVED)

            if args.trip_action == "import":
                raw = (
                    sys.stdin.read()
                    if (not args.source or args.source == "-")
                    else Path(args.source)
                    .expanduser()
                    .read_text(encoding="utf-8", errors="ignore")
                )
                legs = []
                if args.from_mail:
                    for chunk in tickets_mod.extract_text_from_gmail_json(raw):
                        legs.extend(tickets_mod.parse_ticket_text(chunk))
                else:
                    legs = tickets_mod.parse_ticket_text(raw)
                if args.json:
                    print(
                        json.dumps({"legs": [leg.to_dict() for leg in legs]}, indent=2)
                    )
                    return 0
                if not legs:
                    print("No confirmed train legs found in input.", file=sys.stderr)
                    return 1
                print(tickets_mod.TRAIN_TABLE_HEADER)
                print(tickets_mod.TRAIN_TABLE_SEP)
                for leg in legs:
                    print(leg.to_markdown_row())
                return 0

        parser.error(f"Unknown command: {args.command}")
        return 2
    except RailError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.modules.setdefault("rail", sys.modules[__name__])
    raise SystemExit(main())
