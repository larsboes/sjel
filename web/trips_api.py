"""What `export-trips`, `export-life`, `move-trips`, `move-records`, `record`, `render-room` and `send-scans` share: the address of the app and its answers.

An error never holds content of a record.
"""

from __future__ import annotations

import argparse
import json
import urllib.error
import urllib.request
from pathlib import Path
from urllib.parse import urlsplit

URL_FILE = Path.home() / ".config/sjel/web-url"
TIMEOUT = 60


class Failed(Exception):
    """A problem with a text for the owner."""


def base_url(text: str) -> str:
    url = urlsplit(text)
    local = url.scheme == "http" and url.hostname in ("127.0.0.1", "localhost")
    if not url.hostname or not (url.scheme == "https" or local):
        raise argparse.ArgumentTypeError("use an https address, or http on localhost")
    return f"{url.scheme}://{url.netloc}"


def choose_url(given: str | None) -> str:
    """The address, printed before the first request, so nobody sends to the node by accident."""
    try:
        url = given or base_url(URL_FILE.read_text().strip())
    except (OSError, argparse.ArgumentTypeError):
        raise Failed(f"Give an address, or write it to {URL_FILE}.") from None
    print(f"app: {url}", flush=True)
    return url


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """The records are private, so they go only to the address that was given."""

    def redirect_request(self, *args: object) -> None:
        return None


def call(
    url: str, path: str, body: dict | bytes | None = None, method: str | None = None
) -> dict:
    """GET, or POST with a body, or another `method`. Bytes go as a file, everything else as JSON."""
    try:
        return json.loads(ask(url, path, body, method))
    except ValueError:
        raise Failed("The answer of the app is not valid JSON.") from None


def download(url: str, path: str) -> bytes:
    return ask(url, path)


def ask(
    url: str, path: str, body: dict | bytes | None = None, method: str | None = None
) -> bytes:
    is_file = isinstance(body, bytes)
    request = urllib.request.Request(
        url + path,
        data=body if is_file or body is None else json.dumps(body).encode(),
        headers={
            "Content-Type": "application/octet-stream"
            if is_file
            else "application/json",
            "X-Sjel": "1",
        },
        method=method,
    )
    opener = urllib.request.build_opener(NoRedirect)
    try:
        with opener.open(request, timeout=TIMEOUT) as answer:
            return answer.read()
    except urllib.error.HTTPError as exc:
        with exc:
            try:
                reason, known = json.loads(exc.read())["error"], True
            except (ValueError, KeyError, TypeError):
                reason, known = exc.reason, False
        # The app names what it does not find. Without a name the address itself is missing.
        if exc.code in (404, 405) and not known:
            reason = "This release cannot do that. Release the web app first."
        raise Failed(f"The app answered {exc.code}: {reason}") from None
    except OSError as exc:
        raise Failed(f"Cannot reach {url}: {getattr(exc, 'reason', exc)}") from None
