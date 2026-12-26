"""Adapter for ImTakt's documented public timetable API."""

from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit
from zoneinfo import ZoneInfo

from connection_risk import station_number
from rail import (
    RailError,
    Station,
    StationNotFound,
    default_http_get_json,
    parse_hafas_journeys,
    parse_iso_datetime,
)

BASE_URL = "https://api.imtakt.dev"


class ImTaktClient:
    """`station_numbers` looks up the EVA number of each change, one request per station.

    Only the transfer history needs it.
    """

    def __init__(self, http_json=default_http_get_json, *, station_numbers=True):
        self.http_json = http_json
        self.station_numbers = station_numbers
        self.evas = {}

    def find_stations(self, query, limit=8):
        """Railway stations that match a name while it is typed. The provider forgives typos."""
        payload = self.http_json(
            f"{BASE_URL}/v1/find", data={"query": query, "limit": limit, "typing": True}
        )
        matches = payload.get("matches") if isinstance(payload, dict) else None
        if not isinstance(matches, list):
            raise RailError("Unexpected ImTakt station response")
        found = {}
        for match in matches:
            if (
                isinstance(match, dict)
                and "rail" in (match.get("modes") or ())
                and isinstance(match.get("stopId"), str)
                and isinstance(match.get("name"), str)
            ):
                found.setdefault(
                    match["stopId"], Station(match["stopId"], match["name"])
                )
        return list(found.values())

    def resolve_station(self, name):
        if station_number(name):
            raise StationNotFound(
                "Use the station name for ImTakt or pass --base-url for HAFAS EVA lookup"
            )
        payload = self.http_json(
            f"{BASE_URL}/v1/find", data={"query": name, "limit": 1}
        )
        match = payload.get("best") or {}
        if not match.get("stopId") or match.get("confidence", 0) <= 0.5:
            raise StationNotFound(f"No confident ImTakt match for {name!r}")
        return Station(
            match["stopId"], match.get("stationName") or match.get("name") or name
        )

    def transfer_eva(self, stop_id):
        if stop_id not in self.evas:
            try:
                payload = self.http_json(f"{BASE_URL}/v1/stations/{stop_id}/info")
                numbers = {station_number(value) for value in payload.get("eva", [])}
                numbers.discard(None)
                eva = (
                    next(iter(numbers))
                    if payload.get("stopId") == stop_id and len(numbers) == 1
                    else None
                )
            except RailError:
                eva = None
            self.evas[stop_id] = eva
        return self.evas[stop_id]

    def search_journeys(
        self, origin, destination, *, when=None, arrive_by=None, direct=False, results=5
    ):
        body = {
            "fromId": origin.id,
            "toId": destination.id,
            "view": "full",
            "limit": 30 if direct else min(30, max(1, results)),
        }
        if arrive_by:
            body["arrive"] = arrive_by
        elif when:
            body["at"] = when
        response = self.http_json(f"{BASE_URL}/v1/plan", data=body)
        raw_journeys = response.get("journeys")
        if not isinstance(raw_journeys, list):
            raise RailError("Unexpected ImTakt journey response")
        if direct:
            raw_journeys = [
                journey for journey in raw_journeys if journey.get("transfers") == 0
            ]
        # The provider sorts by time. With a deadline the last ones are close to it.
        chosen = raw_journeys[-results:] if arrive_by else raw_journeys[:results]
        return parse_hafas_journeys(
            {"journeys": [self.as_fptf(journey) for journey in chosen]}
        )

    def as_fptf(self, journey):
        legs = journey.get("legs", [])
        rides = [leg for leg in legs if leg.get("line", {}).get("mode") != "walk"]
        stations = {}
        for incoming, outgoing in zip(rides, rides[1:]) if self.station_numbers else ():
            arrival = parent_id(incoming["destination"])
            departure = parent_id(outgoing["origin"])
            if (
                arrival
                and arrival == departure
                and all(
                    leg["line"].get("mode") == "rail" for leg in (incoming, outgoing)
                )
            ):
                stations[arrival] = self.transfer_eva(arrival)
        offer = journey.get("offer") or {}
        price = offer.get("price") or {}
        return {
            "legs": [adapt_leg(leg, stations) for leg in legs],
            "bookingUrl": departure_link(offer.get("bookingUrl"), legs),
            "price": price if price.get("source") == "retailer" else None,
        }


def departure_link(url, legs):
    if not url or not legs:
        return None
    parts = urlsplit(url)
    if parts.scheme != "https":
        return None
    departure = local_time(legs[0].get("plannedDeparture"))
    if parts.hostname != "www.bahn.de" or not departure:
        return url
    params = dict(parse_qsl(parts.query, keep_blank_values=True))
    params.update(hd=departure[:19], hza="D", ar="false")
    return urlunsplit(parts._replace(query=urlencode(params)))


def parent_id(stop):
    return stop.get("parentStopId") or stop.get("id")


def local_time(value):
    time = parse_iso_datetime(value)
    return (
        time.astimezone(ZoneInfo("Europe/Berlin")).isoformat()
        if time and time.tzinfo
        else value
    )


def adapt_leg(leg, stations):
    def stop(name):
        raw = leg[name]
        ref = parent_id(raw)
        return {"name": raw.get("name"), "id": stations.get(ref), "providerId": ref}

    line = leg.get("line") or {}
    mode = line.get("mode")
    history = leg.get("history") or {}
    matches = {
        event.get("train")
        for event in history.values()
        if event.get("scope") == "train"
    }
    matches.discard(None)
    label = next(iter(matches)).split() if len(matches) == 1 else []
    departure = local_time(leg.get("departure"))
    arrival = local_time(leg.get("arrival"))
    planned_departure = local_time(leg.get("plannedDeparture"))
    planned_arrival = local_time(leg.get("plannedArrival"))
    origin, destination = stop("origin"), stop("destination")
    wait = (
        mode == "walk"
        and origin["providerId"]
        and origin["providerId"] == destination["providerId"]
        and planned_departure
        and planned_departure == planned_arrival
    )
    return {
        "origin": origin,
        "destination": destination,
        "departure": departure,
        "arrival": arrival,
        "plannedDeparture": planned_departure,
        "plannedArrival": planned_arrival,
        "walking": mode == "walk",
        "transfer": bool(wait),
        "cancelled": leg.get("cancelled", False),
        "tripId": leg.get("runId"),
        "line": {
            "name": line.get("name"),
            "mode": mode,
            "operator": line.get("operator"),
            "productName": label[0] if len(label) == 2 else None,
            "fahrtNr": label[1] if len(label) == 2 else None,
        },
    }
