"""Adapter for Transitous (https://transitous.org/api/), a free public transport service run by volunteers.

Keep requests few and link SOURCES_URL. A request holds stations and a time, nothing about the traveller.
"""

import datetime as dt
import re
from urllib.parse import urlencode
from zoneinfo import ZoneInfo

from connection_risk import station_number
from rail import (
    RailError,
    Station,
    default_http_get_json,
    parse_hafas_journeys,
    parse_iso_datetime,
    search_time,
)

BASE_URL = "https://api.transitous.org/api"
SOURCES_URL = "https://transitous.org/sources/"
RAIL_MODES = "RAIL,SUBURBAN,SUBWAY,TRAM"
PRODUCTS = {
    "HIGHSPEED_RAIL": "nationalExpress",
    "LONG_DISTANCE": "national",
    "NIGHT_RAIL": "national",
    "REGIONAL_FAST_RAIL": "regionalExp",
    "REGIONAL_RAIL": "regional",
    "SUBURBAN": "suburban",
    "SUBWAY": "subway",
    "TRAM": "tram",
    "BUS": "bus",
    "COACH": "bus",
    "FERRY": "ferry",
    "AIRPLANE": "plane",
    "ODM": "taxi",
}


class TransitousClient:
    def __init__(self, http_json=default_http_get_json):
        self.http_json = http_json
        self._stations = {}

    def _get(self, path, **query):
        return self.http_json(f"{BASE_URL}/{path}?{urlencode(query)}")

    def resolve_station(self, name):
        key = name.strip().lower()
        if key not in self._stations:
            if station_number(name):
                raise RailError(
                    "Use the station name, or pass --base-url for HAFAS EVA lookup"
                )
            self._stations[key] = self._first_station(
                self._get("v1/geocode", text=name.strip(), type="STOP"), name
            )
        return self._stations[key]

    def nearest_station(self, latitude, longitude):
        place = f"{latitude},{longitude}"
        station = self._first_station(
            self._get("v1/reverse-geocode", place=place, type="STOP"), place
        )
        self._stations[station.id.lower()] = station
        return station

    @staticmethod
    def _first_station(payload, query):
        for entry in payload if isinstance(payload, list) else []:
            if entry.get("id"):
                return Station(str(entry["id"]), str(entry.get("name") or query))
        raise RailError(f"No station found for {query!r}")

    def _stop_id(self, station):
        """Transitous has no EVA numbers, so a station with one is looked up by name."""
        if station_number(station.id):
            return self.resolve_station(station.name).id
        return station.id

    def search_journeys(
        self,
        origin,
        destination,
        *,
        when=None,
        arrive_by=None,
        direct=False,
        results=5,
        via=None,
        rail_only=False,
    ):
        query = {
            "fromPlace": self._stop_id(origin),
            "toPlace": self._stop_id(destination),
            "numItineraries": max(1, results),
        }
        if time := search_time(arrive_by or when):
            query["time"] = time.astimezone(dt.timezone.utc).strftime(
                "%Y-%m-%dT%H:%M:%SZ"
            )
        if arrive_by:
            query["arriveBy"] = "true"
        if direct:
            query["maxTransfers"] = 0
        if via:
            query["via"] = self._stop_id(via)
            query["viaMinimumStay"] = 0
        if rail_only:
            query["transitModes"] = RAIL_MODES
        payload = self._get("v5/plan", **query)
        if not isinstance(payload, dict) or not isinstance(
            payload.get("itineraries"), list
        ):
            raise RailError("Unexpected Transitous journey response")
        return parse_hafas_journeys(
            {
                "journeys": [
                    {"legs": [adapt_leg(leg) for leg in item.get("legs", [])]}
                    for item in payload["itineraries"][:results]
                ]
            }
        )

    def departures(self, station, results=30):
        payload = self._get("v5/stoptimes", stopId=self._stop_id(station), n=results)
        return {
            "departures": [
                {
                    "line": {"name": entry.get("routeShortName") or line_name(entry)},
                    "delay": delay_seconds(entry, entry["place"], "departure"),
                    "cancelled": is_cancelled(entry, entry["place"]),
                }
                for entry in payload.get("stopTimes", [])
            ]
        }


def line_name(ride):
    """ "RB27 (10869)" is line RB27. The number in brackets is the run."""
    name = ride.get("displayName") or ride.get("routeShortName") or ""
    return re.sub(r"\s*\(\d+\)$", "", name)


def is_cancelled(ride, *stops):
    return bool(
        ride.get("cancelled")
        or ride.get("tripCancelled")
        or any(stop.get("cancelled") for stop in stops)
    )


def delay_seconds(ride, stop, event):
    """None without live data, so a plan never looks like a punctual train."""
    live = parse_iso_datetime(stop.get(event))
    planned = parse_iso_datetime(stop.get(f"scheduled{event.capitalize()}"))
    if not ride.get("realTime") or live is None or planned is None:
        return None
    return (live - planned).total_seconds()


def local_time(value, zone):
    parsed = parse_iso_datetime(value)
    return parsed and parsed.astimezone(ZoneInfo(zone or "Europe/Berlin")).isoformat()


def adapt_leg(leg):
    start, end = leg["from"], leg["to"]
    mode = leg.get("mode")
    walking = mode == "WALK"
    run = re.search(r"\d+$", leg.get("tripShortName") or "")
    return {
        "origin": {"id": start.get("stopId"), "name": start.get("name")},
        "destination": {"id": end.get("stopId"), "name": end.get("name")},
        "departure": local_time(leg.get("startTime"), start.get("tz")),
        "arrival": local_time(leg.get("endTime"), end.get("tz")),
        "plannedDeparture": local_time(leg.get("scheduledStartTime"), start.get("tz")),
        "plannedArrival": local_time(leg.get("scheduledEndTime"), end.get("tz")),
        "departureDelay": delay_seconds(leg, start, "departure"),
        "arrivalDelay": delay_seconds(leg, end, "arrival"),
        "walking": walking,
        "cancelled": is_cancelled(leg, start, end),
        "tripId": leg.get("tripId"),
        "line": None
        if walking
        else {
            "name": line_name(leg),
            "product": PRODUCTS.get(mode, str(mode or "").lower()),
            "fahrtNr": run[0] if run else "",
        },
    }
