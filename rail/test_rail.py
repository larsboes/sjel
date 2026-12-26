"""Offline unit tests for Sjel Rail CLI (zero live network calls)."""

from __future__ import annotations

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import contextlib
import csv
import datetime as dt
import io
import json
import os
import plistlib
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rail  # noqa: E402


def _make_journey_payload(
    *,
    origin: str,
    destination: str,
    dep: str,
    arr: str,
    line: str,
    price_eur: float | None,
    second_leg: dict | None = None,
) -> dict:
    legs = [
        {
            "origin": {"id": "8000001", "name": origin},
            "destination": {
                "id": "8000002",
                "name": second_leg["origin"] if second_leg else destination,
            },
            "departure": dep,
            "arrival": second_leg["first_arr"] if second_leg else arr,
            "line": {"name": line, "product": "nationalExpress"},
            "departureDelay": 120,
            "arrivalDelay": 180,
        }
    ]
    if second_leg:
        legs.append(
            {
                "origin": {"id": "8000002", "name": second_leg["origin"]},
                "destination": {"id": "8000003", "name": destination},
                "departure": second_leg["dep"],
                "arrival": arr,
                "line": {"name": second_leg["line"], "product": "nationalExpress"},
            }
        )
    entry: dict = {"legs": legs}
    if price_eur is not None:
        entry["price"] = {"amount": price_eur, "currency": "EUR"}
    return entry


class TestSearchAndSplit(unittest.TestCase):
    def test_hafas_http_lookup_and_direct_filter(self) -> None:
        calls: list[str] = []

        def fake_get(url: str):
            calls.append(url)
            if "/locations?" in url:
                if "Hamburg" in url:
                    return [{"type": "stop", "id": "8002549", "name": "Hamburg Hbf"}]
                if "Muenchen" in url or "M%C3%BCnchen" in url:
                    return [{"type": "station", "id": "8000261", "name": "München Hbf"}]
                return []
            if "/journeys?" in url:
                return {
                    "journeys": [
                        _make_journey_payload(
                            origin="Hamburg Hbf",
                            destination="München Hbf",
                            dep="2027-03-14T08:24:00+01:00",
                            arr="2027-03-14T14:04:00+01:00",
                            line="ICE 583",
                            price_eur=59.99,
                        ),
                        _make_journey_payload(
                            origin="Hamburg Hbf",
                            destination="München Hbf",
                            dep="2027-03-14T09:01:00+01:00",
                            arr="2027-03-14T15:10:00+01:00",
                            line="ICE 785",
                            price_eur=49.99,
                            second_leg={
                                "origin": "Hannover Hbf",
                                "first_arr": "2027-03-14T10:15:00+01:00",
                                "dep": "2027-03-14T10:30:00+01:00",
                                "line": "ICE 681",
                            },
                        ),
                    ]
                }
            raise AssertionError(f"Unexpected URL: {url}")

        client = rail.HafasClient(http_get_json=fake_get)
        origin = client.resolve_station("Hamburg Hbf")
        dest = client.resolve_station("München Hbf")
        self.assertEqual(origin, rail.Station(id="8002549", name="Hamburg Hbf"))
        self.assertEqual(dest, rail.Station(id="8000261", name="München Hbf"))

        all_journeys = client.search_journeys(origin, dest, when="2027-03-14T08:00")
        self.assertEqual(len(all_journeys), 2)
        self.assertEqual(all_journeys[0].duration_min, 340)
        self.assertEqual(all_journeys[0].transfers, 0)
        self.assertEqual(all_journeys[0].price_eur, 59.99)
        self.assertEqual(all_journeys[1].transfers, 1)
        self.assertEqual(all_journeys[1].lines_summary, "ICE 785 -> ICE 681")

        direct_only = client.search_journeys(origin, dest, direct=True)
        self.assertEqual(len(direct_only), 1)
        self.assertEqual(direct_only[0].lines_summary, "ICE 583")
        self.assertTrue(any("transfers=0" in u for u in calls))

    def test_eva_id_skips_location_lookup(self) -> None:
        def should_not_be_called(url: str):
            raise AssertionError(f"Unexpected network call: {url}")

        client = rail.HafasClient(http_get_json=should_not_be_called)
        st = client.resolve_station("8002549")
        self.assertEqual(st, rail.Station(id="8002549", name="8002549"))

    def test_cli_journey_alias_json_with_fixture(self) -> None:
        fixture = {
            "journeys": [
                _make_journey_payload(
                    origin="Berlin Hbf",
                    destination="Hamburg Hbf",
                    dep="2027-04-01T10:00:00+02:00",
                    arr="2027-04-01T11:45:00+02:00",
                    line="ICE 1004",
                    price_eur=27.99,
                )
            ]
        }
        with tempfile.TemporaryDirectory() as tmp:
            fixture_path = Path(tmp) / "journeys.json"
            fixture_path.write_text(json.dumps(fixture), encoding="utf-8")
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                rc = rail.main(
                    [
                        "journey",
                        "--from",
                        "Berlin Hbf",
                        "--to",
                        "Hamburg Hbf",
                        "--fixture",
                        str(fixture_path),
                        "--json",
                    ]
                )
            self.assertEqual(rc, 0)
            parsed = json.loads(stdout.getvalue())
            self.assertEqual(len(parsed["journeys"]), 1)
            self.assertEqual(parsed["journeys"][0]["price_eur"], 27.99)
            self.assertEqual(parsed["journeys"][0]["duration_min"], 105)

    def test_search_max_eur_explicit_budget_status_unpriced_and_priced(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            # Case 1: unpriced recommended option (e.g. ImTakt without retailer fare quote)
            unpriced_fixture = Path(tmp) / "unpriced.json"
            unpriced_fixture.write_text(
                json.dumps(
                    {
                        "journeys": [
                            _make_journey_payload(
                                origin="Köln Hbf",
                                destination="Frankfurt (Main) Hbf",
                                dep="2027-04-01T08:00:00+02:00",
                                arr="2027-04-01T09:10:00+02:00",
                                line="ICE 513",
                                price_eur=None,
                            )
                        ]
                    }
                ),
                encoding="utf-8",
            )
            stdout_json = io.StringIO()
            with contextlib.redirect_stdout(stdout_json):
                rc = rail.main(
                    [
                        "search",
                        "--from",
                        "Köln Hbf",
                        "--to",
                        "Frankfurt (Main) Hbf",
                        "--arrive-by",
                        "2027-04-01T10:00",
                        "--max-eur",
                        "50",
                        "--fixture",
                        str(unpriced_fixture),
                        "--json",
                    ]
                )
            self.assertEqual(rc, 0)
            data = json.loads(stdout_json.getvalue())
            self.assertEqual(data["max_eur"], 50.0)
            self.assertEqual(data["budget_status"], "unpriced")
            self.assertEqual(data["journeys"][0]["budget_status"], "unpriced")

            stdout_text = io.StringIO()
            with contextlib.redirect_stdout(stdout_text):
                rc = rail.main(
                    [
                        "search",
                        "--from",
                        "Köln Hbf",
                        "--to",
                        "Frankfurt (Main) Hbf",
                        "--arrive-by",
                        "2027-04-01T10:00",
                        "--max-eur",
                        "50",
                        "--fixture",
                        str(unpriced_fixture),
                    ]
                )
            self.assertEqual(rc, 0)
            text_out = stdout_text.getvalue()
            self.assertIn("unpriced — budget <= €50 not verified", text_out)
            self.assertIn(
                "First option recommended for arrival by 2027-04-01 10:00 (unpriced — budget <= €50 not verified).",
                text_out,
            )

            # Case 2: mixed options (within_budget, unpriced, over_budget)
            mixed_fixture = Path(tmp) / "mixed.json"
            mixed_fixture.write_text(
                json.dumps(
                    {
                        "journeys": [
                            _make_journey_payload(
                                origin="Köln Hbf",
                                destination="Frankfurt (Main) Hbf",
                                dep="2027-04-01T07:30:00+02:00",
                                arr="2027-04-01T08:40:00+02:00",
                                line="ICE 511",
                                price_eur=65.00,
                            ),
                            _make_journey_payload(
                                origin="Köln Hbf",
                                destination="Frankfurt (Main) Hbf",
                                dep="2027-04-01T07:45:00+02:00",
                                arr="2027-04-01T08:55:00+02:00",
                                line="ICE 512",
                                price_eur=None,
                            ),
                            _make_journey_payload(
                                origin="Köln Hbf",
                                destination="Frankfurt (Main) Hbf",
                                dep="2027-04-01T08:00:00+02:00",
                                arr="2027-04-01T09:10:00+02:00",
                                line="ICE 513",
                                price_eur=39.99,
                            ),
                        ]
                    }
                ),
                encoding="utf-8",
            )
            stdout_mixed = io.StringIO()
            with contextlib.redirect_stdout(stdout_mixed):
                rc = rail.main(
                    [
                        "search",
                        "--from",
                        "Köln Hbf",
                        "--to",
                        "Frankfurt (Main) Hbf",
                        "--arrive-by",
                        "2027-04-01T10:00",
                        "--max-eur",
                        "49.99",
                        "--fixture",
                        str(mixed_fixture),
                        "--json",
                    ]
                )
            self.assertEqual(rc, 0)
            mixed = json.loads(stdout_mixed.getvalue())
            self.assertEqual(mixed["budget_status"], "within_budget")
            self.assertEqual(
                [j["budget_status"] for j in mixed["journeys"]],
                ["within_budget", "unpriced", "over_budget"],
            )

            # Case 3: only over-budget option
            over_fixture = Path(tmp) / "over.json"
            over_fixture.write_text(
                json.dumps(
                    {
                        "journeys": [
                            _make_journey_payload(
                                origin="Köln Hbf",
                                destination="Frankfurt (Main) Hbf",
                                dep="2027-04-01T08:00:00+02:00",
                                arr="2027-04-01T09:10:00+02:00",
                                line="ICE 513",
                                price_eur=79.90,
                            )
                        ]
                    }
                ),
                encoding="utf-8",
            )
            stdout_over = io.StringIO()
            with contextlib.redirect_stdout(stdout_over):
                rc = rail.main(
                    [
                        "search",
                        "--from",
                        "Köln Hbf",
                        "--to",
                        "Frankfurt (Main) Hbf",
                        "--arrive-by",
                        "2027-04-01T10:00",
                        "--max-eur",
                        "40",
                        "--fixture",
                        str(over_fixture),
                    ]
                )
            self.assertEqual(rc, 0)
            self.assertIn(
                "First option recommended for arrival by 2027-04-01 10:00 (over budget > €40).",
                stdout_over.getvalue(),
            )


class TestPunctuality(unittest.TestCase):
    def test_ingest_csv_and_json_and_query_stats(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            csv_path = tmp_path / "db_sample.csv"
            with csv_path.open("w", encoding="utf-8", newline="") as handle:
                writer = csv.DictWriter(
                    handle,
                    fieldnames=[
                        "station",
                        "train_name",
                        "delay_in_min",
                        "is_canceled",
                        "time",
                    ],
                )
                writer.writeheader()
                # ICE 572: 4 stops -> delays [0, 3, 12] + 1 cancelled
                # On-time (<6 min, non-cancelled): 2/4 = 50.0%, cancelled: 1/4 = 25.0%, median delay: 3.0
                writer.writerow(
                    {
                        "station": "Hamburg Hbf",
                        "train_name": "ICE 572",
                        "delay_in_min": "0",
                        "is_canceled": "false",
                        "time": "2026-10-01T08:00:00",
                    }
                )
                writer.writerow(
                    {
                        "station": "Hannover Hbf",
                        "train_name": "ICE 572",
                        "delay_in_min": "3",
                        "is_canceled": "0",
                        "time": "2026-10-01T09:15:00",
                    }
                )
                writer.writerow(
                    {
                        "station": "Frankfurt(Main)Hbf",
                        "train_name": "ICE 572",
                        "delay_in_min": "12",
                        "is_canceled": "false",
                        "time": "2026-10-01T11:30:00",
                    }
                )
                writer.writerow(
                    {
                        "station": "Stuttgart Hbf",
                        "train_name": "ICE 572",
                        "delay_in_min": "",
                        "is_canceled": "true",
                        "time": "2026-10-01T13:00:00",
                    }
                )

            json_path = tmp_path / "extra.json"
            json_path.write_text(
                json.dumps(
                    [
                        {
                            "station_name": "Hamburg Hbf",
                            "train": "RE 1",
                            "delay_min": 5,
                            "is_cancelled": False,
                            "date": "2026-10-02",
                        },
                        {
                            "station_name": "Hamburg Hbf",
                            "train": "RE 1",
                            "delay_min": 15,
                            "is_cancelled": False,
                            "date": "2026-10-02",
                        },
                    ]
                ),
                encoding="utf-8",
            )

            db_path = tmp_path / "punctuality.sqlite"
            report = rail.ingest_punctuality_files([csv_path, json_path], db_path)
            self.assertEqual(report["inserted_rows"], 6)
            self.assertEqual(report["total_rows"], 6)

            ice_stats = rail.query_punctuality(db_path, query="ICE 572")
            self.assertEqual(ice_stats.match_scope, "train")
            self.assertEqual(ice_stats.sample_count, 4)
            self.assertEqual(ice_stats.on_time_count, 2)
            self.assertEqual(ice_stats.cancelled_count, 1)
            self.assertEqual(ice_stats.on_time_pct, 50.0)
            self.assertEqual(ice_stats.cancellation_pct, 25.0)
            self.assertEqual(ice_stats.median_delay_min, 3.0)

            hamburg_stats = rail.query_punctuality(db_path, query="Hamburg Hbf")
            self.assertEqual(hamburg_stats.match_scope, "station")
            self.assertEqual(hamburg_stats.sample_count, 3)
            self.assertEqual(hamburg_stats.on_time_pct, 66.7)
            self.assertEqual(hamburg_stats.cancellation_pct, 0.0)
            self.assertEqual(hamburg_stats.median_delay_min, 5.0)

            # Replace mode overwrites cache cleanly
            replace_report = rail.ingest_punctuality_files(
                [json_path], db_path, replace=True
            )
            self.assertEqual(replace_report["total_rows"], 2)
            with self.assertRaises(rail.RailError):
                rail.query_punctuality(db_path, query="ICE 572")

    def test_ingest_from_sqlite_source(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            src_db = tmp_path / "source.sqlite"
            conn = sqlite3.connect(str(src_db))
            conn.execute(
                "CREATE TABLE stops (station TEXT, train_name TEXT, delay_in_min REAL, is_canceled INTEGER)"
            )
            conn.executemany(
                "INSERT INTO stops VALUES (?, ?, ?, ?)",
                [
                    ("Köln Hbf", "ICE 10", 2.0, 0),
                    ("Köln Hbf", "ICE 10", 8.0, 0),
                ],
            )
            conn.commit()
            conn.close()

            cache_db = tmp_path / "cache.sqlite"
            report = rail.ingest_punctuality_files([src_db], cache_db)
            self.assertEqual(report["inserted_rows"], 2)
            stats = rail.query_punctuality(cache_db, train="ICE 10", station="Köln Hbf")
            self.assertEqual(stats.sample_count, 2)
            self.assertEqual(stats.on_time_pct, 50.0)
            self.assertEqual(stats.median_delay_min, 5.0)


class TestSparpreisWatch(unittest.TestCase):
    def _build_vault(self, root: Path) -> Path:
        trips_dir = root / "Atlas" / "Events" / "Trips"
        trips_dir.mkdir(parents=True)

        active_note = trips_dir / "2027-03 Munich Conference.md"
        active_note.write_text(
            """---
title: Munich Conference
---
# Munich Conference

## Flights (must be ignored by rail watch)

| Flight | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |
|---|---|---|---|---|---|
| LH 123 | HAM | MUC | 2027-03-14T08:00+01:00 | 2027-03-14T09:15+01:00 | |

## Rail Watch

| Route | From | To | Date | Max EUR | Direct |
|---|---|---|---|---|---|
| Outbound | Hamburg Hbf | München Hbf | 2027-03-14 | 49,99 € | yes |
| Return | München Hbf | Hamburg Hbf | 2027-03-18T14:00 | 55.00 | no |
| Past Leg | Hamburg Hbf | Berlin Hbf | 2026-01-10 | 29.99 | yes |
""",
            encoding="utf-8",
        )

        archive_dir = trips_dir / "Archive"
        archive_dir.mkdir()
        (archive_dir / "Old Trip.md").write_text(
            """| Route | From | To | Date | Max EUR |
|---|---|---|---|---|
| Archived | Hamburg Hbf | Köln Hbf | 2027-06-01 | 39.99 |
""",
            encoding="utf-8",
        )
        return active_note

    def test_scan_and_price_drop_lifecycle_without_mutating_vault(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            vault_path = tmp_path / "Vault"
            note_path = self._build_vault(vault_path)
            original_note_bytes = note_path.read_bytes()
            state_path = tmp_path / "state" / "sparpreis-state.json"

            # First run: Outbound 59.99 (above 49.99 max -> NEW), Return 52.00 (<= 55.00 -> TARGET_MET)
            fixture_run1 = {
                "routes": {
                    "Hamburg Hbf->München Hbf@2027-03-14": {
                        "journeys": [
                            _make_journey_payload(
                                origin="Hamburg Hbf",
                                destination="München Hbf",
                                dep="2027-03-14T08:24:00+01:00",
                                arr="2027-03-14T14:04:00+01:00",
                                line="ICE 583",
                                price_eur=59.99,
                            )
                        ]
                    },
                    "München Hbf->Hamburg Hbf@2027-03-18": {
                        "journeys": [
                            _make_journey_payload(
                                origin="München Hbf",
                                destination="Hamburg Hbf",
                                dep="2027-03-18T14:20:00+01:00",
                                arr="2027-03-18T20:05:00+01:00",
                                line="ICE 582",
                                price_eur=52.00,
                            )
                        ]
                    },
                }
            }
            notifications: list[tuple[str, str]] = []
            run1 = rail.run_sparpreis_watch(
                vault_path,
                state_path,
                rail.HafasClient(fixture=fixture_run1),
                today=dt.date(2026, 11, 29),
                notify=True,
                notifier=lambda title, msg: notifications.append((title, msg)),
            )
            self.assertEqual(len(run1), 2)  # Past leg and Archive skipped
            self.assertEqual(run1[0].status, "NEW")
            self.assertEqual(run1[0].current_eur, 59.99)
            self.assertEqual(run1[1].status, "TARGET_MET")
            self.assertTrue(run1[1].target_met)
            self.assertEqual(len(notifications), 1)
            self.assertIn("52.00 EUR", notifications[0][1])

            # Second run: Outbound drops to 44.99 (DROP+TARGET), Return rises to 64.99 (HIGHER)
            fixture_run2 = {
                "routes": {
                    "Hamburg Hbf->München Hbf@2027-03-14": {
                        "journeys": [
                            _make_journey_payload(
                                origin="Hamburg Hbf",
                                destination="München Hbf",
                                dep="2027-03-14T08:24:00+01:00",
                                arr="2027-03-14T14:04:00+01:00",
                                line="ICE 583",
                                price_eur=44.99,
                            )
                        ]
                    },
                    "München Hbf->Hamburg Hbf@2027-03-18": {
                        "journeys": [
                            _make_journey_payload(
                                origin="München Hbf",
                                destination="Hamburg Hbf",
                                dep="2027-03-18T14:20:00+01:00",
                                arr="2027-03-18T20:05:00+01:00",
                                line="ICE 582",
                                price_eur=64.99,
                            )
                        ]
                    },
                }
            }
            notifications.clear()
            run2 = rail.run_sparpreis_watch(
                vault_path,
                state_path,
                rail.HafasClient(fixture=fixture_run2),
                today=dt.date(2026, 11, 29),
                notify=True,
                notifier=lambda title, msg: notifications.append((title, msg)),
            )
            self.assertEqual(run2[0].status, "DROP+TARGET")
            self.assertTrue(run2[0].dropped)
            self.assertTrue(run2[0].target_met)
            self.assertEqual(run2[0].delta_eur, -15.0)
            self.assertEqual(run2[0].lowest_eur, 44.99)

            self.assertEqual(run2[1].status, "HIGHER")
            self.assertFalse(run2[1].dropped)
            self.assertEqual(run2[1].lowest_eur, 52.00)  # Historical lowest preserved

            self.assertEqual(len(notifications), 1)
            self.assertIn("44.99 EUR", notifications[0][1])

            # Vault file must be byte-for-byte untouched
            self.assertEqual(note_path.read_bytes(), original_note_bytes)

    def test_dry_run_and_include_past(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            vault_path = tmp_path / "Vault"
            self._build_vault(vault_path)
            state_path = tmp_path / "state.json"

            results = rail.run_sparpreis_watch(
                vault_path,
                state_path,
                rail.HafasClient(fixture={}),
                today=dt.date(2026, 11, 29),
                include_past=True,
                dry_run=True,
            )
            self.assertEqual(len(results), 3)
            self.assertTrue(all(r.status == "DRY_RUN" for r in results))
            self.assertFalse(state_path.exists())

    def test_sparpreis_watch_requires_provider_url_without_fixture_or_dry_run(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            vault_path = tmp_path / "Vault"
            self._build_vault(vault_path)
            state_path = tmp_path / "state.json"

            env_without_url = {
                k: v for k, v in os.environ.items() if k != "SJEL_RAIL_JOURNEY_URL"
            }
            with mock.patch.dict(os.environ, env_without_url, clear=True):
                stderr = io.StringIO()
                with contextlib.redirect_stderr(stderr):
                    rc = rail.main(
                        [
                            "sparpreis-watch",
                            "--vault",
                            str(vault_path),
                            "--state",
                            str(state_path),
                            "--today",
                            "2026-11-29",
                        ]
                    )
                self.assertEqual(rc, 1)
                self.assertIn("--base-url", stderr.getvalue())
                self.assertIn("SJEL_RAIL_JOURNEY_URL", stderr.getvalue())

                # Dry run works without a live provider URL
                stdout = io.StringIO()
                with contextlib.redirect_stdout(stdout):
                    rc_dry = rail.main(
                        [
                            "sparpreis-watch",
                            "--vault",
                            str(vault_path),
                            "--state",
                            str(state_path),
                            "--today",
                            "2026-11-29",
                            "--dry-run",
                        ]
                    )
                self.assertEqual(rc_dry, 0)
                self.assertIn("DRY_RUN", stdout.getvalue())

            # Environment variable resolution and --base-url precedence
            with mock.patch.dict(
                os.environ,
                {"SJEL_RAIL_JOURNEY_URL": "https://provider.example/hafas"},
                clear=False,
            ):
                self.assertEqual(
                    rail.resolve_journey_base_url(None),
                    "https://provider.example/hafas",
                )
                self.assertEqual(
                    rail.resolve_journey_base_url("https://override.example/hafas"),
                    "https://override.example/hafas",
                )

    def test_sparpreis_watch_accumulates_history_and_deduplicates_same_timestamp(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            vault_path = tmp_path / "Vault"
            self._build_vault(vault_path)
            state_path = tmp_path / "state" / "sparpreis-state.json"

            def fixture_with_price(outbound_eur: float, return_eur: float) -> dict:
                return {
                    "routes": {
                        "Hamburg Hbf->München Hbf@2027-03-14": {
                            "journeys": [
                                _make_journey_payload(
                                    origin="Hamburg Hbf",
                                    destination="München Hbf",
                                    dep="2027-03-14T08:24:00+01:00",
                                    arr="2027-03-14T14:04:00+01:00",
                                    line="ICE 583",
                                    price_eur=outbound_eur,
                                )
                            ]
                        },
                        "München Hbf->Hamburg Hbf@2027-03-18": {
                            "journeys": [
                                _make_journey_payload(
                                    origin="München Hbf",
                                    destination="Hamburg Hbf",
                                    dep="2027-03-18T14:20:00+01:00",
                                    arr="2027-03-18T20:05:00+01:00",
                                    line="ICE 582",
                                    price_eur=return_eur,
                                )
                            ]
                        },
                    }
                }

            t1 = dt.datetime(2026, 11, 29, 10, 0, 0, tzinfo=dt.timezone.utc)
            t2 = dt.datetime(2026, 12, 6, 10, 0, 0, tzinfo=dt.timezone.utc)
            t3 = dt.datetime(2026, 12, 13, 10, 0, 0, tzinfo=dt.timezone.utc)

            rail.run_sparpreis_watch(
                vault_path,
                state_path,
                rail.HafasClient(fixture=fixture_with_price(59.99, 52.00)),
                today=dt.date(2026, 11, 29),
                observed_at=t1,
            )
            # Duplicate run at the exact same timestamp should not add a duplicate history entry
            rail.run_sparpreis_watch(
                vault_path,
                state_path,
                rail.HafasClient(fixture=fixture_with_price(59.99, 52.00)),
                today=dt.date(2026, 11, 29),
                observed_at=t1,
            )
            # Distinct timestamps append observations even when price drops or stays unchanged
            rail.run_sparpreis_watch(
                vault_path,
                state_path,
                rail.HafasClient(fixture=fixture_with_price(44.99, 52.00)),
                today=dt.date(2026, 12, 6),
                observed_at=t2,
            )
            rail.run_sparpreis_watch(
                vault_path,
                state_path,
                rail.HafasClient(fixture=fixture_with_price(44.99, 64.99)),
                today=dt.date(2026, 12, 13),
                observed_at=t3,
            )

            saved = json.loads(state_path.read_text(encoding="utf-8"))
            outbound_key = "Hamburg Hbf -> München Hbf | 2027-03-14 | Outbound"
            outbound = saved["watches"][outbound_key]
            self.assertEqual(outbound["last_price_eur"], 44.99)
            self.assertEqual(outbound["lowest_price_eur"], 44.99)
            self.assertEqual(
                outbound["history"],
                [
                    {
                        "observed_at": "2026-11-29T10:00:00Z",
                        "price_eur": 59.99,
                        "departure": "2027-03-14T08:24:00+01:00",
                        "days_before": 105,
                    },
                    {
                        "observed_at": "2026-12-06T10:00:00Z",
                        "price_eur": 44.99,
                        "departure": "2027-03-14T08:24:00+01:00",
                        "days_before": 98,
                    },
                    {
                        "observed_at": "2026-12-13T10:00:00Z",
                        "price_eur": 44.99,
                        "departure": "2027-03-14T08:24:00+01:00",
                        "days_before": 91,
                    },
                ],
            )

            # Backward compatibility: legacy state without `history` migrates cleanly
            legacy_state_path = tmp_path / "state" / "legacy-state.json"
            legacy_state_path.write_text(
                json.dumps(
                    {
                        "watches": {
                            outbound_key: {
                                "last_price_eur": 69.99,
                                "lowest_price_eur": 69.99,
                                "last_checked_at": "2026-11-22T09:00:00Z",
                                "best_departure": "2027-03-14T08:24:00+01:00",
                                "best_lines": "ICE 583",
                            }
                        }
                    }
                ),
                encoding="utf-8",
            )
            rail.run_sparpreis_watch(
                vault_path,
                legacy_state_path,
                rail.HafasClient(fixture=fixture_with_price(54.99, 52.00)),
                today=dt.date(2026, 11, 29),
                observed_at=t1,
            )
            migrated = json.loads(legacy_state_path.read_text(encoding="utf-8"))
            migrated_outbound = migrated["watches"][outbound_key]
            self.assertEqual(migrated_outbound["last_price_eur"], 54.99)
            self.assertEqual(migrated_outbound["lowest_price_eur"], 54.99)
            self.assertEqual(len(migrated_outbound["history"]), 2)
            self.assertEqual(migrated_outbound["history"][0]["price_eur"], 69.99)
            self.assertEqual(migrated_outbound["history"][0]["days_before"], 112)
            self.assertEqual(migrated_outbound["history"][1]["price_eur"], 54.99)
            self.assertEqual(migrated_outbound["history"][1]["days_before"], 105)

    def test_applescript_escaping(self) -> None:
        escaped = rail.escape_applescript_string('Drop "ICE 583"\n\\ok')
        self.assertEqual(escaped, 'Drop \\"ICE 583\\" \\\\ok')

    def test_executable_smoke_help(self) -> None:
        exe = Path(__file__).resolve().parent / "rail"
        proc = subprocess.run(
            [str(exe), "--help"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0)
        self.assertIn("sparpreis-watch", proc.stdout)
        self.assertIn("punctuality", proc.stdout)
        self.assertIn("search", proc.stdout)

    def test_schedules_start_rail(self) -> None:
        repo = Path(__file__).resolve().parent.parent
        schedules = sorted((repo / "shell/schedules").glob("local.sjel.rail-*.plist"))
        self.assertTrue(schedules)
        for schedule in schedules:
            with self.subTest(schedule.name):
                arguments = plistlib.loads(schedule.read_bytes())["ProgramArguments"]
                script, *command = arguments[arguments.index("--directory") + 2 :]
                # uv runs a .py file. It looks for any other name among installed commands and finds no `rail`.
                self.assertEqual(script, "rail.py")
                proc = subprocess.run(
                    [sys.executable, str(repo / "rail" / script), *command, "--help"],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(proc.returncode, 0, proc.stderr)
                self.assertIn("usage: rail", proc.stdout)


if __name__ == "__main__":
    unittest.main()
