import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from runpy import run_path
from types import SimpleNamespace
from unittest.mock import patch

from audit import audit
from queue_fetch import (
    QueueState,
    complete_import,
    find_import,
    ledger_lock,
    pending_import,
    pick,
    read_ledger,
    record_submission,
    roll_day,
    yt_json,
)
from youtube import YouTubeBlocked

CLI = run_path(str(Path(__file__).with_name("music")))
URI = "spotify:track:0123456789ABCDEFGHIJKL"
# Verbatim yt-dlp error, 2026-12-22. The marker is more than 300 characters before the end.
BOT_CHECK = (
    "ERROR: [youtube] kFe1T5flqYM: Sign in to confirm you’re not a bot. This helps protect our "
    "community. Use --cookies-from-browser or --cookies for the authentication. See  "
    "https://github.com/yt-dlp/yt-dlp/wiki/FAQ#how-do-i-pass-cookies-to-yt-dlp  for how to manually "
    "pass cookies. Also see  https://github.com/yt-dlp/yt-dlp/wiki/Extractors#exporting-youtube-cookies"
    "  for tips on effectively exporting YouTube cookies\n"
)


def row(title="Nevada", artist="Vicetone, Cozi Zuehlsdorff", seconds=208.0):
    return {"title": title, "artist": artist, "seconds": seconds}


def meta(
    track="Nevada (feat. Cozi Zuehlsdorff)",
    artists=("Vicetone", "Cozi Zuehlsdorff"),
    duration=209,
    description="Provided to YouTube by TuneCore\n\nNevada",
):
    return {
        "track": track,
        "artists": list(artists),
        "duration": duration,
        "description": description,
    }


def track(pid, title="Loser", artist="Tame Impala", duration=223, path=""):
    return {
        "persistent_id": pid,
        "title": title,
        "artist": artist,
        "album": "",
        "duration_seconds": duration,
        "path": path,
    }


class PickTests(unittest.TestCase):
    def pick_one(self, spotify, *probed):
        videos = dict(zip("AB", probed))
        return pick(
            spotify, [{"id": key} for key in videos], lambda url: videos[url[-1]]
        )

    def test_accepts_only_label_audio_with_matching_title_artist_and_length(self):
        self.assertEqual(
            self.pick_one(row(), meta())[0], "https://music.youtube.com/watch?v=A"
        )
        self.assertIsNone(self.pick_one(row(), meta(description="Lyrics by a fan"))[0])
        self.assertIsNone(self.pick_one(row(), meta(duration=230))[0])
        self.assertIsNone(self.pick_one(row(), meta(artists=("Someone Else",)))[0])
        self.assertIsNone(self.pick_one(row(seconds=None), meta())[0])
        self.assertIsNone(pick(row(), [], None)[0])

    def test_escaped_and_joined_youtube_artists_still_match(self):
        video = meta("Alive feat. Lara Woolf", ("Case &amp; Point, Lara Woolf",), 191)
        self.assertIsNotNone(
            self.pick_one(row("Alive", "Case & Point, Lara Woolf", 190.0), video)[0]
        )

    def test_second_result_is_probed_when_the_first_is_another_edition(self):
        slowed = meta(track="Nevada (Slowed + Reverb)", duration=272)
        self.assertEqual(
            self.pick_one(row(), slowed, meta())[0],
            "https://music.youtube.com/watch?v=B",
        )

    def test_edition_and_featuring_differences_still_need_the_same_length(self):
        spotify = row(
            "Alive feat. Lara Woolf - Original Mix", "Case & Point, Lara Woolf", 190.0
        )
        video = meta(
            "Alive (feat. Lara Woolf) [Original Mix]",
            ("Case & Point", "Lara Woolf"),
            191,
        )
        self.assertIsNotNone(self.pick_one(spotify, video)[0])

    def test_keeps_edition_labels_when_the_durations_are_equal(self):
        spotify = row("Nevada - Radio Edit")
        wrong = meta("Nevada (Club Remix)", duration=208)
        unlabelled = meta("Nevada", duration=208)
        right = meta("Nevada [Radio Edit]", duration=208)
        notes = []
        self.assertIsNone(pick(spotify, [{"id": "A"}], lambda _: wrong, notes)[0])
        self.assertEqual(notes[0]["reason"], "edition differs or is missing")
        self.assertIsNone(self.pick_one(spotify, unlabelled)[0])
        self.assertEqual(
            self.pick_one(spotify, wrong, right)[0],
            "https://music.youtube.com/watch?v=B",
        )


class RecoveryTests(unittest.TestCase):
    def setUp(self):
        folder = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, {"SMIVERK_MUSIC_QUEUE_DIR": folder}))
        self.ledger = Path(folder) / "ledger.json"
        self.file = Path(folder) / "track.m4a"
        self.file.write_bytes(b"staged recording bytes")
        self.targets = [{"name": "A", "id": "A1"}, {"name": "B", "id": "B1"}]
        record_submission(
            self.ledger,
            row() | {"spotify_uri": URI, "playlists": "A | B"},
            "https://music.youtube.com/watch?v=fixture",
            self.targets,
            "worker",
            self.file,
        )
        self.pending = pending_import(self.ledger)
        self.candidate = track(
            "NEW", "Nevada", "Vicetone, Cozi Zuehlsdorff", 209, str(self.file)
        )
        self.enterContext(
            patch("queue_fetch.tracks_with_marker", return_value=[self.candidate])
        )

    def test_recovers_after_watch_submission_without_repeating_the_file(self):
        with patch("queue_fetch.add_to_playlists", return_value=[]) as append:
            result = complete_import(self.ledger, [], self.pending)
        append.assert_called_once_with("NEW", self.targets)
        self.assertEqual(
            (result["status"], read_ledger(self.ledger)[0]["persistent_id"]),
            ("verified", "NEW"),
        )

    def test_partial_append_and_accounting_can_each_be_retried(self):
        memberships = set()

        def interrupted_add(pid, targets):
            self.assertEqual(pid, "NEW")
            memberships.add(targets[0]["id"])
            raise ValueError("Music stopped during the second append")

        with (
            patch("queue_fetch.add_to_playlists", side_effect=interrupted_add),
            self.assertRaisesRegex(ValueError, "second"),
        ):
            complete_import(self.ledger, [], self.pending)
        self.assertEqual(memberships, {"A1"})

        def resume_add(pid, targets):
            self.assertEqual(pid, "NEW")
            return [
                {"status": "already present" if t["id"] in memberships else "added"}
                for t in targets
            ]

        with patch("queue_fetch.add_to_playlists", side_effect=resume_add):
            result = complete_import(
                self.ledger, read_ledger(self.ledger), self.pending
            )
        self.assertEqual(
            [r["status"] for r in result["playlist_changes"]],
            ["already present", "added"],
        )
        self.assertEqual(len(read_ledger(self.ledger)), 1)
        with QueueState() as state:
            state["requested"] = 1
        with (
            patch("queue_fetch.acknowledge_import", side_effect=OSError("interrupted")),
            self.assertRaises(OSError),
        ):
            CLI["finish_queue_import"](self.ledger, self.pending, result)
        CLI["finish_queue_import"](self.ledger, self.pending, result)
        self.assertIsNone(pending_import(self.ledger))
        with QueueState() as state:
            self.assertEqual(
                (state["requested"], state["imported_today"], len(state["recent"])),
                (0, 1, 1),
            )

    def test_refuses_missing_ambiguous_stale_or_changed_files(self):
        self.assertIsNone(find_import(self.pending, []))
        for candidates, pid in (
            ([self.candidate, self.candidate], None),
            ([self.candidate], "OLD"),
        ):
            with self.assertRaises(ValueError):
                find_import(self.pending, candidates, pid)
        self.file.write_bytes(b"different recording bytes")
        with self.assertRaisesRegex(ValueError, "does not match"):
            complete_import(self.ledger, [], self.pending)
        self.assertEqual(read_ledger(self.ledger), [])

    def test_worker_and_direct_run_cannot_hold_the_same_ledger(self):
        with (
            ledger_lock(self.ledger),
            self.assertRaisesRegex(ValueError, "another operation"),
        ):
            with ledger_lock(self.ledger):
                self.fail("acquired the same ledger lock twice")


class AuditTests(unittest.TestCase):
    def test_set_cuts_are_never_duplicates_but_songs_are(self):
        library = {
            "tracks": [track("A"), track("B"), track("C"), track("D")],
            "playlists": [
                {"name": "Set 1", "order": ["C"], "folder": "DJ Sets"},
                {"name": "Set 2", "order": ["D"], "folder": "DJ Sets/Techno"},
                {"name": "Good vibes", "order": ["A"], "folder": ""},
            ],
        }
        report = audit(library)
        self.assertEqual(
            [[t["persistent_id"] for t in g] for g in report["possible_duplicates"]],
            [["A", "B"]],
        )
        self.assertEqual([t["persistent_id"] for t in report["in_no_playlist"]], ["B"])
        self.assertEqual(len(report["missing_file"]), 4)

    def test_audit_reports_ledger_tracks_that_still_have_playlist_ids_but_lost_their_files(
        self,
    ):
        with tempfile.TemporaryDirectory() as folder:
            media = Path(folder) / "local.m4a"
            media.touch()
            library = {
                "tracks": [track("LOCAL", path=str(media))],
                "playlists": [
                    {"name": "Mix", "order": ["LOCAL", "STALE"], "folder": ""}
                ],
            }
            links = {
                "available": {("LOCAL", None)},
                "missing": {("STALE", None)},
                "legacy path": {(None, str(media))},
            }
            report = audit(library, links)
            self.assertEqual(report["missing_file"], [])
            self.assertEqual(report["ledger_without_local_file"], ["missing"])


class QueueStateTests(unittest.TestCase):
    def command(self, *args):
        result = subprocess.run(
            [sys.executable, CLI["__file__"], "queue", *args],
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_state_persists_under_the_lock_and_counts_reset_each_day(self):
        with (
            tempfile.TemporaryDirectory() as folder,
            patch.dict(os.environ, {"SMIVERK_MUSIC_QUEUE_DIR": folder}),
        ):
            with QueueState() as state:
                self.assertEqual((state["requested"], state["status"]), (0, "idle"))
                state |= {"requested": 10, "day": "2026-11-29", "imported_today": 40}
            with QueueState() as state:
                self.assertEqual(state["requested"], 10)
                roll_day(state, "2026-11-30")
                self.assertEqual(state["imported_today"], 0)

    def test_batch_counts_verified_progress_not_daily_or_playlist_totals(self):
        with (
            tempfile.TemporaryDirectory() as folder,
            patch.dict(os.environ, {"SMIVERK_MUSIC_QUEUE_DIR": folder}),
        ):
            root = Path(folder)
            layout = root / "layout.json"
            layout.write_text(json.dumps({"playlist_ids": {"Mix": "1234567890ABCDEF"}}))
            queue = root / "queue.csv"
            queue.write_text(
                "artist,title,spotify_seconds,spotify_url,playlists\n"
                f"Artist,Song,120,{URI},Mix\n"
            )
            self.command(
                "setup",
                "--csv",
                queue,
                "--ledger",
                root / "ledger.json",
                "--layout",
                layout,
            )
            with QueueState() as state:
                state.update(pid=os.getpid(), status="running", imported_today=7)

            first = self.command("add", "4")
            self.assertEqual(
                (first["batch_playlist"], first["batch_total"]), ("Mix", 4)
            )
            with QueueState() as state:
                state["requested"] -= 1
            added = self.command("add", "2")
            self.assertEqual((added["batch_total"], added["requested"]), (6, 5))
            self.assertEqual(self.command("resume")["batch_total"], 6)
            self.assertEqual(self.command("stop")["batch_total"], 0)
            self.assertEqual(self.command("add", "3")["batch_total"], 3)

    def test_review_retry_migrates_old_misses_without_clearing_another_track(self):
        other = "spotify:track:0ABCDEFGHIJKLMNPQRSTUV"
        with (
            tempfile.TemporaryDirectory() as folder,
            patch.dict(os.environ, {"SMIVERK_MUSIC_QUEUE_DIR": folder}),
        ):
            root = Path(folder)
            queue = root / "queue.csv"
            queue.write_text(
                "artist,title,spotify_seconds,spotify_url,playlists\n"
                f"An Artist,A Song,120,https://open.spotify.com/track/{URI.rsplit(':', 1)[1]},Mix\n"
                f"An Artist,Another Song,130,https://open.spotify.com/track/{other.rsplit(':', 1)[1]},Mix\n"
            )
            self.command("setup", "--csv", queue, "--ledger", root / "ledger.json")
            (root / "state.json").write_text(json.dumps({"no_source": [URI, other]}))
            self.assertEqual(set(self.command("review")), {URI, other})
            result = self.command("retry", "--track", URI)
            self.assertFalse(result["worker_running"])
            self.assertEqual(result["no_source"], [other])
            self.assertEqual(self.command("review", "--track", URI), {})

    def test_named_queues_share_budget_not_ledger_and_next_uses_live_limit(self):
        from datetime import date

        with (
            tempfile.TemporaryDirectory() as folder,
            patch.dict(os.environ, {"SMIVERK_MUSIC_QUEUE_DIR": folder}),
        ):
            root = Path(folder)
            other = "spotify:track:0ABCDEFGHIJKLMNPQRSTUV"
            queue = root / "songs.csv"
            queue.write_text(
                "artist,title,spotify_seconds,spotify_url,playlists\n"
                f"A,Song,120,{URI},Mix\nB,Song,120,{other},Mix\n"
            )
            ledger = root / "mix.json"
            ledger.write_text(json.dumps([{"spotify": URI}]))
            (root / "config.json").write_text(
                json.dumps(
                    {
                        "queue": str(queue),
                        "ledger": str(ledger),
                        "daily_limit": 3,
                        "pause": 45,
                    }
                )
            )
            self.command("setup", "--name", "Mix", "--csv", queue, "--ledger", ledger)
            self.command(
                "setup",
                "--name",
                "Ranked",
                "--csv",
                queue,
                "--ledger",
                root / "ranked.json",
            )
            with QueueState() as state:
                state.update(day=date.today().isoformat(), imported_today=3)
            mix = self.command("select", "--name", "Mix")
            self.assertEqual(
                (mix["queue_names"], mix["imported"], mix["next_count"]),
                (["Mix", "Ranked"], 1, 0),
            )
            with QueueState() as state:
                state["day"] = "2001-01-01"
            self.assertEqual(self.command("status")["next_count"], 1)
            ranked = self.command("select", "--name", "Ranked")
            self.assertEqual(
                (ranked["imported"], ranked["next_count"], ranked["requested"]),
                (0, 2, 0),
            )
            with QueueState() as state:
                state["imported_today"] = 2
            cmd = CLI["cmd_queue"]
            args = SimpleNamespace(action="next", name="Mix", local=None)
            with (
                patch.dict(cmd.__globals__, {"start_queue_worker": lambda state: None}),
                patch("builtins.print"),
            ):
                with self.assertRaisesRegex(ValueError, "queue changed"):
                    cmd(args)
                args.name = "Ranked"
                cmd(args)
                with self.assertRaisesRegex(ValueError, "no batch"):
                    cmd(args)
            self.assertEqual(self.command("status")["requested"], 1)
            select = SimpleNamespace(action="select", name="Mix", local=None)
            with self.assertRaisesRegex(ValueError, "finish or stop"):
                cmd(select)
            self.command("stop")
            (root / "ranked.pending.json").write_text('{"id":"in-flight"}')
            with self.assertRaisesRegex(ValueError, "pending file"):
                cmd(select)

    def work(self, stderr, songs=5):
        """Run the worker on a queue where every yt-dlp call fails with this error."""
        calls = []

        def run(command, **_):
            calls.append(command)
            return subprocess.CompletedProcess(command, 1, "", stderr)

        with (
            tempfile.TemporaryDirectory() as folder,
            patch.dict(os.environ, {"SMIVERK_MUSIC_QUEUE_DIR": folder}),
            patch.dict(CLI["run_queue"].__globals__, {"require_vpn": lambda: None}),
            patch("subprocess.run", run),
        ):
            root = Path(folder)
            queue = root / "queue.csv"
            queue.write_text(
                "artist,title,spotify_seconds,spotify_url,playlists\n"
                + "".join(f"Artist,Song,120,{URI[:-1]}{n},Mix\n" for n in range(songs))
            )
            with QueueState() as state:
                state["requested"] = songs
            status, message = CLI["run_queue"](
                {"queue": queue, "ledger": root / "ledger.json", "pause": 0}
            )
            with QueueState() as state:
                self.assertEqual((state["requested"], state["review"]), (songs, {}))
        return status, message, len(calls)

    def test_bot_check_or_rate_limit_stops_the_worker_at_the_first_request(self):
        for stderr in (BOT_CHECK, "ERROR: HTTP Error 429: Too Many Requests\n"):
            with self.subTest(stderr=stderr):
                status, message, calls = self.work(stderr)
                self.assertEqual((status, calls), ("blocked", 1))
                self.assertIn("Switch VPN server", message)

    def test_unknown_errors_stop_the_worker_after_three_songs_in_a_row(self):
        status, message, calls = self.work("ERROR: new challenge wording\n")
        self.assertEqual((status, calls), ("blocked", 3))
        self.assertIn("new challenge wording", message)

    def test_failed_songs_are_not_reported_as_done(self):
        status, message, _ = self.work("ERROR: Video unavailable\n", songs=2)
        self.assertEqual(status, "interrupted")
        self.assertIn("2 song(s) failed", message)

    def test_blocked_download_is_not_retried(self):
        failed = subprocess.CompletedProcess([], 1, "", BOT_CHECK)
        with (
            tempfile.TemporaryDirectory() as folder,
            patch.dict(CLI["fetch"].__globals__, {"require_vpn": lambda: None}),
            patch("subprocess.run", return_value=failed) as run,
            self.assertRaises(YouTubeBlocked),
        ):
            CLI["fetch"](
                "https://music.youtube.com/watch?v=x", Path(folder) / "song.m4a"
            )
        self.assertEqual(run.call_count, 1)

    def test_other_errors_keep_the_start_of_the_message(self):
        failed = subprocess.CompletedProcess(
            [], 1, "", "ERROR: Video unavailable" + " x" * 400
        )
        with (
            patch("subprocess.run", return_value=failed),
            self.assertRaisesRegex(ValueError, "Video unavailable"),
        ):
            yt_json("url")


if __name__ == "__main__":
    unittest.main()
