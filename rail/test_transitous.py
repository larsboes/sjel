import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

import _test_home  # noqa: F401
import commute
import rail
import reliable
import transitous


def stop(name, planned, live=None, event="departure"):
    return {
        "name": name,
        "stopId": f"x_{name}",
        "tz": "Europe/Berlin",
        event: live or planned,
        f"scheduled{event.capitalize()}": planned,
    }


RIDE = {
    "mode": "REGIONAL_RAIL",
    "realTime": True,
    "displayName": "RB27 (10869)",
    "tripShortName": "010869",
    "tripId": "t1",
    "startTime": "2027-01-22T07:07:00Z",
    "scheduledStartTime": "2027-01-22T07:00:00Z",
    "endTime": "2027-01-22T07:30:00Z",
    "scheduledEndTime": "2027-01-22T07:30:00Z",
    "from": stop("West Central", "2027-01-22T07:00:00Z", "2027-01-22T07:07:00Z"),
    "to": stop("East Park", "2027-01-22T07:30:00Z", event="arrival"),
}


class Service:
    def __init__(self, fail_plan=False):
        self.calls = []
        self.fail_plan = fail_plan

    def __call__(self, url):
        parts = urlsplit(url)
        query = {key: value[0] for key, value in parse_qs(parts.query).items()}
        self.calls.append((parts.path.removeprefix("/api/"), query))
        if "geocode" in parts.path:
            name = query.get("text", "Near Stop")
            return [{"id": f"x_{name}", "name": name}]
        if "plan" in parts.path:
            if self.fail_plan:
                raise rail.RailError("service is down")
            return {"itineraries": [{"legs": [RIDE]}]}
        return {
            "stopTimes": [
                {"routeShortName": "RE5", "realTime": True, "place": RIDE["from"]},
                {"routeShortName": "RB48", "realTime": False, "place": RIDE["from"]},
            ]
        }

    def plans(self):
        return [query for path, query in self.calls if path == "v5/plan"]


class TransitousTests(unittest.TestCase):
    def test_a_ride_keeps_local_time_line_and_live_delay(self):
        client = transitous.TransitousClient(Service())
        (journey,) = client.search_journeys(
            rail.Station("8000001", "West Central"), rail.Station("x_e", "East Park")
        )
        (leg,) = journey.legs
        self.assertEqual(leg.departure, "2027-01-22T08:07:00+01:00")
        self.assertEqual(leg.planned_departure, "2027-01-22T08:00:00+01:00")
        self.assertEqual((leg.line_name, leg.product), ("RB27", "regional"))
        self.assertEqual((leg.departure_delay_min, leg.arrival_delay_min), (7, 0))
        self.assertEqual((leg.train_type, leg.train_number), ("RB", "10869"))

    def test_no_live_data_is_not_a_punctual_train(self):
        leg = transitous.adapt_leg({**RIDE, "realTime": False})
        self.assertIsNone(leg["departureDelay"])

    def test_options_reach_the_service_and_eva_numbers_do_not(self):
        service = Service()
        transitous.TransitousClient(service).search_journeys(
            rail.Station("8000001", "West Central"),
            rail.Station("8000002", "East Park"),
            arrive_by="2027-01-22T09:00",
            direct=True,
            rail_only=True,
            via=rail.Station("8000003", "Middle"),
        )
        (plan,) = service.plans()
        self.assertEqual(plan["fromPlace"], "x_West Central")
        self.assertEqual(plan["via"], "x_Middle")
        self.assertEqual(plan["time"], "2027-01-22T08:00:00Z")
        self.assertEqual((plan["arriveBy"], plan["maxTransfers"]), ("true", "0"))
        self.assertNotIn("BUS", plan["transitModes"])

    def test_upstream_delay_comes_from_live_departures_only(self):
        signals = commute.fetch_upstream_delays(
            transitous.TransitousClient(Service()),
            "8000085",
            "West Central",
            ("RE 5", "RB 48"),
        )
        self.assertEqual({s.line: s.delay_min for s in signals}, {"RE5": 7, "RB48": 0})

    def test_a_failed_lookup_is_reported_as_failed(self):
        with patch.object(
            commute, "CONFIG", Path(__file__).with_name("config.example.json")
        ):
            report = commute.evaluate_commute(
                transitous.TransitousClient(Service(fail_plan=True)),
                road_status_override=commute.RoadStatus("A5", False, 0, 0, 1.0),
            )
        self.assertEqual(len(report.corridors), 3)
        self.assertIsNone(report.recommended_id)
        for corridor in report.corridors:
            self.assertEqual(corridor.reasons, ("Lookup failed: service is down",))

    def test_reliable_searches_up_to_the_deadline(self):
        service = Service()
        client = transitous.TransitousClient(service)
        origin = reliable.resolve_nearest_station("50.0,7.0", client)
        plan = reliable.search_reliable_routes(
            client, origin.id, "East Park", arrive_by="2027-01-22T09:00:00+01:00"
        )
        self.assertEqual(len(plan.journeys), 1)
        everything, rail_only = service.plans()
        self.assertEqual(everything["fromPlace"], "x_Near Stop")
        self.assertEqual(everything["time"], "2027-01-22T08:00:00Z")
        self.assertEqual(everything["arriveBy"], "true")
        self.assertIn("transitModes", rail_only)


if __name__ == "__main__":
    unittest.main()
