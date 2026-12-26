from pathlib import Path
import runpy
import subprocess
import unittest
from unittest import mock


music = runpy.run_path(str(Path(__file__).with_name("music")))
URL = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"


def scutil(stdout, code=0):
    return mock.patch(
        "subprocess.run", return_value=subprocess.CompletedProcess([], code, stdout, "")
    )


class VPNTests(unittest.TestCase):
    def test_youtube_requests_need_the_vpn_connected(self):
        for stdout, code in (("Disconnected\n", 0), ("Connecting\n", 0), ("", 1)):
            with (
                self.subTest(stdout=stdout),
                scutil(stdout, code),
                self.assertRaises(music["VPNRequired"]),
            ):
                music["ytdlp"]("--skip-download", URL)

    def test_connected_vpn_allows_the_request(self):
        with scutil("Connected\nExtended Status <dictionary> {\n"):
            self.assertEqual(music["ytdlp"]("--skip-download", URL)[-1], URL)

    def test_missing_scutil_counts_as_disconnected(self):
        with (
            mock.patch("subprocess.run", side_effect=OSError),
            self.assertRaises(music["VPNRequired"]),
        ):
            music["require_vpn"]()


if __name__ == "__main__":
    unittest.main()
