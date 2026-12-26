#!/usr/bin/env python3
"""Train search for the web app: JSON over HTTP on a Unix socket.

Usage: service.py <socket>

POST /v1/search    one search at a time, with a total time limit
POST /v1/stations  station names while they are typed
GET  /healthz

It stores nothing, reads no private file and never logs a station, a time or a price.
"""

from __future__ import annotations

import datetime as dt
import json
import math
import os
import re
import socket
import socketserver
import stat
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler
from zoneinfo import ZoneInfo

from connection_risk import BOARDING_MINUTES
from imtakt import ImTaktClient
from rail import (
    HTTP_TIMEOUT_SECONDS,
    RailError,
    Station,
    StationNotFound,
    default_http_get_json,
    find_journeys,
    search_time,
)

SCHEMA_VERSION = 1
SOURCE = "imtakt"
SEARCH_SECONDS = 20
STATION_SECONDS = 5
# A server that sends its answer slowly can pass the limit of a request. After this the caller gets an answer.
GRACE_SECONDS = 3
MAX_BODY_BYTES = 4096
DISCARD_SECONDS = 2
MAX_NAME = 100
MAX_EUR = 10_000
MAX_AHEAD = dt.timedelta(days=366)
RESULTS = 6
STATION_ID = re.compile(r"[\w:.\-]{1,160}", re.ASCII)
SEARCH_FIELDS = frozenset(
    ("from", "from_id", "to", "to_id", "arrive_by", "when", "max_eur", "direct")
)


class Refused(Exception):
    """An answer that is not a result. `code` is for the caller and holds no input."""

    def __init__(self, status: int, code: str, field: str | None = None) -> None:
        super().__init__(code)
        self.status = status
        self.body = {"error": code} | ({"field": field} if field else {})


class Provider:
    """The HTTP calls of one request. Together they get `seconds`."""

    def __init__(self, seconds: float, http_json) -> None:
        self.ends = time.monotonic() + seconds
        self.http_json = http_json

    @property
    def left(self) -> float:
        return self.ends - time.monotonic()

    def __call__(self, url, *, data=None):
        if self.left <= 0:
            raise RailError("Out of time")
        timeout = min(HTTP_TIMEOUT_SECONDS, self.left)
        return self.http_json(url, timeout=timeout, data=data)


def read_name(body: dict, field: str) -> str:
    value = body.get(field)
    if not isinstance(value, str) or not value.isprintable():
        raise Refused(400, "invalid", field)
    value = " ".join(value.split())
    if not 2 <= len(value) <= MAX_NAME:
        raise Refused(400, "invalid", field)
    return value


def read_station(body: dict, field: str) -> tuple[str | None, str]:
    name, key = read_name(body, field), body.get(f"{field}_id")
    if key is not None and not (isinstance(key, str) and STATION_ID.fullmatch(key)):
        raise Refused(400, "invalid", field)
    return key, name


def read_time(body: dict, field: str, now: dt.datetime) -> dt.datetime | None:
    """A time without an offset is German time. In the hour that repeats in autumn it is the first one."""
    value = body.get(field)
    if value is None:
        return None
    if not isinstance(value, str) or len(value) > 40 or "T" not in value:
        raise Refused(400, "invalid", field)
    parsed = search_time(value)
    if parsed is None:
        raise Refused(400, "invalid", field)
    # Python cannot convert the first and the last year of its calendar.
    if abs(parsed.year - now.year) > 1:
        raise Refused(400, "past" if parsed.year < now.year else "too_far", field)
    # A fixed offset, because Python compares two times of one zone by their wall clock.
    parsed = dt.datetime.fromisoformat(parsed.isoformat())
    if parsed < now - dt.timedelta(minutes=30):
        raise Refused(400, "past", field)
    if parsed > now + MAX_AHEAD:
        raise Refused(400, "too_far", field)
    return parsed


def read_search(body: dict, now: dt.datetime) -> dict:
    if not SEARCH_FIELDS.issuperset(body):
        raise Refused(400, "invalid")
    origin, destination = read_station(body, "from"), read_station(body, "to")
    if origin == destination:
        raise Refused(400, "same_station", "to")
    deadline, when = read_time(body, "arrive_by", now), read_time(body, "when", now)
    if (deadline is None) == (when is None):
        raise Refused(400, "invalid", "arrive_by")
    max_eur, direct = body.get("max_eur"), body.get("direct", False)
    if max_eur is not None and (
        isinstance(max_eur, bool)
        or not isinstance(max_eur, (int, float))
        or not math.isfinite(max_eur)
        or not 0 <= max_eur <= MAX_EUR
    ):
        raise Refused(400, "invalid", "max_eur")
    if not isinstance(direct, bool):
        raise Refused(400, "invalid", "direct")
    return {
        "stations": (origin, destination),
        "deadline": deadline,
        "when": when.isoformat() if when else None,
        "not_before": when or now,
        "max_eur": max_eur,
        "direct": direct,
    }


class Rail:
    def __init__(
        self,
        http_json=default_http_get_json,
        *,
        now=lambda: dt.datetime.now(dt.timezone.utc),
        search_seconds: float = SEARCH_SECONDS,
        grace_seconds: float = GRACE_SECONDS,
    ) -> None:
        self.http_json = http_json
        self.now = now
        self.search_seconds = search_seconds
        self.grace_seconds = grace_seconds
        self.search_slot = threading.BoundedSemaphore(1)
        self.station_slot = threading.BoundedSemaphore(2)
        self.stations_seen: dict[str, list[dict]] = {}

    def limited(self, slot, seconds: float, work):
        """Runs `work(provider)` within `seconds`. A run that hangs keeps its slot until it ends."""
        if not slot.acquire(blocking=False):
            raise Refused(429, "busy")
        provider = Provider(seconds, self.http_json)
        outcome: list = []

        def run() -> None:
            try:
                outcome.append(work(provider))
            except Refused as error:
                outcome.append(error)
            except RailError:
                late = provider.left <= 0
                outcome.append(
                    Refused(504, "timeout") if late else Refused(502, "provider")
                )
            except Exception as error:
                # The provider can send any shape. The message can hold a station, so only the type is logged.
                print(f"Unexpected answer: {type(error).__name__}", file=sys.stderr)
                outcome.append(Refused(502, "provider"))
            finally:
                slot.release()

        thread = threading.Thread(target=run, daemon=True)
        try:
            thread.start()
        except RuntimeError:
            slot.release()
            raise
        thread.join(seconds + self.grace_seconds)
        if not outcome:
            raise Refused(504, "timeout")
        if isinstance(outcome[0], Refused):
            raise outcome[0]
        return outcome[0]

    def search(self, body: dict) -> dict:
        wanted = read_search(body, self.now())
        stations = wanted.pop("stations")

        def work(provider: Provider) -> dict:
            client = ImTaktClient(provider, station_numbers=False)
            found = []
            for field, (key, name) in zip(("from", "to"), stations):
                try:
                    found.append(
                        Station(key, name) if key else client.resolve_station(name)
                    )
                except StationNotFound:
                    raise Refused(422, "unknown_station", field) from None
            if found[0].id == found[1].id:
                raise Refused(400, "same_station", "to")
            result = find_journeys(client, *found, **wanted, results=RESULTS, rank=True)
            return (
                self.envelope()
                | {"history": "none", "boarding_minutes": BOARDING_MINUTES}
                | ({"when": wanted["when"]} if wanted["when"] else {})
                | result.to_dict()
            )

        return self.limited(self.search_slot, self.search_seconds, work)

    def stations(self, body: dict) -> dict:
        if set(body) != {"query"}:
            raise Refused(400, "invalid")
        query = read_name(body, "query")
        key = query.casefold()
        if key not in self.stations_seen:
            found = self.limited(
                self.station_slot,
                STATION_SECONDS,
                lambda provider: [
                    {"id": station.id, "name": station.name}
                    for station in ImTaktClient(provider).find_stations(query)
                ],
            )
            if len(self.stations_seen) >= 500:
                self.stations_seen.clear()
            self.stations_seen[key] = found
        return self.envelope() | {"stations": self.stations_seen[key]}

    def envelope(self) -> dict:
        return {
            "schema_version": SCHEMA_VERSION,
            "observed_at": self.now().isoformat(timespec="seconds"),
            "source": SOURCE,
        }


class Handler(BaseHTTPRequestHandler):
    timeout = 10
    server_version = "sjel-rail"
    sys_version = ""

    def do_GET(self) -> None:
        if self.path == "/healthz":
            self.answer(200, {"status": "ok"})
        else:
            self.answer(404, {"error": "not_found"})

    def do_POST(self) -> None:
        started = time.monotonic()
        rail: Rail = self.server.rail
        work = {"/v1/search": rail.search, "/v1/stations": rail.stations}.get(self.path)
        if not work:
            self.answer(404, {"error": "not_found"})
            return self.discard_body()
        try:
            status, body = 200, work(self.read_body())
        except Refused as refused:
            status, body = refused.status, refused.body
        self.answer(status, body)
        took = time.monotonic() - started
        if work == rail.search:
            print(f"search {status} {body.get('error', 'ok')} {took:.1f}s", flush=True)
        if status in (411, 413):
            self.discard_body()

    def discard_body(self) -> None:
        """Reads the rest that nobody wants. A caller that still sends would lose the answer when the socket closes."""
        until = time.monotonic() + DISCARD_SECONDS
        try:
            self.connection.shutdown(socket.SHUT_WR)
            while (left := until - time.monotonic()) > 0:
                self.connection.settimeout(left)
                if not self.connection.recv(65536):
                    break
        except OSError:
            pass  # The caller has gone or sends nothing more.

    def read_body(self) -> dict:
        length = self.headers.get("Content-Length", "")
        if not (length.isascii() and length.isdigit()):
            raise Refused(411, "length")
        if len(length) > 9 or int(length) > MAX_BODY_BYTES:
            raise Refused(413, "too_large")
        try:
            body = json.loads(self.rfile.read(int(length)))
        except (ValueError, RecursionError, OSError):
            raise Refused(400, "invalid") from None
        if not isinstance(body, dict):
            raise Refused(400, "invalid")
        return body

    def answer(self, status: int, body: dict) -> None:
        data = json.dumps(body, ensure_ascii=False, allow_nan=False).encode()
        self.close_connection = True
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(data)
        except OSError:
            pass  # The caller has gone.

    def log_message(self, *_args) -> None:
        """The default log holds the request line. `do_POST` logs what is needed."""


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True

    def __init__(self, path: str, rail: Rail) -> None:
        self.rail = rail
        if os.path.lexists(path):
            if not stat.S_ISSOCK(os.lstat(path).st_mode):
                raise SystemExit("The path exists and is not a socket.")
            os.unlink(path)
        # Only the owner and the group may connect.
        before = os.umask(0o117)
        try:
            super().__init__(path, Handler)
        finally:
            os.umask(before)

    def get_request(self):
        # A Unix socket has no client address, and the request handler expects a pair.
        request, _ = super().get_request()
        return request, ("local", 0)


def main(argv: list[str]) -> int:
    if len(argv) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    ZoneInfo(
        "Europe/Berlin"
    )  # Fails now, not in a search, when the time zones are missing.
    with Server(argv[0], Rail()) as server:
        print("Listening", flush=True)
        server.serve_forever()
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except KeyboardInterrupt:
        sys.exit(0)
