import plistlib
import sys
import tempfile
import threading
import unittest
import urllib.request
import zipfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import install_link

BASE = "https://mac.example.ts.net:8443"


class InstallLinkTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.site = Path(temporary.name) / "site"
        self.site.mkdir()
        app = Path(temporary.name) / "Sjel.app"
        (app / "Watch/SjelWatch.app").mkdir(parents=True)
        (app / "Watch/SjelWatch.app/SjelWatch").write_text("watch")
        info = {
            "CFBundleIdentifier": "io.example.sjel",
            "CFBundleVersion": "2",
            "CFBundleName": "Sjel",
        }
        (app / "Info.plist").write_bytes(plistlib.dumps(info))
        install_link.write_site(app, self.site, BASE)

    def test_site_points_the_iphone_at_the_whole_app(self):
        manifest = plistlib.loads((self.site / install_link.MANIFEST_FILE).read_bytes())
        item = manifest["items"][0]
        self.assertEqual(item["assets"][0]["url"], f"{BASE}/Sjel.ipa")
        self.assertEqual(item["metadata"]["bundle-identifier"], "io.example.sjel")
        names = zipfile.ZipFile(self.site / install_link.APP_FILE).namelist()
        self.assertIn("Payload/Sjel.app/Watch/SjelWatch.app/SjelWatch", names)
        page = (self.site / "index.html").read_text()
        self.assertIn("url=https%3A%2F%2Fmac.example.ts.net%3A8443%2Fmanifest", page)

    def test_only_the_app_download_counts(self):
        downloaded = threading.Event()
        server = ThreadingHTTPServer(
            ("127.0.0.1", 0), install_link.site_handler(self.site, downloaded)
        )
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        address = f"http://127.0.0.1:{server.server_port}"
        with patch.object(sys, "stderr"):
            with urllib.request.urlopen(f"{address}/manifest.plist") as reply:
                self.assertEqual(reply.headers["Content-Type"], "text/xml")
                reply.read()
            self.assertFalse(downloaded.is_set())
            with urllib.request.urlopen(f"{address}/Sjel.ipa") as reply:
                reply.read()
            self.assertTrue(downloaded.wait(2))


if __name__ == "__main__":
    unittest.main()
