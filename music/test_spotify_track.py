from pathlib import Path
import runpy
import unittest


metadata = runpy.run_path(str(Path(__file__).with_name("music")))[
    "spotify_track_metadata"
]


class SpotifyTrackTests(unittest.TestCase):
    def test_reads_release_without_stripping_edition(self):
        page = """
            <meta property="og:type" content="music.song">
            <meta property="og:title" content="Stay &amp; Listen - Radio Edit">
            <meta property="og:description" content="A, B · The Album (Expanded Edition) · Song · 2014">
            <meta name="music:duration" content="412">
        """
        self.assertEqual(
            metadata(page),
            {
                "title": "Stay & Listen - Radio Edit",
                "artist": "A, B",
                "album": "The Album (Expanded Edition)",
                "duration": 412,
            },
        )

    def test_fails_closed_for_non_tracks_and_incomplete_metadata(self):
        for page in (
            "",
            '<meta property="og:type" content="music.album">',
            '<meta property="og:type" content="music.song">',
        ):
            with self.subTest(page=page), self.assertRaises(ValueError):
                metadata(page)
