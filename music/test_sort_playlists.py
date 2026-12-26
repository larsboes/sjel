import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from layout import EMPTY, destinations, read_layout, target
from sort_playlists import (
    REORDER,
    apply_plan,
    check_incomplete_sort,
    plan,
    restore_plan,
    sorted_order,
)

A, B, C, X = "AAAA", "BBBB", "CCCC", "XXXX"
ROWS = [
    (1, "spotify:track:1", None),
    (2, "spotify:track:2", None),
    (3, "spotify:track:3", None),
]
IDS = {"spotify:track:1": A, "spotify:track:2": B, "spotify:track:3": C}


class SortedOrderTests(unittest.TestCase):
    def test_puts_tracks_in_spotify_order(self):
        self.assertEqual(sorted_order([C, A, B], ROWS, IDS), [A, B, C])

    def test_keeps_tracks_without_a_position_at_the_end_in_their_order(self):
        self.assertEqual(sorted_order([X, C, A], ROWS, IDS), [A, C, X])

    def test_keeps_a_pinned_sequence_first(self):
        self.assertEqual(
            sorted_order([A, B, X, C], ROWS, IDS, pinned=[X, C]), [X, C, A, B]
        )

    def test_never_adds_a_track_that_is_not_in_the_playlist(self):
        self.assertEqual(sorted_order([B], ROWS, IDS), [B])


class PlanTests(unittest.TestCase):
    def library(self, folder="", name="Mix"):
        tracks = [{"persistent_id": pid, "path": ""} for pid in (A, B, C)]
        return {
            "tracks": tracks,
            "playlists": [
                {"name": name, "persistent_id": "P1", "order": [B, A], "folder": folder}
            ],
        }

    def test_matches_a_top_level_playlist_by_its_spotify_name(self):
        rows = {"Mix": [(1, "spotify:track:1", A), (2, "spotify:track:2", B)]}
        [entry] = plan(rows, {}, self.library(), EMPTY)
        self.assertEqual((entry["status"], entry["after"]), ("needs_sort", [A, B]))

    def test_uses_a_ledger_identity_when_the_csv_has_none(self):
        rows = {"Mix": [(1, "spotify:track:1", None), (2, "spotify:track:2", None)]}
        links = {"spotify:track:1": {(A, None)}, "spotify:track:2": {(B, None)}}
        self.assertEqual(plan(rows, links, self.library(), EMPTY)[0]["after"], [A, B])

    def test_ignores_playlists_in_a_folder(self):
        self.assertEqual(
            plan({"Mix": ROWS}, {}, self.library(folder="DJ Sets"), EMPTY), []
        )

    def test_ignores_a_playlist_with_no_spotify_source(self):
        self.assertEqual(plan({}, {}, self.library(), EMPTY), [])

    def test_sorts_only_the_bound_original_when_names_are_duplicated(self):
        library = self.library()
        library["playlists"] += [
            {"name": "Mix", "persistent_id": "COPY", "order": [A, B], "folder": ""},
            {"name": "Other", "persistent_id": "EXTRA", "order": [A, B], "folder": ""},
        ]
        layout = EMPTY | {"playlist_ids": {"Mix": "P1"}}
        [entry] = plan({"Mix": ROWS, "Other": ROWS}, {}, library, layout)
        self.assertEqual(entry["persistent_id"], "P1")

    def test_rejects_missing_moved_or_renamed_binding_instead_of_using_a_copy(self):
        layout = EMPTY | {"playlist_ids": {"Mix": "P1"}}
        for library in (
            self.library("DJ Sets"),
            self.library(name="Renamed"),
            self.library() | {"playlists": []},
        ):
            with (
                self.subTest(library=library),
                self.assertRaisesRegex(ValueError, "must match"),
            ):
                plan({"Mix": ROWS}, {}, library, layout)

    def test_rejects_repeated_managed_positions_instead_of_dropping_an_occurrence(self):
        library = self.library()
        library["playlists"][0]["order"] = [A, B, A]
        rows = {"Mix": [(1, "spotify:track:1", A)]}
        with self.assertRaisesRegex(ValueError, "losing an occurrence"):
            plan(rows, {}, library, EMPTY)

    def test_sorts_a_merged_playlist_by_source_then_position(self):
        rows = {"One": [(1, "spotify:track:2", B)], "Two": [(1, "spotify:track:1", A)]}
        layout = {"merge": {"Mix": ["One", "Two"]}, "pinned": {}}
        self.assertEqual(plan(rows, {}, self.library(), layout)[0]["after"], [B, A])


class RecoveryTests(unittest.TestCase):
    def test_saves_original_order_before_interruptible_write(self):
        entry = {
            "playlist": "Mix",
            "persistent_id": "P1",
            "before": [B, A],
            "after": [A, B],
            "status": "needs_sort",
        }
        with tempfile.TemporaryDirectory() as folder:
            receipt = Path(folder) / "Playlist sort - test" / "sort.json"

            def interrupted(_entry, *, apply=True):
                if not apply:
                    return "ready"
                saved = json.loads(receipt.read_text())
                self.assertEqual(saved["entries"][0], _entry)
                self.assertEqual(saved["entries"][0]["status"], "applying")
                raise ValueError("Music interrupted")

            with (
                patch("sort_playlists.reorder", side_effect=interrupted),
                self.assertRaisesRegex(ValueError, "sort receipt"),
            ):
                apply_plan([entry], receipt, [])
            saved = json.loads(receipt.read_text())
            with self.assertRaisesRegex(ValueError, "review the interrupted sort"):
                check_incomplete_sort([entry], Path(folder))
            check_incomplete_sort([entry | {"persistent_id": "P2"}], Path(folder))
            original = {
                "name": "Mix",
                "persistent_id": "P1",
                "folder": "",
                "order": [B, A, A],
            }
            same_name = original | {"persistent_id": "P2", "order": [B, A]}
            library = {"playlists": [same_name, original]}
            report = restore_plan(saved, library)[1]
            self.assertEqual(
                (report["persistent_id"], report["before"], report["after"]),
                ("P1", [B, A, A], [B, A]),
            )
            # Mid-append and mid-trim states of the append-then-trim rewrite.
            for order in ([B, A, A, B], [B, A, B], [A, B]):
                original["order"] = order
                self.assertEqual(
                    restore_plan(saved, library)[1]["status"], "needs_restore"
                )
            original["order"] = [B, A]
            self.assertEqual(
                restore_plan(saved, library)[1]["status"], "original_intact"
            )
            for order in ([A, X], [A], []):
                original["order"] = order
                with self.assertRaisesRegex(ValueError, "refusing to overwrite edits"):
                    restore_plan(saved, library)


@unittest.skipUnless(
    shutil.which("osascript"), "requires macOS JavaScript for Automation"
)
class RewriteScriptTests(unittest.TestCase):
    def rewrite(self, playback, current):
        # Execute the shipped script against a stub, not Application("Music").
        stub = """
function fixtureMusic() {
  let order = ["B", "A"];
  const tracks = () => order.map((pid, i) => ({persistentID: pid, delete: () => order.splice(i, 1)}));
  tracks.persistentID = () => order.slice();
  const list = {parent: {persistentID() { throw new Error("top level"); }},
                name: () => "Mix", class: () => "userPlaylist", smart: () => false, tracks};
  const libraryTracks = {length: 2, whose: ({persistentID}) => () => [{persistentID}]};
  return {userPlaylists: {whose: () => () => [list]}, libraryPlaylists: [{tracks: libraryTracks}],
          playerState: () => PLAYBACK, currentPlaylist: {persistentID: () => CURRENT},
          duplicate: t => order.push(t.persistentID)};
}
""".replace("PLAYBACK", json.dumps(playback)).replace("CURRENT", json.dumps(current))
        return subprocess.run(
            [
                "osascript",
                "-l",
                "JavaScript",
                "-e",
                stub + REORDER.replace('Application("Music")', "fixtureMusic()"),
                "P1",
                "Mix",
                '["B", "A"]',
                '["A", "B"]',
                "apply",
            ],
            capture_output=True,
            text=True,
        )

    def test_refuses_active_or_unknown_playback_and_preserves_library_count(self):
        for pid in (None, "P1"):
            with self.subTest(pid=pid):
                result = self.rewrite("paused", pid)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("stop Music playback", result.stderr)
        result = self.rewrite("stopped", None)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            json.loads(result.stdout),
            {"after": ["A", "B"], "library_before": 2, "library_after": 2},
        )


class LayoutTests(unittest.TestCase):
    def test_maps_a_merged_source_to_its_target(self):
        layout = {"merge": {"House": ["Heide", "Timbuktu"]}, "pinned": {}}
        self.assertEqual(
            (target("Heide", layout), target("Rooftop", layout)), ("House", "Rooftop")
        )

    def test_bound_destinations_resolve_merges_and_reject_unbound_names(self):
        layout = {
            "merge": {"House": ["Heide", "Timbuktu"]},
            "pinned": {},
            "playlist_ids": {"House": "ABCDEF0123456789"},
        }
        self.assertEqual(
            destinations("Heide | Timbuktu", layout),
            [{"name": "House", "id": "ABCDEF0123456789"}],
        )
        with self.assertRaisesRegex(ValueError, "no playlist ID bound"):
            destinations("Heide | Rooftop", layout)
        self.assertEqual(destinations("Heide", EMPTY), [{"name": "Heide", "id": None}])

    def test_layout_rejects_invalid_reused_and_source_alias_bindings(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "layout.json"
            pid = "abcdef0123456789"
            for ids in (
                {"House": "not-an-id"},
                {"House": pid, "Other": pid.upper()},
                {"Heide": pid},
            ):
                with self.subTest(ids=ids):
                    path.write_text(
                        json.dumps({"merge": {"House": ["Heide"]}, "playlist_ids": ids})
                    )
                    with self.assertRaisesRegex(ValueError, "playlist_ids"):
                        read_layout(path)
            path.write_text(json.dumps({"playlist_ids": {"House": pid}}))
            self.assertEqual(read_layout(path)["playlist_ids"], {"House": pid.upper()})

    def test_no_layout_file_means_no_merges(self):
        self.assertEqual(read_layout(None), EMPTY)


if __name__ == "__main__":
    unittest.main()
