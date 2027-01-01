import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from enrich import catalog_match, lead_artist, lines, same_song


def track(**kw):
    return {
        "artist": "Monolink",
        "title": "Burning Sun - Original",
        "album": "Burning Sun",
        "duration_seconds": 502.0,
    } | kw


def result(**kw):
    return {
        "kind": "song",
        "artworkUrl100": "https://x/100x100bb.jpg",
        "artistName": "Monolink",
        "trackName": "Burning Sun",
        "collectionName": "Burning Sun - EP",
        "trackTimeMillis": 502500,
    } | kw


class Matching(unittest.TestCase):
    def test_edition_suffix_and_close_length_match(self):
        self.assertTrue(catalog_match(track(), [result()]))

    def test_other_length_is_not_the_same_recording(self):
        self.assertIsNone(catalog_match(track(), [result(trackTimeMillis=620000)]))

    def test_other_artist_is_rejected(self):
        self.assertIsNone(catalog_match(track(), [result(artistName="Someone Else")]))

    def test_remix_is_not_the_original(self):
        self.assertFalse(
            same_song(
                track(title="Burning Sun"),
                "Burning Sun (ARTBAT Remix)",
                "Monolink",
                502,
            )
        )

    def test_same_remix_in_other_notation_matches(self):
        self.assertTrue(
            same_song(
                track(title="Return to Oz - ARTBAT Remix"),
                "Return to Oz (ARTBAT Remix)",
                "Monolink",
                502,
            )
        )

    def test_exact_title_wins_over_base_title(self):
        exact = result(trackName="Burning Sun - Original", collectionName="Other")
        self.assertIs(catalog_match(track(), [result(), exact]), exact)

    def test_lead_artist_keeps_names_with_commas(self):
        self.assertEqual(lead_artist("Au5, Tasha Baxter"), "Au5")
        self.assertEqual(
            lead_artist("Tyler, The Creator, Kali Uchis"), "Tyler, The Creator"
        )
        self.assertEqual(lead_artist("Above & Beyond"), "Above & Beyond")

    def test_lines_ignore_line_break_style(self):
        self.assertEqual(lines("a\r\nb\rc"), lines("a\nb\nc\n"))


class IsolatedStartTest(unittest.TestCase):
    def test_cli_starts_under_isolated_mode(self):
        # Sjel for Mac runs the script with -I, which leaves the script folder off sys.path.
        script = Path(__file__).with_name("music")
        done = subprocess.run(
            [sys.executable, "-I", str(script), "--help"],
            capture_output=True,
            text=True,
        )
        self.assertEqual(done.returncode, 0, done.stderr)

    def test_isolated_mode_reports_a_youtube_block_for_a_song(self):
        script = Path(__file__).with_name("music")
        with tempfile.TemporaryDirectory() as folder:
            for name, body in {
                "yt-dlp": "echo 'ERROR: Sign in to confirm' >&2; exit 1",
                "ffmpeg": "exit 0",
                "ffprobe": "exit 0",
            }.items():
                tool = Path(folder) / name
                tool.write_text(f"#!/bin/sh\n{body}\n")
                tool.chmod(0o755)
            # The app uses the system Python, which is older than the project's.
            code = (
                "import runpy, sys; m = runpy.run_path(sys.argv[1]);"
                "m['fetch'].__globals__['require_vpn'] = lambda: None;"
                "sys.argv = ['music', 'fetch', 'https://youtu.be/x', sys.argv[2]];"
                "m['main']()"
            )
            python = "/usr/bin/python3" if sys.platform == "darwin" else sys.executable
            done = subprocess.run(
                [python, "-I", "-c", code, str(script), f"{folder}/a.m4a"],
                capture_output=True,
                text=True,
                env={"PATH": f"{folder}:/usr/bin:/bin"},
            )
        self.assertEqual(done.returncode, 1)
        self.assertIn("music: YouTube is challenging", done.stderr)


if __name__ == "__main__":
    unittest.main()
