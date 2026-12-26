from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import unittest


music = runpy.run_path(str(Path(__file__).with_name("music")))
parse_tracklist = music["parse_tracklist"]
find_tracklist = music["find_tracklist"]


class TracklistParseTests(unittest.TestCase):
    def test_reads_the_common_comment_forms(self):
        text = """Tracklist:
01. [0:00] Artist A - First
2) (3:42) - Artist B – Second
1:02:05 | Third
Artist D - Fourth 1:10:00
ID - ID
"""
        self.assertEqual(
            parse_tracklist(text, quiet=True),
            [
                (0, "Artist A", "First"),
                (222, "Artist B", "Second"),
                (3725, "", "Third"),
                (4200, "Artist D", "Fourth"),
            ],
        )

    def test_keeps_a_plain_tracklist_file_unchanged(self):
        text = "0:00 First track\n3:42 Second artist - Second track\n"
        self.assertEqual(
            parse_tracklist(text, quiet=True),
            [(0, "", "First track"), (222, "Second artist", "Second track")],
        )


class FindTracklistTests(unittest.TestCase):
    TRACKLIST = "0:00 A - One\n4:00 B - Two\n8:30 C - Three\n"

    def test_picks_the_longest_ordered_tracklist(self):
        comments = [
            "1:02:33 that drop",
            self.TRACKLIST + "12:00 D - Four",
            self.TRACKLIST,
        ]
        self.assertEqual(len(find_tracklist(comments, duration=3600)), 4)

    def test_rejects_scattered_timestamps(self):
        comments = ["4:00 best part\n0:30 also this\n9:00 and this", "1:00 wow"]
        self.assertEqual(find_tracklist(comments, duration=3600), [])

    def test_strips_a_capitalised_label_but_not_a_mix_name(self):
        text = (
            "0:00 A - Ten [ATLANTIC (WARNER MUSIC)]\n3:00 B - Two [Extended Mix]\n"
            "6:00 C - Three [DRUMCODE]"
        )
        self.assertEqual(
            [title for _s, _a, title in find_tracklist([text])],
            ["Ten", "Two [Extended Mix]", "Three"],
        )

    def test_drops_tracks_past_the_end_of_the_video(self):
        self.assertEqual(find_tracklist([self.TRACKLIST], duration=500), [])


class SetFolderTests(unittest.TestCase):
    def test_style_folders_sit_one_level_inside_dj_sets(self):
        from sets import set_folder

        self.assertEqual(set_folder(""), "DJ Sets")
        self.assertEqual(set_folder("House & Melodic"), "DJ Sets/House & Melodic")
        with self.assertRaises(ValueError):
            set_folder("Techno/Berlin")


@unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "needs FFmpeg")
class SplitTests(unittest.TestCase):
    def test_set_cuts_are_tagged_gapless(self):
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp) / "set.m4a"
            subprocess.run(
                [
                    "ffmpeg",
                    "-loglevel",
                    "error",
                    "-f",
                    "lavfi",
                    "-i",
                    "sine=d=6",
                    "-c:a",
                    "aac",
                    str(source),
                ],
                check=True,
            )
            out = Path(temp) / "album"
            music["_split_into"](
                source, [(0, "A", "One"), (3, "B", "Two")], "Set", "DJ", "", out
            )
            for cut in sorted(out.glob("*.m4a")):
                tags = subprocess.run(
                    [
                        "ffprobe",
                        "-v",
                        "error",
                        "-show_entries",
                        "format_tags=gapless_playback",
                        "-of",
                        "default=nw=1:nk=1",
                        str(cut),
                    ],
                    capture_output=True,
                    text=True,
                    check=True,
                ).stdout.strip()
                self.assertEqual(tags, "1", cut.name)


if __name__ == "__main__":
    unittest.main()
