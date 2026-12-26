"""Offline unit tests for rail/reliable.py."""

from __future__ import annotations

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import commute
import rail
import reliable


def _leg(
    origin: str, dest: str, dep: str, arr: str, line: str, product: str
) -> rail.JourneyLeg:
    return rail.JourneyLeg(
        origin=origin,
        destination=dest,
        departure=dep,
        arrival=arr,
        line_name=line,
        product=product,
        walking=False,
        cancelled=False,
        departure_delay_min=0,
        arrival_delay_min=0,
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


class TestReliableRouting(unittest.TestCase):
    def test_vault_places_table_overrides_defaults(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            vault = Path(tmp)
            note = vault / "Atlas" / "Places" / "Transit.md"
            note.parent.mkdir(parents=True)
            note.write_text(
                "# Transit Places\n\n"
                "| Place | Station |\n"
                "|---|---|\n"
                "| Home | Köln Messe/Deutz |\n"
                "| Parents | Münster(Westf) Hbf |\n"
            )
            self.assertEqual(reliable.resolve_place("Home", vault), "Köln Messe/Deutz")
            self.assertEqual(
                reliable.resolve_place("parents", vault), "Münster(Westf) Hbf"
            )
            self.assertEqual(
                reliable.resolve_place("FRA", vault), "Frankfurt(M) Flughafen Fernbf"
            )
            self.assertEqual(
                reliable.resolve_place("Hamburg Hbf", vault), "Hamburg Hbf"
            )

    def test_home_and_work_come_from_the_config(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / "rail.json"
            with patch.object(commute, "CONFIG", config):
                with self.assertRaisesRegex(rail.RailError, "places.work"):
                    reliable.resolve_place("Work")
                config.write_text('{"places": {"Work": "Heidelberg Hbf"}}')
                self.assertEqual(reliable.resolve_place("Work"), "Heidelberg Hbf")

    def test_arrive_by_confidence_picks_reliable_departure(self) -> None:
        # Fast but tight transfer onto hourly ICE (60m headway) -> misses 14:30 at P95
        risky = _journey(
            [
                _leg(
                    "Bonn",
                    "Köln",
                    "2026-11-30T12:15:00+01:00",
                    "2026-11-30T12:40:00+01:00",
                    "RE 5",
                    "regional",
                ),
                _leg(
                    "Köln",
                    "FRA",
                    "2026-11-30T12:44:00+01:00",
                    "2026-11-30T13:55:00+01:00",
                    "ICE 10",
                    "nationalExpress",
                ),
            ],
            duration_min=100,
        )
        # Earlier direct ICE -> easily meets 14:30 at P95
        safe = _journey(
            [
                _leg(
                    "Bonn",
                    "FRA",
                    "2026-11-30T11:40:00+01:00",
                    "2026-11-30T13:20:00+01:00",
                    "ICE 12",
                    "nationalExpress",
                ),
            ],
            duration_min=100,
        )

        s_risky = reliable.score_reliable_journey(
            risky, arrive_by="14:30", confidence_target=95
        )
        s_safe = reliable.score_reliable_journey(
            safe, arrive_by="14:30", confidence_target=95
        )

        self.assertFalse(s_risky.meets_deadline)
        self.assertTrue(s_safe.meets_deadline)
        self.assertIsNotNone(s_risky.weakest_transfer)

    def test_empirical_punctuality_sqlite_join(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            csv_path = Path(tmp) / "punc.csv"
            db_path = Path(tmp) / "punctuality.sqlite"
            rows = ["train_name,station_name,delay_in_min,is_canceled"]
            for d in (12, 18, 22, 25, 30, 35):
                rows.append(f"RE 5,Köln Hbf,{d},false")
            csv_path.write_text("\n".join(rows) + "\n")
            rail.ingest_punctuality_files([str(csv_path)], db_path)

            j = _journey(
                [
                    _leg(
                        "Köln Hbf",
                        "Bonn Hbf",
                        "2026-11-30T08:00:00+01:00",
                        "2026-11-30T08:25:00+01:00",
                        "RE 5",
                        "regional",
                    )
                ],
                duration_min=25,
            )
            scored = reliable.score_reliable_journey(j, punctuality_db=db_path)
            self.assertEqual(scored.empirical_legs_used, 1)
            self.assertGreaterEqual(scored.p90_min, 55)  # 25m + ~35m empirical p90

    def test_bailout_decision(self) -> None:
        hold = reliable.evaluate_bailout(remaining_gap_min=15, current_delay_min=3)
        self.assertFalse(hold["should_bail"])
        self.assertGreaterEqual(hold["catch_probability_pct"], 80)

        bail = reliable.evaluate_bailout(remaining_gap_min=6, current_delay_min=8)
        self.assertTrue(bail["should_bail"])
        self.assertLess(bail["catch_probability_pct"], 30)

    def test_nearby_autobahnen_and_personal_calibration(self) -> None:
        self.assertIn("A565", reliable.nearby_autobahnen(50.7374, 7.0982))  # Bonn
        self.assertIn("A5", reliable.nearby_autobahnen(50.1109, 8.6821))  # Frankfurt
        self.assertIn("A1", reliable.nearby_autobahnen(53.5511, 9.9937))  # Hamburg
        self.assertEqual(reliable.nearby_autobahnen(47.0, 15.0), ())  # Outside Germany

        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "commute.sqlite"
            for actual in (62, 64, 66, 70, 75):
                reliable.record_personal_trip(
                    db,
                    origin="Home",
                    destination="Work",
                    planned_min=60,
                    actual_min=actual,
                )
            bias = reliable.personal_calibration_bias(db)
            self.assertEqual(bias, 15.0)


if __name__ == "__main__":
    unittest.main()
