"""web/check-live with an invented app on this Mac. Each fault must be found, and nothing here contacts a node."""

import json
import sys
import threading
import urllib.error
import unittest
from contextlib import redirect_stderr, redirect_stdout
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from io import StringIO
from unittest.mock import patch

from test_trips import load

STRICT = "default-src 'none'; script-src 'self'"
PLACE = {"id": "p1", "name": "Invented Pier", "lat": 50.1, "lon": 7.1}
WALLS = [
    {"x1": 0, "y1": 0, "x2": 4, "y2": 0},
    {"x1": 4, "y1": 0, "x2": 4, "y2": 3},
    {"x1": 4, "y1": 3, "x2": 0, "y2": 0},
]


def pack(value):
    """The way SvelteKit sends data: a list of values that refer to each other by number."""
    flat = []

    def add(one):
        at = len(flat)
        flat.append(None)
        if isinstance(one, dict):
            flat[at] = {key: add(part) for key, part in one.items()}
        elif isinstance(one, list):
            flat[at] = [add(part) for part in one]
        else:
            flat[at] = one
        return at

    add(value)
    return flat


class LiveTests(unittest.TestCase):
    def setUp(self):
        self.live = load("check-live")
        self.policy = STRICT
        self.trip = {
            "id": "t1",
            "plan": {
                "days": [
                    {"items": [{"id": "i1", "kind": "activity", "place_id": "p1"}]}
                ],
            },
            "places": {"p1": dict(PLACE)},
            "gear": {"g1": {}},
            "packing": [{"item_id": "g1"}, {"item_id": None}],
        }
        self.plan = {"walls": WALLS, "pieces": [{"x": 1, "y": 1}]}
        self.pages = {
            "/": '<h1>Home</h1><a href="/trips">Trips</a> <a class="x" href="/rooms?a=1">Rooms</a>'
            '<a href="https://example.invalid/x">Out</a><script src="/a.js"></script>',
            "/trips": '<h1 class="big">Trips</h1><a href="./trips/t1">Invented</a>',
            "/trips/t1": "<h1>Invented Week</h1>",
            "/rooms": '<h1>Rooms</h1><a href="/rooms/Invented%20flat/2026-01-31">Plan</a>',
            "/rooms/Invented%20flat/2026-01-31": "<h1>Plan</h1>",
        }
        self.script = ("text/javascript", "run()")
        self.splat = None
        self.asked = []
        self.moved = {}
        test = self

        class App(BaseHTTPRequestHandler):
            def do_GET(self):
                test.asked.append(self.path)
                if self.path in test.moved:
                    self.send_response(307)
                    self.send_header("Location", test.moved[self.path])
                    self.end_headers()
                    return
                kind, body = test.answer(self.path)
                self.send_response(200 if body else 404)
                self.send_header("Content-Type", kind)
                self.send_header("Content-Security-Policy", test.policy)
                self.end_headers()
                self.wfile.write((body or "").encode())

            def log_message(self, *args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), App)
        threading.Thread(target=server.serve_forever, args=(0.01,), daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.url = f"http://127.0.0.1:{server.server_port}"

    def answer(self, path):
        data = {"type": "data", "data": pack({"plan": self.plan, "splat": self.splat})}
        answers = {
            "/healthz": {"commit": "abc1234"},
            "/api/trips": [{"id": "t1"}],
            "/api/trips/t1": self.trip,
            "/rooms/Invented%20flat/2026-01-31/__data.json": {"nodes": [None, data]},
        }
        if path in answers:
            return "application/json", json.dumps(answers[path])
        if path == "/a.js":
            return self.script
        return "text/html; charset=utf-8", self.pages.get(path)

    def check(self, *args):
        with redirect_stdout(StringIO()) as out, redirect_stderr(StringIO()) as err:
            code = self.live.main([self.url, *args])
        text = out.getvalue() + err.getvalue()
        self.assertNotIn("Invented", text)
        return code, text

    def test_a_good_app_passes_and_every_page_is_read(self):
        code, text = self.check("--commit", "abc1234")
        self.assertEqual((code, "no problem" in text), (0, True), text)
        self.assertLessEqual(self.pages.keys(), set(self.asked))
        self.assertIn("1 trips, 1 stops, 2 packed lines, 1 rooms, 1 pieces", text)

    def test_the_files_of_a_page_that_moved_belong_to_its_new_address(self):
        self.moved = {"/plans/old/place/note": "/plans/p1"}
        self.pages["/trips"] += '<a href="/plans/old/place/note">Moved</a>'
        self.pages["/plans/p1"] = '<h1>Plan</h1><script src="../a.js"></script>'
        code, text = self.check()
        self.assertEqual((code, "no problem" in text), (0, True), text)
        self.pages["/plans/p1"] = '<h1>Plan</h1><script src="../gone.js"></script>'
        code, text = self.check()
        self.assertEqual((code, "/gone.js: not a usable file" in text), (1, True), text)

    def test_a_lost_connection_names_the_page_and_the_error(self):
        whole = self.live.urllib.request.urlopen

        def lost(url, timeout):
            if "/rooms/" in url:
                raise urllib.error.URLError(ConnectionResetError("Invented flat"))
            return whole(url, timeout=timeout)

        with patch.object(self.live.urllib.request, "urlopen", lost):
            code, text = self.check()
        self.assertEqual(code, 2)
        self.assertIn(
            "did not answer for /rooms/…/2026-01-31 (ConnectionResetError)", text
        )

    def test_only_a_trained_room_needs_a_readable_splat(self):
        path = "/rooms/Invented%20flat/2026-01-31/splat"
        self.assertEqual(self.check()[0], 0)
        self.assertNotIn(path, self.asked)
        self.splat = {"source": "a" * 64}
        for content in [None, "not a splat", "PK\x03\x04archive"]:
            self.pages[path] = content
            code, text = self.check()
            self.assertIn("1 trained views", text)
            self.assertEqual(
                code, 0 if content and content.startswith("PK") else 1, text
            )

    def test_each_fault_is_found(self):
        def item(test):
            return test.trip["plan"]["days"][0]["items"][0]

        faults = {
            "/trips/…: status 404": lambda t: t.pages.pop("/trips/t1"),
            "0 main headings": lambda t: t.pages.update({"/rooms": "<h2>Rooms</h2>"}),
            "content security policy": lambda t: setattr(t, "policy", ""),
            "not a usable file": lambda t: setattr(t, "script", ("text/html", "x")),
            "a place that is missing": lambda t: item(t).update(place_id="gone"),
            "not on the earth": lambda t: t.trip["places"]["p1"].update(lat=91),
            "gear that is missing": lambda t: t.trip.update(gear={}),
            "outside the walls": lambda t: t.plan["pieces"][0].update(x=9),
            "fewer than three walls": lambda t: t.plan.update(walls=WALLS[:2]),
        }
        for text, break_it in faults.items():
            with self.subTest(text):
                self.doCleanups()
                self.setUp()
                break_it(self)
                code, found = self.check()
                self.assertEqual(code, 1, found)
                self.assertIn(text, found)

    def test_another_release_is_a_problem(self):
        code, text = self.check("--commit", "def5678")
        self.assertEqual((code, "def5678 does not run" in text), (1, True))


if __name__ == "__main__":
    sys.exit(unittest.main())
