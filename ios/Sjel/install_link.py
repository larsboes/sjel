"""Offers a signed build to the iPhone over Tailscale, for when Xcode cannot reach the phone.

The iPhone installs from a manifest over HTTPS (`itms-services`). The server listens only on this Mac,
and a foreground `tailscale serve` gives it an HTTPS address inside the tailnet. Both end with the script.
"""

from __future__ import annotations

import html
import json
import plistlib
import shutil
import subprocess
import tempfile
import threading
import time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import quote

HTTPS_PORT = 8443
OFFER_SECONDS = 15 * 60
# The iPhone can ask for the app again after the first download, so the link stays up this long.
AFTER_DOWNLOAD_SECONDS = 60
APP_FILE = "Sjel.ipa"
MANIFEST_FILE = "manifest.plist"


class LinkError(Exception):
    """A failure with a message for the user."""


def write_site(app: Path, folder: Path, base_url: str) -> None:
    """Writes the app archive, its manifest and the install page to `folder`."""
    info = plistlib.loads((app / "Info.plist").read_bytes())
    name = info.get("CFBundleDisplayName") or info["CFBundleName"]
    with tempfile.TemporaryDirectory() as staging:
        payload = Path(staging) / "Payload"
        # ditto keeps the symlinks and modes that the signature covers.
        subprocess.run(["ditto", str(app), str(payload / app.name)], check=True)
        subprocess.run(
            ["ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent"]
            + [str(payload), str(folder / APP_FILE)],
            check=True,
        )
    manifest = {
        "items": [
            {
                "assets": [
                    {"kind": "software-package", "url": f"{base_url}/{APP_FILE}"}
                ],
                "metadata": {
                    "bundle-identifier": info["CFBundleIdentifier"],
                    "bundle-version": info["CFBundleVersion"],
                    "kind": "software",
                    "title": name,
                },
            }
        ]
    }
    (folder / MANIFEST_FILE).write_bytes(plistlib.dumps(manifest))
    link = "itms-services://?action=download-manifest&url=" + quote(
        f"{base_url}/{MANIFEST_FILE}", safe=""
    )
    built = time.strftime(
        "%Y-%m-%d %H:%M", time.localtime((app / "Info.plist").stat().st_mtime)
    )
    (folder / "index.html").write_text(
        f"""<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<title>Install {html.escape(name)}</title>
<style>
body {{ font: 1.1rem system-ui; max-width: 30rem; margin: 15vh auto; padding: 0 1.5rem }}
a {{ display: block; padding: 1rem; border-radius: 1rem; background: #0a63d8; color: #fff; text-align: center }}
</style>
<h1>{html.escape(name)}</h1>
<p>Build from {built}.</p>
<p><strong>Do not install during a Sjel night or nap.</strong> Installing stops it, and this page cannot check.</p>
<a href="{html.escape(link)}">Install</a>
</html>
"""
    )


def tailnet_name() -> str:
    """This Mac's HTTPS name in the tailnet."""
    try:
        result = subprocess.run(
            ["tailscale", "status", "--json"],
            capture_output=True,
            text=True,
            check=True,
            timeout=10,
        )
        names = json.loads(result.stdout).get("CertDomains")
    except (OSError, subprocess.SubprocessError, ValueError) as error:
        raise LinkError("Tailscale does not answer on this Mac.") from error
    if not names:
        raise LinkError("Tailscale has no HTTPS name for this Mac. Turn on HTTPS.")
    return names[0]


def site_handler(folder: Path, downloaded: threading.Event):
    class Handler(SimpleHTTPRequestHandler):
        extensions_map = {
            ".html": "text/html; charset=utf-8",
            ".plist": "text/xml",
            ".ipa": "application/octet-stream",
        }

        def __init__(self, *args, **kwargs):
            super().__init__(*args, directory=str(folder), **kwargs)

        def copyfile(self, source, outputfile):
            super().copyfile(source, outputfile)
            if self.path == f"/{APP_FILE}":
                downloaded.set()

    return Handler


def offer(app: Path) -> bool:
    """Serves the app until the iPhone has downloaded it or the time is over. True after a download."""
    if not shutil.which("tailscale"):
        raise LinkError("The tailscale command is not installed.")
    base_url = f"https://{tailnet_name()}:{HTTPS_PORT}"
    downloaded = threading.Event()
    with tempfile.TemporaryDirectory() as site:
        folder = Path(site)
        write_site(app, folder, base_url)
        server = ThreadingHTTPServer(("127.0.0.1", 0), site_handler(folder, downloaded))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        proxy = subprocess.Popen(
            ["tailscale", "serve", f"--https={HTTPS_PORT}"]
            + [f"http://127.0.0.1:{server.server_port}"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            time.sleep(1)
            if proxy.poll() is not None:
                raise LinkError(
                    f"tailscale serve stopped: {proxy.stderr.read().strip()}"
                )
            minutes = OFFER_SECONDS // 60
            print(
                f"Open this on the iPhone within {minutes} minutes, with Tailscale on:\n{base_url}/",
                flush=True,
            )
            if downloaded.wait(OFFER_SECONDS):
                print("The iPhone downloaded the app.", flush=True)
                time.sleep(AFTER_DOWNLOAD_SECONDS)
        finally:
            proxy.terminate()
            proxy.wait()
            server.shutdown()
            server.server_close()
    return downloaded.is_set()
