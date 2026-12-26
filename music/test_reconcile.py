import csv
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import reconcile as reconcile_module
from reconcile import MUSIC_SNAPSHOT, read_ledgers, read_plan, reconcile, snapshot_music


def uri(n):
    return f"spotify:track:{n:022}"


def source(
    position,
    title="Loser",
    artist="Tame Impala",
    *,
    id=None,
    duration=183,
    kind="track",
):
    return {
        "position": position,
        "spotify_uri": uri(id if id is not None else position),
        "title": title,
        "artist": artist,
        "album": "",
        "duration_seconds": duration,
        "type": kind,
    }


class ReconcileTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def track(
        self, pid, title="Loser", artist="Tame Impala", album="Deadbeat", duration=183
    ):
        path = self.root / f"{pid}.m4a"
        path.touch()
        return {
            "persistent_id": pid,
            "title": title,
            "artist": artist,
            "album": album,
            "duration_seconds": duration,
            "path": str(path),
        }

    def compare(
        self,
        sources,
        tracks,
        links=None,
        order=None,
        total=None,
        other_playlists=(),
        playlist_id=None,
    ):
        playlists = (
            [{"name": "Playlist", "persistent_id": "P1", "order": order}]
            if order is not None
            else []
        )
        library = {
            "tracks": tracks,
            "total": len(tracks),
            "playlists": playlists + list(other_playlists),
        }
        return reconcile(
            "Playlist",
            sources,
            library,
            links or {},
            spotify_total=total,
            playlist_id=playlist_id,
        )

    def test_verified_releases_and_repeated_positions_preserve_order(self):
        a, b = self.track("A", album="Loser"), self.track("B")
        links = {uri(1): {(None, a["path"])}, uri(2): {("B", b["path"])}}
        rows = [source(1), source(2), source(3, id=1)]
        good = self.compare(rows, [a, b], links, ["A", "B", "A"], 3)
        self.assertEqual(
            good["counts"],
            {"reuse": 3, "needs_source": 0, "review_edition": 0, "skip": 0},
        )
        self.assertTrue(good["music_playlist"]["full_source_order_verified"])
        wrong_order = self.compare(rows, [a, b], links, ["A", "A", "B"], 3)[
            "music_playlist"
        ]
        self.assertFalse(wrong_order["full_source_order_verified"])
        self.assertEqual(wrong_order["unaccounted_music_entries"], {})
        missing = self.compare(rows, [a, b], links, ["A", "B", "X"], 3)[
            "music_playlist"
        ]
        self.assertEqual(missing["reusable_positions_missing"], [3])
        self.assertEqual(missing["unaccounted_music_entries"], {"X": 1})

    def test_partial_preview_does_not_claim_a_full_match(self):
        a = self.track("A")
        links = {uri(1): {("A", a["path"])}}
        for expected in (None, 213):
            report = self.compare([source(1)], [a], links, ["A"], expected)
            self.assertFalse(report["source"]["source_complete"])
            self.assertTrue(report["music_playlist"]["equals_reusable_sequence"])
            self.assertFalse(report["music_playlist"]["full_source_order_verified"])
        self.assertFalse(
            self.compare([source(2)], [], total=2)["source"]["source_complete"]
        )
        with self.assertRaisesRegex(ValueError, "last supplied position"):
            self.compare([source(2)], [], total=1)

    def test_metadata_only_matches_and_live_editions_require_review(self):
        live = self.track(
            "A",
            title="adore u",
            artist="Fred again.., Obongjayar",
            album="Rooftop Live",
            duration=278,
        )
        studio = self.track(
            "B", title="adore u (Acoustic Version)", artist="Fred again..", album="EP"
        )
        unrelated = self.track("C", title="adore u", artist="Unrelated")
        rows = [
            source(1, "adore u", "Fred again.. & Obongjayar"),
            source(2, "Unheard", "Other"),
            source(3, "Interview", "Other", kind="episode"),
        ]
        report = self.compare(rows, [live, studio, unrelated])
        a, b, c = report["positions"]
        self.assertEqual(
            [a["status"], b["status"], c["status"]],
            ["review_edition", "needs_source", "skip"],
        )
        self.assertEqual(
            [track["persistent_id"] for track in a["candidates"]], ["A", "B"]
        )

    def test_dj_set_cuts_are_not_song_candidates(self):
        cut, song = self.track("CUT", album="Boiler Room"), self.track("SONG")
        dj_set = {
            "name": "Fred again.. - Boiler Room",
            "persistent_id": "S1",
            "order": ["CUT"],
            "folder": "DJ Sets",
        }
        only_cut = self.compare([source(1)], [cut], other_playlists=(dj_set,))
        self.assertEqual(only_cut["positions"][0]["status"], "needs_source")
        both = self.compare([source(1)], [cut, song], other_playlists=(dj_set,))
        self.assertEqual(
            [t["persistent_id"] for t in both["positions"][0]["candidates"]], ["SONG"]
        )

    def test_does_not_guess_with_stale_conflicting_or_mismatched_links(self):
        a, b = self.track("A"), self.track("B", album="Loser")
        for links, reason in (
            ({("DEAD", a["path"])}, "no longer resolves"),
            ({("A", a["path"]), ("B", b["path"])}, "multiple Music entries"),
        ):
            row = self.compare([source(1)], [a, b], {uri(1): links})["positions"][0]
            self.assertEqual(row["status"], "review_edition")
            self.assertIn(reason, row["reason"])
        row = self.compare([source(1, duration=250)], [a], {uri(1): {("A", None)}})[
            "positions"
        ][0]
        self.assertIn("duration", row["reason"])
        a["path"] = str(self.root / "missing.m4a")
        row = self.compare([source(1)], [a], {uri(1): {("A", None)}})["positions"][0]
        self.assertIn("no accessible local file", row["reason"])

    def test_duplicate_playlist_names_need_an_id(self):
        duplicate = {"name": "Playlist", "persistent_id": "P2", "order": []}
        kwargs = {"order": [], "other_playlists": (duplicate,)}
        self.assertEqual(
            self.compare([source(1)], [], **kwargs)["music_playlist"]["status"],
            "ambiguous",
        )
        self.assertEqual(
            self.compare([source(1)], [], playlist_id="p2", **kwargs)["music_playlist"][
                "persistent_id"
            ],
            "P2",
        )

    def test_preview_input_and_verified_ledger_formats(self):
        plan = self.root / "tracks.csv"
        with plan.open("w", encoding="utf-8", newline="") as stream:
            writer = csv.writer(stream)
            writer.writerow(
                [
                    "playlist",
                    "position",
                    "title",
                    "artist_or_show",
                    "duration_ms",
                    "spotify_uri",
                ]
            )
            writer.writerow(
                [
                    "Playlist",
                    3,
                    "Loser",
                    "Tame Impala",
                    183000,
                    f"https://open.spotify.com/track/{1:022}?si=tracking",
                ]
            )
            writer.writerow(["Other", 1, "Song", "A", "", uri(2)])
        with self.assertRaisesRegex(ValueError, "--playlist"):
            read_plan(plan)
        name, rows = read_plan(plan, "Playlist")
        self.assertEqual(
            (
                name,
                rows[0]["position"],
                rows[0]["spotify_uri"],
                rows[0]["duration_seconds"],
            ),
            ("Playlist", 3, uri(1), 183),
        )
        a = self.track("A")
        files = []
        for i, obj in enumerate(
            (
                {uri(1): a["path"]},
                [{"spotify": uri(1), "live": {"pid": "A", "path": a["path"]}}],
                [{"spotify": uri(2), "persistent_id": "A", "media_path": a["path"]}],
            )
        ):
            f = self.root / f"ledger-{i}.json"
            f.write_text(json.dumps(obj))
            files.append(f)
        self.assertEqual(
            read_ledgers(files),
            {uri(1): {(None, a["path"]), ("A", a["path"])}, uri(2): {("A", a["path"])}},
        )
        files[0].write_text(json.dumps([{"spotify": uri(1), "staged": a["path"]}]))
        with self.assertRaisesRegex(ValueError, "no verified Music ID or media path"):
            read_ledgers(files[:1])

    def test_music_transport_rejects_inconsistent_snapshot(self):
        a = self.track("A")
        result = [
            1,
            [["A"], ["Loser"], ["Tame Impala"], ["Deadbeat"], [183]],
            [a["path"]],
            [["Playlist", "P1", ["A"], ""]],
        ]
        with patch(
            "reconcile.subprocess.run",
            return_value=subprocess.CompletedProcess([], 0, json.dumps(result), ""),
        ) as calls:
            self.assertEqual(snapshot_music()["tracks"], [a])
            command = calls.call_args.args[0]
            self.assertEqual(command[:3], ["osascript", "-l", "JavaScript"])
            self.assertNotIn("activate", command[-1])
        result[2] = []  # File identities and paths must come from the same snapshot.
        with patch(
            "reconcile.subprocess.run",
            return_value=subprocess.CompletedProcess([], 0, json.dumps(result), ""),
        ):
            with self.assertRaisesRegex(ValueError, "inconsistent Music snapshot"):
                snapshot_music()

    @unittest.skipUnless(
        shutil.which("osascript"), "requires macOS JavaScript for Automation"
    )
    def test_snapshot_script_caches_folder_parents_and_builds_paths(self):
        stub = r"""
        let folderParentReads = 0;
        function fixtureMusic() {
          const makeFolder = (id, name, parentFolder) => ({
            persistentID: () => id,
            name: () => name,
            parent: () => {
              folderParentReads += 1;
              if (!parentFolder) throw new Error("Can't get object.");
              return parentFolder;
            },
          });
          const rootFolder = makeFolder("F_ROOT", "DJ Sets", null);
          const subFolder = makeFolder("F_SUB", "Techno", rootFolder);
          const pls = [
            {name: "Music", id: "P0", parent: null, tracks: ["T1"]},
            {name: "Top", id: "P1", parent: null, tracks: ["T1"]},
            {name: "Set A", id: "P2", parent: subFolder, tracks: ["T1"]},
            {name: "Set B", id: "P3", parent: subFolder, tracks: []},
          ];
          const upObj = pls.map(pl => ({
            parent: () => {
              if (!pl.parent) throw new Error("Can't get object.");
              return pl.parent;
            },
            tracks: {persistentID: () => pl.tracks},
          }));
          const userPlaylists = () => upObj;
          Object.defineProperty(userPlaylists, "name", {value: () => pls.map(p => p.name)});
          userPlaylists.persistentID = () => pls.map(p => p.id);
          return {
            running: () => true,
            libraryPlaylists: [{
              tracks: {length: 1},
              fileTracks: {
                persistentID: () => ["T1"],
                name: () => ["Loser"],
                artist: () => ["Tame Impala"],
                album: () => ["Deadbeat"],
                duration: () => [183],
                location: () => [{toString: () => "/tmp/t1.m4a"}],
              },
            }],
            userPlaylists,
          };
        }
        """
        script = (
            stub
            + "\nconst _snap = (() => {\n"
            + MUSIC_SNAPSHOT.replace('Application("Music")', "fixtureMusic()").replace(
                "JSON.stringify([total, trackColumns, paths, playlistRows]);",
                "return [total, trackColumns, paths, playlistRows];",
            )
            + "\n})();\nJSON.stringify({out: _snap, folderParentReads});"
        )
        done = subprocess.run(
            ["osascript", "-l", "JavaScript", "-e", script],
            capture_output=True,
            text=True,
        )
        self.assertEqual(done.returncode, 0, done.stderr)
        payload = json.loads(done.stdout)
        # Each of the two folders (subFolder, rootFolder) should have parent() read only once across Set A and Set B.
        self.assertEqual(payload["folderParentReads"], 2)
        total, _cols, paths, rows = payload["out"]
        self.assertEqual((total, paths), (1, ["/tmp/t1.m4a"]))
        self.assertEqual(
            rows,
            [
                ["Top", "P1", ["T1"], ""],
                ["Set A", "P2", ["T1"], "DJ Sets/Techno"],
                ["Set B", "P3", [], "DJ Sets/Techno"],
            ],
        )


class StateDirTests(unittest.TestCase):
    def test_moves_legacy_folder_once_and_never_over_existing_state(self):
        with tempfile.TemporaryDirectory() as tmp:
            legacy, current = Path(tmp, "smiverk-music"), Path(tmp, "Sjel/Music")
            with (
                patch.object(reconcile_module, "LEGACY_STATE_DIR", legacy),
                patch.object(reconcile_module, "STATE_DIR", current),
            ):
                self.assertEqual(reconcile_module.state_dir(), current)
                self.assertFalse(current.exists(), "a fresh install creates nothing")

                (legacy / "queue").mkdir(parents=True)
                (legacy / "queue/state.json").write_text("legacy")
                self.assertEqual(reconcile_module.state_dir(), current)
                self.assertEqual((current / "queue/state.json").read_text(), "legacy")
                self.assertFalse(legacy.exists())

                legacy.mkdir()
                (legacy / "stray").write_text("other Mac")
                reconcile_module.state_dir()
                self.assertTrue(
                    (legacy / "stray").exists(), "existing state is never replaced"
                )
                self.assertEqual((current / "queue/state.json").read_text(), "legacy")


if __name__ == "__main__":
    unittest.main()
