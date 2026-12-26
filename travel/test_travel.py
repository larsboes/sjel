"""Offline tests for travel. Synthetic records, no real app, vault or map service."""

from __future__ import annotations

import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import travel as tr

TRIP = "testville-2030"
APP = "http://localhost:5180"
MUSEUM_URL = "https://www.google.com/maps/place/Museum/data=!4m2!3m1!1s0x48761b3:0x1cea3ee176ddd646"
SAVED_CSV = f"""Title,Note,URL,Tags,Comment
Museum,Free; Room 4 first,{MUSEUM_URL},,
Market Hall,Lunch,https://maps.google.com/?cid=123456789,,
Night Bridge,,https://www.google.com/maps/place/Night+Bridge/data=!4m2!3m1!1s0x1:0xff,,Lit after dark
"""


class AppTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.records = {
            "bridge": {
                "id": "bridge",
                "name": "Night Bridge",
                "revision": "old",
                "fields": {"summary": "Hand-written line", "coordinates": [51.5, -0.1]},
                "text": "My own notes.",
            }
        }
        self.trip = {
            "id": TRIP,
            "home": "app",
            "places": {},
            "plan": {
                "format": 1,
                "title": "Testville",
                "start": "2030-07-12",
                "end": "2030-07-13",
            },
        }
        self.writes = []
        self.enterContext(patch.object(tr, "request", self.request))

    def request(self, app, path, method="GET", body=None):
        self.assertEqual(app, APP)
        if method == "GET":
            if path == f"/api/trips/{TRIP}":
                return self.trip
            self.assertEqual(path, tr.PLACES)
            return {
                "schema": 1,
                "editable": True,
                "kind": "places",
                "records": list(self.records.values()),
            }
        self.writes.append((method, path, body))
        if method == "POST":
            self.assertEqual(path, tr.PLACES)
            self.assertNotIn(body["id"], self.records)
            record = {
                "id": body["id"],
                "name": body["name"],
                "fields": {},
                "text": body["text"],
            }
            self.records[body["id"]] = record
        else:
            self.assertEqual(method, "PATCH")
            record = self.records[path.removeprefix(tr.PLACES + "/")]
            self.assertEqual(body["revision"], record["revision"])
        record["revision"] = f"revision-{len(self.writes)}"
        values = body["values"].copy()
        if "save_for_trip" in values:
            self.assertEqual(values.pop("save_for_trip"), TRIP)
            self.trip["places"][record["id"]] = {}
        record["fields"].update(values)
        return {"batch": "b"}


def run(*argv: str, **kwargs) -> str:
    out = io.StringIO()
    args = tr.build_parser().parse_args(["--app", APP, *argv])
    assert args.run(args, out=out, **kwargs) == 0
    return out.getvalue()


class ConnectionTest(unittest.TestCase):
    def test_refuse_an_untrusted_connection_and_note_path(self):
        for url in ("http://example.org", "https://name@example.org"):
            with self.assertRaises(tr.TravelError):
                tr.app_url(url)
        with self.assertRaises(tr.TravelError):
            tr.load_trip(APP, "Atlas/Events/Trips/Testville")
        with self.assertRaises(SystemExit), patch("sys.stderr", io.StringIO()):
            tr.build_parser().parse_args(["--vault", "/old", "geocode"])

    def test_ownership_and_format_are_required(self):
        for schema, editable in [(2, True), (1, False)]:
            data = {
                "schema": schema,
                "editable": editable,
                "kind": "places",
                "records": [],
            }
            with (
                patch.object(tr, "request", return_value=data),
                self.assertRaises(tr.TravelError),
            ):
                tr.load_places(APP)

    def test_stale_edit_stops_without_a_retry(self):
        error = tr.urllib.error.HTTPError(APP, 409, "conflict", {}, None)
        with patch("urllib.request.build_opener") as build:
            send = build.return_value.open
            send.side_effect = error
            with self.assertRaisesRegex(tr.TravelError, "fresh dry run"):
                tr.Place("a", "Pier", "old", {}).update(APP, {"coordinates": "1, 2"})
            send.assert_called_once()
            req = send.call_args.args[0]
            self.assertEqual(req.full_url, APP + "/api/records/places/a")
            self.assertEqual(req.method, "PATCH")
            self.assertEqual(req.get_header("X-sjel"), "1")
            self.assertEqual(json.loads(req.data)["revision"], "old")


class CoordinatesTest(unittest.TestCase):
    def test_parse_point_forms(self):
        self.assertEqual(tr.parse_point(["51.5", "-0.1"]), (51.5, -0.1))
        self.assertEqual(tr.parse_point("51.5, -0.1"), (51.5, -0.1))
        self.assertEqual(
            tr.parse_point("50.0506312°, 14.3439906°"), (50.0506312, 14.3439906)
        )
        self.assertEqual(tr.parse_point("geo:52.5,13.4"), (52.5, 13.4))
        self.assertIsNone(tr.parse_point("91, 0"))
        self.assertIsNone(tr.parse_point(["x", "1"]))

    def test_distance(self):
        self.assertAlmostEqual(
            tr.distance_m((51.5, -0.1), (51.501, -0.1)), 111.2, delta=0.5
        )


class SavedImportTest(AppTest):
    def test_cid_from_both_url_forms(self):
        self.assertEqual(tr.google_cid(MUSEUM_URL), str(0x1CEA3EE176DDD646))
        self.assertEqual(tr.google_cid("https://maps.google.com/?cid=42"), "42")
        self.assertEqual(tr.google_cid("https://example.com/"), "")

    def test_header_after_a_preamble_line(self):
        rows = tr.read_saved_csv("﻿My list description\n" + SAVED_CSV)
        self.assertEqual(
            [r.title for r in rows], ["Museum", "Market Hall", "Night Bridge"]
        )
        with self.assertRaises(tr.TravelError):
            tr.read_saved_csv("a,b\n1,2\n")

    def test_import_is_repeatable_and_keeps_edits(self):
        path = self.root / "Testville.csv"
        path.write_text(SAVED_CSV)
        base = ("saved-import", str(path), "--trip", TRIP, "--city", "Testville")
        dry = run(*base)
        self.assertIn("create  Museum", dry)
        self.assertIn("link    Night Bridge", dry)
        self.assertFalse(self.writes)
        run(*base, "--write")
        self.assertEqual(len(self.writes), 3)
        self.assertEqual(set(self.trip["places"]), set(self.records))
        places = {p["name"]: p for p in self.records.values()}
        museum = places["Museum"]["fields"]
        self.assertEqual(museum["summary"], "Free; Room 4 first")
        self.assertEqual(museum["google_cid"], str(0x1CEA3EE176DDD646))
        self.assertEqual(museum["google_url"], MUSEUM_URL)
        bridge = places["Night Bridge"]
        self.assertEqual(bridge["fields"]["summary"], "Hand-written line")
        self.assertEqual(bridge["text"], "My own notes.")
        self.assertEqual(bridge["fields"]["google_cid"], "255")
        bridge["name"] = "Bridge after dark"
        self.assertEqual(run(*base, "--write").count("ok "), 3)
        self.assertEqual(len(self.writes), 3)
        path.write_text(
            SAVED_CSV.replace(
                "Market Hall,Lunch,https://maps.google.com/?cid=123456789,,\n", ""
            )
            + "Pier,,https://maps.google.com/?cid=777,,\n"
        )
        listing = run(*base, "--write")
        self.assertIn("create  Pier", listing)
        self.assertIn("gone    Market Hall", listing)
        self.assertIn(places["Market Hall"]["id"], self.trip["places"])
        self.assertEqual(len(self.writes), 4)

    def test_without_a_trip_places_get_no_link(self):
        path = self.root / "Saved.csv"
        path.write_text("Title,Note,URL,Tags,Comment\nNew Spot,,,,Bring water\n")
        run("saved-import", str(path), "--write")
        self.assertEqual(len(self.writes), 1)
        self.assertEqual(self.writes[0][2]["values"], {})
        self.assertEqual(self.writes[0][2]["text"], "Bring water")
        self.assertFalse(self.trip["places"])

    def test_invalid_saved_values_fail_in_preview_with_the_row_number(self):
        for name, url in [
            ("Cafe | Bar", ""),
            ("🌊" * 101, ""),
            ("Pier", "https://maps.google.com/" + "x" * 500),
            ("Pier", "http://example.org"),
        ]:
            with (
                self.subTest(name=name),
                self.assertRaisesRegex(tr.TravelError, "row 2"),
            ):
                tr.plan_import(
                    [tr.SavedRow("Ok", "", ""), tr.SavedRow(name, "", url)], [], None
                )

    def test_conflicting_names_stop_before_writing(self):
        path = self.root / "Saved.csv"
        path.write_text(SAVED_CSV)
        self.records["bridge"]["fields"]["google_cid"] = "17"
        with self.assertRaises(tr.TravelError):
            run("saved-import", str(path), "--trip", TRIP, "--write")
        self.assertFalse(self.writes)

    def test_duplicate_rows_create_one_record(self):
        rows = tr.read_saved_csv(
            SAVED_CSV
            + "Museum,,https://maps.google.com/?cid="
            + str(0x1CEA3EE176DDD646)
            + ",,\n"
        )
        plan = tr.plan_import(rows, [], set())
        self.assertEqual(
            [r.title for r in plan.create], ["Museum", "Market Hall", "Night Bridge"]
        )


class GeocodeTest(AppTest):
    def test_pick_saves_coordinates_and_osm_source(self):
        self.records["museum"] = {
            "id": "museum",
            "name": "Museum",
            "revision": "r1",
            "fields": {"city": "Testville", "coordinates": []},
        }
        self.trip["places"]["museum"] = {}
        self.records["other"] = {
            "id": "other",
            "name": "Unrelated",
            "revision": "r2",
            "fields": {},
        }
        queries = []

        def fetch(query):
            queries.append(query)
            return [
                {
                    "lat": "51.51",
                    "lon": "-0.12",
                    "display_name": query,
                    "osm_type": "way",
                    "osm_id": 9,
                },
                {"lat": "bad", "lon": "0"},
            ]

        base = ("geocode", "--trip", TRIP, "--near", "Testville")
        listing = run(*base, fetch=fetch)
        self.assertEqual(queries, ["Testville", "Museum, Testville"])
        self.assertIn("1. Museum, Testville", listing)
        self.assertNotIn("2.", listing)
        run(*base, "--write", fetch=fetch, ask=lambda _: "")
        self.assertFalse(self.writes)
        run(*base, "--write", fetch=fetch, ask=lambda _: "1")
        self.assertEqual(
            self.writes,
            [
                (
                    "PATCH",
                    "/api/records/places/museum",
                    {
                        "revision": "r1",
                        "values": {
                            "coordinates": "51.51000, -0.12000",
                            "osm_url": "https://www.openstreetmap.org/way/9",
                        },
                    },
                )
            ],
        )

    def test_skip_existing_coordinates(self):
        run("geocode", "--write", fetch=lambda _: self.fail("unexpected map search"))
        self.assertFalse(self.writes)


ANDROID_EXPORT = {
    "semanticSegments": [
        {
            "startTime": "2030-07-12T10:00:00.000+01:00",
            "endTime": "2030-07-12T11:00:00.000+01:00",
            "visit": {
                "topCandidate": {
                    "placeId": "ChIJbridge",
                    "semanticType": "UNKNOWN",
                    "placeLocation": {"latLng": "51.50040°, -0.10000°"},
                }
            },
        },
        {
            "startTime": "2030-07-12T12:00:00.000+01:00",
            "endTime": "2030-07-12T13:00:00.000+01:00",
            "visit": {
                "topCandidate": {
                    "placeId": "ChIJfar",
                    "placeLocation": {"latLng": "51.60000°, -0.10000°"},
                }
            },
        },
        {
            "startTime": "2030-07-20T09:00:00.000+01:00",
            "endTime": "2030-07-20T10:00:00.000+01:00",
            "visit": {
                "topCandidate": {
                    "placeId": "ChIJlater",
                    "placeLocation": {"latLng": "51.50000°, -0.10000°"},
                }
            },
        },
        {
            "startTime": "2030-07-12T11:00:00.000+01:00",
            "endTime": "2030-07-12T12:00:00.000+01:00",
            "timelinePath": [
                {"point": "51.5°, -0.1°", "time": "2030-07-12T11:30:00.000+01:00"}
            ],
        },
    ],
    "rawSignals": [],
    "userLocationProfile": {},
}
IOS_EXPORT = [
    {
        "startTime": "2030-07-13T09:00:00.000+01:00",
        "endTime": "2030-07-13T09:30:00.000+01:00",
        "visit": {
            "hierarchyLevel": "0",
            "probability": "0.9",
            "topCandidate": {
                "placeID": "ChIJios",
                "semanticType": "Unknown",
                "probability": "0.8",
                "placeLocation": "geo:51.500300,-0.100000",
            },
        },
    },
    {
        "startTime": "2030-07-13T09:30:00.000+01:00",
        "endTime": "2030-07-13T10:00:00.000+01:00",
        "activity": {"start": "geo:51.5,-0.1", "end": "geo:51.6,-0.1"},
    },
]


class TimelineTest(AppTest):
    def test_both_export_shapes(self):
        android = tr.read_timeline(ANDROID_EXPORT)
        self.assertEqual(
            [v.place_id for v in android], ["ChIJbridge", "ChIJfar", "ChIJlater"]
        )
        ios = tr.read_timeline(IOS_EXPORT)
        self.assertEqual(
            [(v.place_id, v.point) for v in ios], [("ChIJios", (51.5003, -0.1))]
        )
        with self.assertRaises(tr.TravelError):
            tr.read_timeline({"semanticSegments": "nope"})

    def test_visits_stay_private_with_and_without_a_trip(self):
        export = self.root / "Timeline.json"
        export.write_text(json.dumps(ANDROID_EXPORT))
        state = self.root / "state"
        base = ("--state-dir", str(state), "timeline-visits", str(export))
        with self.assertRaises(tr.TravelError):
            run(*base)
        self.assertIn("0 within", run(*base, "--trip", TRIP))
        self.trip["places"]["bridge"] = {}
        for folder, args in [
            (TRIP, ("--trip", TRIP)),
            ("2030-07-12_2030-07-13", ("--from", "2030-07-12", "--to", "2030-07-13")),
        ]:
            dest = state / "timeline" / folder
            dry = run(*base, *args)
            self.assertIn("2 visits from 2030-07-12 to 2030-07-13; 1 within 100 m", dry)
            self.assertFalse(dest.exists())
            run(*base, *args, "--write")
            self.assertEqual(
                (dest / "visits.csv").read_text().splitlines(),
                [
                    "start,end,place_id,google_place_id",
                    "2030-07-12T10:00+01:00,2030-07-12T11:00+01:00,bridge,ChIJbridge",
                ],
            )
            self.assertEqual((dest / export.name).read_text(), export.read_text())
            self.assertEqual(dest.stat().st_mode & 0o777, 0o700)
        self.assertFalse(self.writes)


if __name__ == "__main__":
    unittest.main()
