"""Regression coverage for planned-time risk in the Rail search entry point."""

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import json
import sqlite3

import rail
from connection_risk import Distribution, StopEvent, connection_hold, estimate_transfer


def make_leg(origin, destination, planned_departure, planned_arrival, number, trip_id):
    return {
        "origin": {"id": origin, "name": f"Station {origin}"},
        "destination": {"id": destination, "name": f"Station {destination}"},
        "plannedDeparture": f"2027-01-05T{planned_departure}:00+00:00",
        "plannedArrival": f"2027-01-05T{planned_arrival}:00+00:00",
        "line": {"name": "RE 1", "productName": "RE", "fahrtNr": number},
        "tripId": trip_id,
    }


def test_run_search_uses_the_planned_transfer(tmp_path, capsys):
    before = make_leg("8000001", "08000002", "08:00", "09:00", "00017226", "a")
    after = make_leg("8000002", "8000003", "09:12", "10:00", "17227", "b")
    before["arrival"] = "2027-01-05T09:09:00+00:00"
    after["departure"] = "2027-01-05T09:20:00+00:00"
    later = make_leg("8000002", "8000003", "09:18", "10:10", "17227", "c")
    payload = {
        "routes": {
            "8000001->8000003": {
                "journeys": [
                    {"legs": [before, after], "price": {"amount": 60}},
                    {"legs": [before, later], "price": {"amount": 60}},
                ]
            },
            "8000001->8000002": {
                "journeys": [{"legs": [before], "price": {"amount": 20}}]
            },
            "8000002->8000003": {
                "journeys": [{"legs": [after], "price": {"amount": 30}}]
            },
        }
    }
    fixture = tmp_path / "journeys.json"
    fixture.write_text(json.dumps(payload))
    history = tmp_path / "history.sqlite"
    with sqlite3.connect(history) as db:
        db.executescript(
            """
            PRAGMA user_version=1;
            CREATE TABLE distributions (
                level, event, eva, kind, number, hour, weekday, cancelled, bins
            );
            INSERT INTO distributions VALUES
                (1, 'arrival', 8000002, 'RE', '17226', 10, 2, 2, '[[0,4],[9,4]]'),
                (1, 'departure', 8000002, 'RE', '17227', 10, 2, 2, '[[0,4],[5,4]]');
            """
        )
    args = [
        "search",
        "--from",
        "8000001",
        "--to",
        "8000003",
        "--fixture",
        str(fixture),
        "--history",
        str(history),
    ]
    assert rail.main([*args, "--json"]) == 0
    search = json.loads(capsys.readouterr().out)
    journey, _ = search["journeys"]
    assert search["best_single_transfer_index"] == 1
    (estimate,) = journey["transfer_risks"]
    assert estimate["status"] == "estimated"
    assert estimate["hold_probability"] == 0.48
    assert estimate["planned_gap_minutes"] == 12


def test_transfer_probability_keeps_cancellations_and_early_departures():
    arriving = Distribution(((-1, 2), (0, 1), (3, 2)), cancelled=1)
    departing = Distribution(((-2, 2), (0, 2), (6, 1)), cancelled=1)
    assert connection_hold(arriving, departing, 0) == 11 / 36


def test_transfer_without_comparable_schedule_is_unknown():
    arrival = StopEvent(8000002, "2027-01-05T09:00:00+01:00", "RE", "17226", False)
    different_eva = StopEvent(
        8000003, "2027-01-05T09:10:00+01:00", "RE", "17227", False
    )
    risk = estimate_transfer(None, "Station", arrival, different_eva)
    assert risk.status == "station_or_walk"
    assert risk.hold_probability is None

    invalid_gap = StopEvent(8000002, "2027-01-05T09:04:00+01:00", "RE", "17227", False)
    risk = estimate_transfer(None, "Station", arrival, invalid_gap)
    assert risk.status == "outside_evaluated_gap"
    assert risk.hold_probability is None

    cancelled = StopEvent(8000002, None, "RE", "17227", True)
    risk = estimate_transfer(None, "Station", arrival, cancelled)
    assert risk.status == "cancelled"
    assert risk.hold_probability == 0


def test_replacement_bus_does_not_inherit_the_train_distribution():
    before = make_leg("8000001", "8000002", "08:00", "09:00", "17226", "a")
    after = make_leg("8000002", "8000003", "09:12", "10:00", "17227", "b")
    after["line"].update(product="bus", productName="Bus")
    (journey,) = rail.parse_hafas_journeys({"journeys": [{"legs": [before, after]}]})
    (risk,) = rail.score_journey(journey, None).transfer_risks
    assert risk.status == "unsupported_service"


def test_deadline_search_returns_quoted_options_and_backup(tmp_path, capsys):
    def option(start, end, number, euro, *, cancelled=False):
        leg = make_leg("8000001", "8000002", start, end, number, number)
        leg["cancelled"] = cancelled
        return {"legs": [leg], "price": {"amount": euro, "fareName": "Sparpreis"}}

    fixture = tmp_path / "journeys.json"
    fixture.write_text(
        json.dumps(
            {
                "journeys": [
                    option("07:30", "09:20", "101", 60),
                    option("08:00", "09:30", "102", 30),
                    option("08:10", "09:45", "103", 35),
                    option("08:11", "09:40", "104", 10, cancelled=True),
                    option("08:12", "10:30", "105", 10),
                ]
            }
        )
    )
    assert (
        rail.main(
            [
                "search",
                "--from",
                "8000001",
                "--to",
                "8000002",
                "--fixture",
                str(fixture),
                "--arrive-by",
                "2027-01-05T11:00",
                "--max-eur",
                "40",
                "--json",
            ]
        )
        == 0
    )
    result = json.loads(capsys.readouterr().out)
    assert result["recommended_index"] == 0
    assert [j["price_eur"] for j in result["journeys"]] == [30, 60, 35]
    assert result["journeys"][0]["fare_name"] == "Sparpreis"
    assert result["backup"]["journey"]["price_eur"] == 35
    assert result["backup"]["within_deadline"]


def test_imtakt_adapter_uses_local_times_and_ignores_hint_prices():
    from imtakt import ImTaktClient

    def request(url, *, data=None):
        assert data["arrive"] == "2027-01-05T11:00:00+01:00"
        return {
            "journeys": [
                {
                    "transfers": 0,
                    "offer": {
                        "bookingUrl": "https://www.bahn.de/buchung/fahrplan/suche?hza=A",
                        "price": {"amount": 20, "currency": "EUR", "source": "hint"},
                    },
                    "legs": [
                        {
                            "origin": {"name": "Bonn"},
                            "destination": {"name": "Köln"},
                            "line": {"name": "RB26", "mode": "rail"},
                            "plannedDeparture": "2027-01-05T09:00:00Z",
                            "plannedArrival": "2027-01-05T09:30:00Z",
                        }
                    ],
                }
            ]
        }

    client = ImTaktClient(request)
    (journey,) = client.search_journeys(
        rail.Station("a", "Bonn"),
        rail.Station("b", "Köln"),
        arrive_by="2027-01-05T11:00:00+01:00",
    )
    assert journey.departure == "2027-01-05T10:00:00+01:00"
    assert journey.price_eur is None
    assert "hza=D" in journey.booking_url


def test_backup_waits_for_the_reported_inbound_arrival():
    first = make_leg("8000001", "8000002", "08:00", "09:50", "1", "a")
    first["arrival"] = "2027-01-05T10:10:00+00:00"
    missed = make_leg("8000002", "8000003", "10:00", "10:30", "2", "b")
    too_early = make_leg("8000002", "8000003", "10:11", "10:45", "3", "c")
    reachable = make_leg("8000002", "8000003", "10:18", "10:55", "4", "d")

    class Client:
        def search_journeys(self, origin, destination, *, when, direct, results):
            assert origin.id == "8000002"
            assert when == "2027-01-05T10:15:00+00:00"
            return rail.parse_hafas_journeys(
                {"journeys": [{"legs": [too_early]}, {"legs": [reachable]}]}
            )

    (journey,) = rail.parse_hafas_journeys({"journeys": [{"legs": [first, missed]}]})
    backup = rail.onward_backup(
        Client(),
        rail.Station("8000001", "Origin"),
        rail.Station("8000003", "Destination"),
        journey,
        rail.search_time("2027-01-05T12:00:00+01:00"),
    )
    assert backup["journey"]["departure"] == "2027-01-05T10:18:00+00:00"
    assert backup["within_deadline"]


def test_deadline_ranking_excludes_a_known_missed_connection():
    first = make_leg("8000001", "8000002", "08:00", "09:50", "1", "a")
    first["arrival"] = "2027-01-05T10:10:00+00:00"
    missed = make_leg("8000002", "8000003", "10:00", "10:30", "2", "b")
    (journey,) = rail.parse_hafas_journeys({"journeys": [{"legs": [first, missed]}]})
    assert (
        rail.rank_by_deadline(
            [journey], rail.search_time("2027-01-05T12:00+01:00"), None
        )
        == []
    )
