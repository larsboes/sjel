"""Offline unit tests for rail/commute.py."""

from __future__ import annotations

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import datetime as dt
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import commute
import rail

EXAMPLE = Path(__file__).resolve().parent / "config.example.json"


def _leg(
    origin: str,
    dest: str,
    dep: str,
    arr: str,
    line: str,
    product: str,
    dep_delay: int = 0,
    arr_delay: int = 0,
    cancelled: bool = False,
) -> rail.JourneyLeg:
    return rail.JourneyLeg(
        origin=origin,
        destination=dest,
        departure=dep,
        arrival=arr,
        line_name=line,
        product=product,
        walking=False,
        cancelled=cancelled,
        departure_delay_min=dep_delay,
        arrival_delay_min=arr_delay,
    )


def _journey(legs: list[rail.JourneyLeg], duration_min: int) -> rail.Journey:
    return rail.Journey(
        origin=legs[0].origin,
        destination=legs[-1].destination,
        departure=legs[0].departure,
        arrival=legs[-1].arrival,
        duration_min=duration_min,
        transfers=max(0, len(legs) - 1),
        price_eur=None,
        currency=None,
        legs=tuple(legs),
    )


class TestCommuteResilience(unittest.TestCase):
    def test_config_sets_the_corridors_and_the_evening_direction(self) -> None:
        with patch.object(commute, "CONFIG", EXAMPLE):
            first, direct, _ = commute.load_corridors()
            self.assertEqual(commute.load_road_watch().highway, "A5")
        evening = first.reversed()
        self.assertEqual(evening.origin_name, "Heidelberg Hbf")
        self.assertEqual(evening.upstream_station_name, "Karlsruhe Hbf")
        self.assertIsNone(direct.reversed().upstream_station_id)

    def test_missing_or_broken_config_names_the_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / "rail.json"
            with patch.object(commute, "CONFIG", config):
                with self.assertRaisesRegex(rail.RailError, "rail.json. Copy"):
                    commute.evaluate_commute(object())
                self.assertEqual(commute.load_road_watch(), commute.RoadWatch())
                config.write_text('{"commute": {"corridors": [{"id": "a"}]}}')
                with self.assertRaisesRegex(rail.RailError, "commute.corridors"):
                    commute.load_corridors()
                config.write_text("{")
                with self.assertRaisesRegex(rail.RailError, "cannot read"):
                    commute.load_config()

    def test_road_closure_and_rush_hour(self) -> None:
        closures = {
            "closure": [
                {
                    "title": "A5 | Vollsperrung Examplebrücke",
                    "subtitle": "AK Nord bis AD Ost",
                    "description": ["Brücke voll gesperrt"],
                }
            ]
        }
        morning_rush = dt.datetime(2026, 11, 30, 8, 15)
        watch = commute.RoadWatch("A5", "Example bridge", ("examplebrücke",))
        status = commute.parse_road_payloads(
            closures, {"warning": []}, now=morning_rush, highway="A5", watch=watch
        )
        self.assertEqual(status.label, "A5 Example bridge")
        self.assertTrue(status.road_closed)
        self.assertEqual(status.closure_count, 1)
        self.assertGreaterEqual(status.congestion_factor, 2.5)

        off_peak = dt.datetime(2026, 11, 30, 13, 0)
        clear = commute.parse_road_payloads(
            {"closure": []}, {"warning": []}, now=off_peak, highway="A5", watch=watch
        )
        self.assertFalse(clear.road_closed)
        self.assertEqual(clear.congestion_factor, 1.0)

    def test_exclusive_track_classification(self) -> None:
        self.assertTrue(commute.is_exclusive_track_leg("suburban", "S 9"))
        self.assertTrue(commute.is_exclusive_track_leg("tram", "U 6"))
        self.assertTrue(commute.is_exclusive_track_leg("regional", "RE 3"))
        self.assertFalse(commute.is_exclusive_track_leg("bus", "Bus 60"))
        self.assertFalse(commute.is_exclusive_track_leg("regional", "SEV RE1"))

    def test_upstream_departure_parsing(self) -> None:
        payload = {
            "departures": [
                {"line": {"name": "RE 1"}, "delay": 840, "cancelled": False},
                {"line": {"name": "ICE 10"}, "delay": 1800, "cancelled": False},
                {"line": {"name": "RB 2"}, "delay": 240, "cancelled": False},
            ]
        }
        signals = commute.parse_upstream_departures(
            payload, "Mainz Hbf", ("RE 1", "RB 2")
        )
        self.assertEqual(len(signals), 2)
        self.assertEqual(signals[0].line, "RE 1")
        self.assertEqual(signals[0].delay_min, 14)

    def test_corridor_c_beats_degraded_corridor_a_on_p90(self) -> None:
        road = commute.RoadStatus(
            highway="A5",
            road_closed=True,
            closure_count=1,
            warning_count=2,
            congestion_factor=2.6,
            headlines=("Closure: Example bridge",),
        )
        # Corridor A: shorter scheduled (52m), but RE1 + Bus 60 with tight 5m transfer + upstream +12m
        j_a = _journey(
            [
                _leg(
                    "Frankfurt(Main)Hbf",
                    "Mannheim Hbf",
                    "2026-11-30T08:00:00+01:00",
                    "2026-11-30T08:25:00+01:00",
                    "RE 1",
                    "regional",
                    2,
                    2,
                ),
                _leg(
                    "Mannheim Hbf",
                    "Heidelberg Hbf",
                    "2026-11-30T08:30:00+01:00",
                    "2026-11-30T08:52:00+01:00",
                    "Bus 60",
                    "bus",
                    0,
                    0,
                ),
            ],
            duration_min=52,
        )
        # Corridor C: slightly longer scheduled (64m), dedicated S9 + Tram 6 with comfortable 10m transfer
        j_c = _journey(
            [
                _leg(
                    "Frankfurt(Main)Hbf",
                    "Darmstadt Hbf",
                    "2026-11-30T08:00:00+01:00",
                    "2026-11-30T08:26:00+01:00",
                    "S 9",
                    "suburban",
                    0,
                    0,
                ),
                _leg(
                    "Darmstadt Hbf",
                    "Heidelberg Hbf",
                    "2026-11-30T08:36:00+01:00",
                    "2026-11-30T09:04:00+01:00",
                    "U 6",
                    "tram",
                    0,
                    0,
                ),
            ],
            duration_min=64,
        )

        with patch.object(commute, "CONFIG", EXAMPLE):
            spec_a, _, spec_c = commute.load_corridors()
        up_a = [commute.UpstreamSignal("Mainz Hbf", "RE 1", 12, False)]

        score_a = commute.score_journey_for_corridor(spec_a, j_a, road, up_a)
        score_c = commute.score_journey_for_corridor(spec_c, j_c, road, [])

        self.assertFalse(score_a.exclusive_track)
        self.assertTrue(score_c.exclusive_track)
        self.assertEqual(score_a.status, "degraded")
        self.assertLess(score_c.p90_min or 999, score_a.p90_min or 0)
        self.assertGreater(
            score_c.transfer_confidence_pct, score_a.transfer_confidence_pct
        )
        self.assertGreaterEqual(score_c.transfer_confidence_pct, 85)

    def test_sqlite_recording_empirical_stats_and_latest_json(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            state_dir = Path(tmp)
            db_path = commute.resolve_commute_db(state_dir)
            latest_path = commute.resolve_commute_latest(state_dir)

            road = commute.RoadStatus("A5", True, 1, 0, 2.2)
            c_item = commute.CorridorAssessment(
                corridor_id="corridor_c",
                corridor_name="S-Bahn via Darmstadt",
                status="recommended",
                departure="2026-11-30T08:00:00+01:00",
                arrival="2026-11-30T09:04:00+01:00",
                legs_summary="S 9 → U 6",
                scheduled_min=64,
                expected_min=64,
                p90_min=68,
                live_delay_min=2,
                transfer_confidence_pct=96,
                exclusive_track=True,
                cancelled=False,
                reasons=("Dedicated rail right-of-way",),
            )
            report = commute.CommuteReport(
                observed_at=dt.datetime.now(dt.timezone.utc).isoformat(
                    timespec="seconds"
                ),
                direction="morning",
                origin="Frankfurt(Main)Hbf",
                destination="Heidelberg Hbf",
                road_status=road,
                recommended_id="corridor_c",
                headline="Recommend S-Bahn via Darmstadt: 64m sched, 68m P90 (96% conf)",
                corridors=(c_item,),
            )

            for _ in range(5):
                commute.record_commute_report(db_path, report)
            commute.write_commute_latest(latest_path, report)

            emp = commute.load_empirical_p90_extra(db_path, "corridor_c", "morning")
            self.assertEqual(emp, 2.0)

            stats = commute.query_commute_stats(db_path, days=30)
            self.assertEqual(len(stats), 1)
            self.assertEqual(stats[0]["samples"], 5)
            self.assertEqual(stats[0]["avg_transfer_confidence_pct"], 96)

            latest = json.loads(latest_path.read_text())
            self.assertEqual(latest["recommended_id"], "corridor_c")
            self.assertTrue(latest["road_status"]["road_closed"])


if __name__ == "__main__":
    unittest.main()
