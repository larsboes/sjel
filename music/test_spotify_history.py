from contextlib import closing
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

from spotify_history import apply, journal_keys, preview, read_history, validate_updates

URI = "spotify:track:0000000000000000000001"
OTHER = "spotify:track:0000000000000000000002"
PID = "ABCDEF0123456789"
DATE = "2020-01-02T03:04:05.000Z"
ADDED = "2026-01-01T03:04:05.000Z"
NATIVE = "2026-02-01T03:04:05.000Z"


class HistoryTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.journal = self.root / "journal.db"
        file = self.root / "Song.m4a"
        file.touch()
        self.track = {
            "persistent_id": PID,
            "path": str(file),
            "title": "Song",
            "artist": "Artist",
            "album": "Album",
            "duration_seconds": 100,
        }
        self.library = {"tracks": [self.track]}
        reference = {
            "type": "track",
            "title": "Song",
            "artist": "Artist",
            "album": "Album",
            "duration_seconds": 100,
            "playlist": "Scope",
            "position": 1,
        }
        self.scope = {uri: [reference | {"spotify_uri": uri}] for uri in (URI, OTHER)}
        self.links = {URI: {(PID, None)}}
        self.stats = {
            PID: {"count": 4, "date": NATIVE, "added": ADDED, "path": str(file)}
        }

    def build_preview(self, events, *, receipts=()):
        return preview(
            self.scope, self.links, events, self.library, self.stats, receipts
        )

    def update(self):
        return validate_updates(
            self.build_preview(({URI}, {}, {URI: {(DATE, 90_000)}}))
        )

    def test_audio_files_are_scoped_deduplicated_and_filter_private_and_skips(self):
        play = {
            "spotify_track_uri": URI,
            "ts": DATE,
            "ms_played": 90_000,
            "reason_end": "trackdone",
        }
        events = [
            play,
            play | {"incognito_mode": True, "ms_played": 99_000},
            play | {"skipped": True, "ms_played": 92_000},
            play | {"reason_end": "fwdbtn", "ms_played": 95_000},
            play | {"spotify_track_uri": OTHER, "incognito_mode": True},
            {"spotify_track_uri": "outside scope", "private_data": "not read"},
        ]
        (self.root / "Streaming_History_Audio_2020.json").write_text(json.dumps(events))
        (self.root / "Streaming_History_Audio_2020_1.json").write_text(
            json.dumps([play | {"ts": "2020-01-02T03:04:05Z"}])
        )
        (self.root / "Streaming_History_Video_2020.json").write_text("not read")
        seen, streams, finished = read_history(self.root, self.scope)
        self.assertEqual(seen, {URI})
        self.assertEqual(len(streams[URI]), 3)
        self.assertEqual(finished[URI], {(DATE, 90_000)})

    def test_preview_keeps_local_plays_filters_short_and_new_plays_and_reviews_unverified(
        self,
    ):
        plan = self.build_preview(
            (
                {URI, OTHER},
                {},
                {
                    URI: {(DATE, 90_000), (DATE, 89_999), (ADDED, 100_000)},
                    OTHER: {(DATE, 100_000)},
                },
            )
        )
        self.assertEqual(plan["counts"]["plays_to_add"], 1)
        self.assertEqual(plan["counts"]["plays_on_or_after_date_added"], 1)
        self.assertEqual(plan["updates"][0]["after"], {"count": 5, "date": NATIVE})
        self.assertEqual([r["status"] for r in plan["review"]], ["review_edition"])
        self.assertEqual(plan["review"][0]["candidates"], [self.track])
        self.assertEqual(
            self.build_preview(({URI}, {}, {}), receipts={PID})["counts"][
                "journaled_tracks"
            ],
            1,
        )

    def test_two_uris_bound_to_the_same_music_recording_need_review(self):
        self.links[OTHER] = {(PID, None)}
        plan = self.build_preview(({URI, OTHER}, {}, {}))
        self.assertFalse(plan["updates"])
        self.assertEqual(
            {r["reason"] for r in plan["review"]},
            {"multiple Spotify URIs point to this Music track"},
        )

    def test_stale_preview_does_not_reserve_or_write(self):
        updates = self.update()
        self.stats[PID]["count"] += 1
        with (
            patch("spotify_history.music_stats", return_value=self.stats),
            patch("spotify_history.write_music") as write,
        ):
            with self.assertRaisesRegex(ValueError, "changed since the preview"):
                apply(updates, self.journal)
        write.assert_not_called()
        self.assertEqual(journal_keys(self.journal), set())

    def test_a_different_live_file_never_reaches_the_writer(self):
        updates = self.update()
        other = self.root / "Other audio.m4a"
        other.touch()
        self.stats[PID]["path"] = str(other)
        with (
            patch("spotify_history.music_stats", return_value=self.stats),
            patch("spotify_history.write_music") as write,
        ):
            with self.assertRaisesRegex(ValueError, "Music file changed"):
                apply(updates, self.journal)
        write.assert_not_called()

    def test_interrupted_apply_reserves_first_and_only_allows_same_preview(self):
        updates = self.update()
        self.assertEqual(journal_keys(self.journal), ())
        alias = self.root / "Same audio.m4a"
        alias.hardlink_to(self.track["path"])
        self.stats[PID]["path"] = str(alias)
        after = {PID: updates[0]["after"] | {"added": ADDED, "path": str(alias)}}
        with (
            patch(
                "spotify_history.music_stats",
                side_effect=[self.stats, self.stats, after],
            ) as read,
            patch(
                "spotify_history.write_music",
                side_effect=[ValueError("interrupted"), None],
            ) as write,
        ):
            with self.assertRaisesRegex(ValueError, "retry only with the same preview"):
                apply(updates, self.journal)
            self.assertEqual(journal_keys(self.journal), {URI, PID})
            with closing(sqlite3.connect(self.journal)) as conn:
                self.assertEqual(
                    conn.execute("SELECT done FROM backfill").fetchone(), (0,)
                )
            with self.assertRaisesRegex(ValueError, "refusing to add twice"):
                apply(
                    [updates[0] | {"after": {"count": 99, "date": NATIVE}}],
                    self.journal,
                )
            self.assertEqual(apply(updates, self.journal)["plays_added"], 1)
            write.assert_called_with(
                [updates[0] | {"live_path": str(alias)}], resume=True
            )
            self.assertTrue(apply(updates, self.journal)["already_applied"])
            self.assertEqual((write.call_count, read.call_count), (2, 3))

    def test_plan_rejects_duplicate_rows_and_date_outside_backfill(self):
        (row,) = self.update()
        for rows in ([row, row], [row | {"last_spotify_play": ADDED}]):
            with self.assertRaisesRegex(ValueError, "invalid playback update"):
                validate_updates({"version": 1, "updates": rows})


if __name__ == "__main__":
    unittest.main()
