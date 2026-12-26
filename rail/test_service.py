"""Offline tests of the search service. The provider is a function, and the socket is a real one."""

import _test_home  # noqa: F401  (first: points HOME at a temp folder)
import contextlib
import copy
import datetime as dt
import http.client
import io
import json
import socket
import stat
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

import rail
import service

FIXTURES = Path(__file__).parent / "fixtures"
# Recorded on 2026-12-23: Köln Hbf to München Hbf, arrival by 15:00 on 2027-01-12. Shortened, with simpler IDs.
PLAN = json.loads((FIXTURES / "imtakt-plan.json").read_text())
# Recorded on 2026-12-23: Köln Hbf to Hamburg Hbf, arrival by 14:00 on 2027-01-14.
FLIXTRAIN = json.loads((FIXTURES / "imtakt-plan-flixtrain.json").read_text())
FIND = json.loads((FIXTURES / "imtakt-find.json").read_text())
ANSWER = json.loads((FIXTURES / "search-answer.json").read_text())
NOW = dt.datetime(2027, 1, 11, 9, tzinfo=dt.timezone.utc)
SEARCH = {
    "from": "Köln Hbf",
    "from_id": "de_s8kb7syxp",
    "to": "München Hbf",
    "to_id": "de_sh1n78qk8",
    "arrive_by": "2027-01-12T15:00",
}


def ride(
    start, end, *, origin="A", destination="B", line="ICE 1", run=None, operator=None
):
    def stop(name):
        return {"id": name, "name": name, "parentStopId": name}

    return {
        "origin": stop(origin),
        "destination": stop(destination),
        "plannedDeparture": start,
        "departure": start,
        "plannedArrival": end,
        "arrival": end,
        "line": {"name": line, "mode": "rail", "operator": operator},
        "runId": run or line,
    }


def journey(*legs, price=None):
    offer = {"price": price} if price else {}
    return {"transfers": len(legs) - 1, "legs": list(legs), "offer": offer}


def euro(amount):
    return {"amount": amount, "currency": "EUR", "source": "retailer"}


def provider(first, backup=()):
    """Answers a search with `first` and the lookup of a backup with `backup`."""
    calls = []

    def request(url, *, timeout, data=None):
        calls.append((url, data))
        return {
            "journeys": list(first if "arrive" in data or len(calls) == 1 else backup)
        }

    request.calls = calls
    return request


def search(http_json, now=NOW, **changes):
    body = {k: v for k, v in (SEARCH | changes).items() if v is not None}
    return service.Rail(http_json, now=lambda: now).search(body)


class TestSearch(unittest.TestCase):
    def refused(self, http_json=None, **changes):
        with self.assertRaises(service.Refused) as caught:
            search(http_json or provider([]), **changes)
        return caught.exception.status, caught.exception.body

    def test_recorded_answer_gives_a_recommendation_and_a_backup(self):
        request = provider(PLAN["journeys"], PLAN["journeys"])
        found = search(request)
        first = found["journeys"][found["recommended_index"]]
        self.assertEqual((first["lines"], first["transfers"]), ("ICE 513", 0))
        self.assertEqual(first["arrival_margin_minutes"], 151)
        self.assertTrue(first["booking_url"].startswith("https://www.bahn.de/"))
        self.assertEqual(found["backup"]["from"], "Köln Hbf")
        self.assertTrue(found["backup"]["within_deadline"])
        # The backup with a change of 2 minutes in Stuttgart is not chosen.
        self.assertEqual(
            found["backup"]["journey"]["lines"], "S19 -> ICE 103 -> ICE 593"
        )
        self.assertEqual(
            (found["schema_version"], found["source"], found["history"]),
            (1, "imtakt", "none"),
        )
        self.assertEqual(found["observed_at"], "2027-01-11T09:00:00+00:00")
        # The web app tests its page against the same file (web/src/lib/server/journeys).
        self.assertEqual(found, ANSWER)
        # No lookup of the names or of the EVA number of each change.
        self.assertEqual(len(request.calls), 2)
        risks = [r for j in found["journeys"] for r in j["transfer_risks"]]
        self.assertTrue(risks)
        self.assertEqual({r["hold_probability"] for r in risks}, {None})

    def test_deadline_just_met_and_just_missed(self):
        plan = [
            journey(ride("2027-01-12T09:00:00Z", "2027-01-12T14:00:00Z", line="ICE 1")),
            journey(ride("2027-01-12T09:01:00Z", "2027-01-12T14:01:00Z", line="ICE 2")),
        ]
        found = search(provider(plan))
        self.assertEqual([j["lines"] for j in found["journeys"]], ["ICE 1"])
        self.assertEqual(found["journeys"][0]["arrival_margin_minutes"], 0)
        self.assertIsNone(found["backup"])
        self.assertTrue(found["backup_checked"])

    def test_a_safe_connection_beats_a_direct_train_with_a_small_margin(self):
        found = search(
            provider(FLIXTRAIN["journeys"]),
            arrive_by="2027-01-14T14:00",
            to="Hamburg Hbf",
        )
        lines = [(j["lines"], j["arrival_margin_minutes"]) for j in found["journeys"]]
        # The latest arrival without a short change, then the other trains.
        self.assertEqual(lines[0], ("RB48 -> ICE 555 -> ICE 684", 62))
        self.assertEqual(lines[1], ("RE1 -> ICE 206", 165))
        self.assertEqual(lines[-1], ("FLX20", 14))
        self.assertEqual(len(lines), 6)
        self.assertEqual(found["min_margin_minutes"], 30)

    def test_the_margin_is_kept_at_30_minutes_and_not_at_29(self):
        plan = [
            journey(
                ride(
                    f"2027-01-12T11:{m}:00Z", f"2027-01-12T13:{m}:00Z", line=f"ICE {m}"
                )
            )
            for m in (20, 30, 31)
        ]
        lines = [j["lines"] for j in search(provider(plan))["journeys"]]
        self.assertEqual(lines, ["ICE 30", "ICE 20", "ICE 31"])

    def test_the_order_of_concerns_above_the_margin(self):
        def option(line, end, price, change=None):
            if change is None:
                return journey(
                    ride("2027-01-12T08:00:00Z", end, line=line), price=euro(price)
                )
            return journey(
                ride(
                    "2027-01-12T08:00:00Z",
                    "2027-01-12T09:00:00Z",
                    line=line,
                    destination="M",
                ),
                ride(f"2027-01-12T09:{change}:00Z", end, origin="M"),
                price=euro(price),
            )

        plan = [
            option("over budget", "2027-01-12T13:20:00Z", 90),
            option("short change", "2027-01-12T13:15:00Z", 20, "02"),
            option("change", "2027-01-12T13:10:00Z", 20, "10"),
            option("direct", "2027-01-12T11:00:00Z", 20),
            option("later direct", "2027-01-12T11:30:00Z", 20),
            option("small margin", "2027-01-12T13:31:00Z", 20),
        ]
        found = search(provider(plan), max_eur=50)
        self.assertEqual(
            [j["legs"][0]["line_name"] for j in found["journeys"]],
            [
                "later direct",
                "direct",
                "change",
                "short change",
                "over budget",
                "small margin",
            ],
        )

    def test_frequent_trains_need_a_second_look_for_the_margin(self):
        late = [
            journey(
                ride(
                    f"2027-01-12T13:{m}:00Z",
                    f"2027-01-12T13:{m + 10}:00Z",
                    line=f"S {m}",
                )
            )
            for m in (35, 45)
        ]
        early = journey(
            ride("2027-01-12T13:15:00Z", "2027-01-12T13:25:00Z", line="S 15")
        )
        asked = []

        def request(url, *, timeout, data=None):
            if "arrive" not in data:
                return {"journeys": []}
            asked.append(data["arrive"])
            return {"journeys": late if len(asked) == 1 else [early]}

        lines = [j["lines"] for j in search(request)["journeys"]]
        self.assertEqual(lines, ["S 15", "S 35", "S 45"])
        self.assertEqual(
            asked, ["2027-01-12T15:00:00+01:00", "2027-01-12T14:30:00+01:00"]
        )

    def test_without_the_margin_the_largest_one_wins(self):
        plan = [
            journey(
                ride("2027-01-12T12:00:00Z", f"2027-01-12T13:{m}:00Z", line=f"ICE {m}")
            )
            for m in (50, 40)
        ]
        found = search(provider(plan))
        self.assertEqual([j["lines"] for j in found["journeys"]], ["ICE 40", "ICE 50"])
        self.assertEqual(found["journeys"][0]["arrival_margin_minutes"], 20)

    def test_tickets_of_two_issuers_are_not_one_ticket(self):
        flix = {"operator": "FlixTrain-de", "line": "FLX 1"}
        first = ride(
            "2027-01-12T08:00:00Z",
            "2027-01-12T09:00:00Z",
            destination="M",
            operator="DB Regio AG NRW",
        )
        plan = [
            journey(
                first,
                ride(
                    "2027-01-12T09:20:00Z", "2027-01-12T13:00:00Z", origin="M", **flix
                ),
            ),
            journey(
                first,
                ride(
                    "2027-01-12T09:10:00Z",
                    "2027-01-12T11:00:00Z",
                    origin="M",
                    line="ICE 2",
                    operator="DB Fernverkehr AG",
                ),
            ),
            journey(ride("2027-01-12T08:00:00Z", "2027-01-12T10:00:00Z", **flix)),
        ]
        for changes in ({}, {"arrive_by": None, "when": "2027-01-12T09:00"}):
            request = provider(plan, plan)
            found = {j["lines"]: j for j in search(request, **changes)["journeys"]}
            issuers = {line: j["ticket_issuers"] for line, j in found.items()}
            self.assertEqual(
                issuers,
                {
                    "FLX 1": ["FlixTrain"],
                    "ICE 1 -> ICE 2": ["DB"],
                    "ICE 1 -> FLX 1": ["DB", "FlixTrain"],
                },
            )
            self.assertEqual(list(found)[-1], "ICE 1 -> FLX 1")

    def test_no_train_in_time_has_no_recommendation(self):
        found = search(provider([]))
        self.assertEqual((found["journeys"], found["recommended_index"]), ([], None))

    def test_midnight(self):
        plan = [journey(ride("2027-01-12T22:30:00Z", "2027-01-13T00:10:00Z"))]
        found = search(provider(plan), arrive_by="2027-01-13T01:30")
        first = found["journeys"][0]
        self.assertEqual(first["departure"], "2027-01-12T23:30:00+01:00")
        self.assertEqual(first["arrival"], "2027-01-13T01:10:00+01:00")
        self.assertEqual(first["arrival_margin_minutes"], 20)

    def test_clock_change_in_spring(self):
        # 01:30 to 03:30 on 28 March 2027 takes one hour.
        plan = [journey(ride("2027-03-28T00:30:00Z", "2027-03-28T01:30:00Z"))]
        found = search(provider(plan), arrive_by="2027-03-28T04:00")
        first = found["journeys"][0]
        self.assertEqual(first["arrival"], "2027-03-28T03:30:00+02:00")
        self.assertEqual(
            (first["duration_min"], first["arrival_margin_minutes"]), (60, 30)
        )

    def test_clock_change_in_autumn(self):
        now = dt.datetime(2027, 10, 30, 9, tzinfo=dt.timezone.utc)
        plan = [journey(ride("2027-10-30T23:30:00Z", "2027-10-31T02:30:00Z"))]
        found = search(provider(plan), now, arrive_by="2027-10-31T04:00")
        first = found["journeys"][0]
        self.assertEqual(
            (first["duration_min"], first["arrival_margin_minutes"]), (180, 30)
        )
        # 02:30 comes twice. The first one counts, so a train at the second one is late.
        plan = [journey(ride("2027-10-30T23:30:00Z", "2027-10-31T01:20:00Z"))]
        found = search(provider(plan), now, arrive_by="2027-10-31T02:30")
        self.assertEqual(found["arrive_by"], "2027-10-31T02:30:00+02:00")
        self.assertEqual(found["journeys"], [])

    def test_a_missing_price_is_not_within_the_budget(self):
        plan = [
            journey(ride("2027-01-12T08:00:00Z", "2027-01-12T12:00:00Z", line="ICE 1")),
            journey(
                ride("2027-01-12T08:30:00Z", "2027-01-12T13:00:00Z", line="ICE 2"),
                price=euro(39.9),
            ),
            journey(
                ride("2027-01-12T08:10:00Z", "2027-01-12T11:00:00Z", line="ICE 3"),
                price=euro(99),
            ),
        ]
        found = search(provider(plan), max_eur=50)
        self.assertEqual(
            [
                (j["lines"], j["price_eur"], j["budget_status"])
                for j in found["journeys"]
            ],
            [
                ("ICE 2", 39.9, "within_budget"),
                ("ICE 1", None, "unpriced"),
                ("ICE 3", 99, "over_budget"),
            ],
        )

    def test_leave_at_prefers_the_earliest_arrival_without_a_short_change(self):
        change = {"destination": "M"}, {"origin": "M"}
        plan = [
            journey(ride("2027-01-12T06:59:00Z", "2027-01-12T09:00:00Z", line="ICE 0")),
            journey(
                ride(
                    "2027-01-12T07:00:00Z",
                    "2027-01-12T08:00:00Z",
                    line="ICE 1",
                    **change[0],
                ),
                ride(
                    "2027-01-12T08:04:00Z",
                    "2027-01-12T10:00:00Z",
                    line="ICE 2",
                    **change[1],
                ),
            ),
            journey(
                ride(
                    "2027-01-12T07:10:00Z",
                    "2027-01-12T08:10:00Z",
                    line="ICE 3",
                    **change[0],
                ),
                ride(
                    "2027-01-12T08:15:00Z",
                    "2027-01-12T10:30:00Z",
                    line="ICE 4",
                    **change[1],
                ),
            ),
        ]
        request = provider(plan)
        found = search(request, arrive_by=None, when="2027-01-12T08:00")
        self.assertEqual(
            [j["lines"] for j in found["journeys"]],
            ["ICE 3 -> ICE 4", "ICE 1 -> ICE 2"],
        )
        self.assertEqual(found["recommended_index"], 0)
        self.assertNotIn("arrive_by", found)
        self.assertEqual(request.calls[0][1]["at"], "2027-01-12T08:00:00+01:00")

    def test_a_train_that_has_left_is_not_an_option(self):
        plan = [journey(ride("2027-01-11T08:59:00Z", "2027-01-11T10:00:00Z"))]
        self.assertEqual(
            search(provider(plan), arrive_by="2027-01-11T12:00")["journeys"], []
        )

    def test_the_same_train_is_not_a_change(self):
        plan = [
            journey(
                ride(
                    "2027-01-12T08:00:00Z",
                    "2027-01-12T09:00:00Z",
                    destination="M",
                    run="x",
                ),
                ride(
                    "2027-01-12T09:02:00Z", "2027-01-12T10:00:00Z", origin="M", run="x"
                ),
            )
        ]
        (risk,) = search(provider(plan))["journeys"][0]["transfer_risks"]
        self.assertEqual(risk["status"], "same_train")

    def test_direct_only_takes_the_trains_close_to_the_deadline(self):
        plan = [
            journey(
                ride(
                    f"2027-01-12T{h:02}:00:00Z",
                    f"2027-01-12T{h + 1:02}:00:00Z",
                    line=f"ICE {h}",
                )
            )
            for h in range(3, 13)
        ]
        found = search(provider(plan), direct=True)
        self.assertEqual(
            {j["lines"] for j in found["journeys"]}, {f"ICE {h}" for h in range(7, 13)}
        )

    def test_provider_timeout_error_and_malformed_answers(self):
        def slow(url, *, timeout, data=None):
            raise rail.RailError("late")

        answers = {
            502: [
                mock.Mock(side_effect=rail.RailError("HTTP 500 with Köln Hbf")),
                mock.Mock(return_value=[]),
                mock.Mock(return_value={"journeys": "none"}),
                mock.Mock(return_value={"journeys": [{"legs": [{"line": 3}]}]}),
            ]
        }
        for request in answers[502]:
            log = io.StringIO()
            with contextlib.redirect_stderr(log):
                self.assertEqual(self.refused(request), (502, {"error": "provider"}))
            self.assertNotIn("Köln", log.getvalue())
        late = service.Rail(slow, now=lambda: NOW, search_seconds=0)
        with self.assertRaises(service.Refused) as caught:
            late.search(SEARCH)
        self.assertEqual(caught.exception.status, 504)

    def test_a_failed_backup_lookup_keeps_the_result(self):
        def request(url, *, timeout, data=None):
            if "arrive" not in data:
                raise rail.RailError("HTTP 500")
            return PLAN

        found = search(request)
        self.assertEqual(found["recommended_index"], 0)
        self.assertEqual((found["backup"], found["backup_checked"]), (None, False))

    def test_names_are_looked_up_and_an_unknown_one_is_named(self):
        def request(url, *, timeout, data=None):
            if url.endswith("/v1/find"):
                known = data["query"] == "Koeln"
                return {
                    "best": {"stopId": "k", "name": "Köln Hbf", "confidence": 1}
                    if known
                    else None
                }
            return PLAN

        self.assertEqual(
            self.refused(request, **{"from": "Koeln", "from_id": None, "to_id": None}),
            (422, {"error": "unknown_station", "field": "to"}),
        )

    def test_invalid_input(self):
        for changes, status_and_field in [
            ({"from": ""}, "from"),
            ({"from": "a\nb"}, "from"),
            ({"to": "x" * 101}, "to"),
            ({"to_id": "../x y"}, "to"),
            ({"arrive_by": "2027-01-12"}, "arrive_by"),
            ({"arrive_by": "tomorrowT"}, "arrive_by"),
            ({"arrive_by": 5}, "arrive_by"),
            ({"arrive_by": None}, "arrive_by"),
            ({"when": "2027-01-12T10:00"}, "arrive_by"),
            ({"max_eur": -1}, "max_eur"),
            ({"max_eur": float("nan")}, "max_eur"),
            ({"max_eur": True}, "max_eur"),
            ({"direct": "yes"}, "direct"),
        ]:
            with self.subTest(changes):
                self.assertEqual(
                    self.refused(**changes),
                    (400, {"error": "invalid", "field": status_and_field}),
                )
        self.assertEqual(self.refused(other=1), (400, {"error": "invalid"}))
        for changes, code in [
            ({"arrive_by": "2027-01-10T10:00"}, "past"),
            ({"arrive_by": "0001-01-01T00:00"}, "past"),
            ({"arrive_by": "2028-02-01T10:00"}, "too_far"),
            ({"arrive_by": "9999-12-31T23:59"}, "too_far"),
            ({"to": "Köln Hbf", "to_id": "de_s8kb7syxp"}, "same_station"),
        ]:
            self.assertEqual(self.refused(**changes)[1]["error"], code)

    def test_stations_are_railway_stations_and_remembered(self):
        request = mock.Mock(return_value=FIND)
        app = service.Rail(request, now=lambda: NOW)
        names = [s["name"] for s in app.stations({"query": "munch"})["stations"]]
        self.assertEqual(names[0], "München Hbf")
        self.assertNotIn("Munch", names)  # A bus stop in France.
        app.stations({"query": "Munch"})
        self.assertEqual(request.call_count, 1)


class TestSocket(unittest.TestCase):
    def serve(self, app):
        folder = tempfile.TemporaryDirectory(dir="/tmp")
        self.addCleanup(folder.cleanup)
        self.path = f"{folder.name}/http.sock"
        server = service.Server(self.path, app)
        threading.Thread(target=server.serve_forever, args=(0.01,), daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)

    def send(self, method, path, body=None, headers=None):
        connection = http.client.HTTPConnection("rail", timeout=5)
        connection.sock = socket.socket(socket.AF_UNIX)
        connection.sock.connect(self.path)
        connection.request(method, path, body, headers or {})
        response = connection.getresponse()
        answer = response.status, json.loads(response.read())
        connection.close()
        return answer

    def test_a_second_search_is_refused_while_one_runs(self):
        entered, leave = threading.Event(), threading.Event()

        def request(url, *, timeout, data=None):
            entered.set()
            leave.wait(5)
            return copy.deepcopy(PLAN)

        self.serve(service.Rail(request, now=lambda: NOW))
        first = []
        log = io.StringIO()
        with contextlib.redirect_stdout(log):
            thread = threading.Thread(
                target=lambda: first.append(
                    self.send("POST", "/v1/search", json.dumps(SEARCH))
                )
            )
            thread.start()
            self.assertTrue(entered.wait(5))
            self.assertEqual(
                self.send("POST", "/v1/search", json.dumps(SEARCH)),
                (429, {"error": "busy"}),
            )
            self.assertEqual(self.send("GET", "/healthz"), (200, {"status": "ok"}))
            leave.set()
            thread.join(5)
            self.assertEqual(first[0][0], 200)
            self.assertEqual(
                self.send("POST", "/v1/search", json.dumps(SEARCH))[0], 200
            )
        self.assertIn("search 200 ok", log.getvalue())
        for private in ("Köln", "München", "15:00", "de_s8kb7syxp"):
            self.assertNotIn(private, log.getvalue())

    def test_a_hanging_provider_gets_an_answer_and_keeps_the_slot(self):
        leave = threading.Event()
        self.addCleanup(leave.set)

        def request(url, *, timeout, data=None):
            leave.wait(5)
            return PLAN

        self.serve(
            service.Rail(
                request, now=lambda: NOW, search_seconds=0.05, grace_seconds=0.05
            )
        )
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(
                self.send("POST", "/v1/search", json.dumps(SEARCH)),
                (504, {"error": "timeout"}),
            )
            self.assertEqual(
                self.send("POST", "/v1/search", json.dumps(SEARCH))[0], 429
            )

    def test_oversized_and_broken_requests(self):
        self.serve(service.Rail(mock.Mock(side_effect=AssertionError), now=lambda: NOW))
        with contextlib.redirect_stdout(io.StringIO()):
            for body, headers, status in [
                ("", {"Content-Length": "5000"}, 413),
                ("", {"Content-Length": "9" * 40}, 413),
                ("", {"Content-Length": "-1"}, 411),
                ("{", None, 400),
                ("[" * 4000, None, 400),
                ("[]", None, 400),
            ]:
                self.assertEqual(
                    self.send("POST", "/v1/search", body, headers)[0], status
                )
            self.assertEqual(self.send("POST", "/v1/other", "{}")[0], 404)
            self.assertEqual(self.send("GET", "/v1/search")[0], 404)

    def test_a_refused_caller_that_still_sends_gets_the_answer(self):
        self.serve(service.Rail())
        with contextlib.redirect_stdout(io.StringIO()):
            for path, size, status in (("other", 2, b"404"), ("search", 5000, b"413")):
                with socket.socket(socket.AF_UNIX) as caller:
                    caller.settimeout(5)
                    caller.connect(self.path)
                    head = f"POST /v1/{path} HTTP/1.1\r\nContent-Length: {size}\r\n\r\n"
                    caller.sendall(head.encode())
                    answer = caller.recv(1000)  # The server has answered.
                    caller.sendall(b"x" * size)
                    self.assertIn(status, answer.split(b"\r\n")[0])

    def test_the_socket_is_closed_to_others_and_replaces_only_a_socket(self):
        self.serve(service.Rail())
        self.assertEqual(stat.S_IMODE(Path(self.path).stat().st_mode), 0o660)
        service.Server(self.path, service.Rail()).server_close()
        other = Path(self.path).with_name("file")
        other.write_text("keep")
        with self.assertRaises(SystemExit):
            service.Server(str(other), service.Rail())
        self.assertEqual(other.read_text(), "keep")


def test_a_stopped_transfer_is_a_rail_error():
    with mock.patch("urllib.request.urlopen", side_effect=TimeoutError("timed out")):
        try:
            rail.default_http_get_json("https://example.com")
        except rail.RailError as error:
            assert "timed out" in str(error)
        else:
            raise AssertionError
