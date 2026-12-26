import unittest

from prune_streams import is_stream, plan


def entry(
    pid,
    kind="sharedTrack",
    cloud="subscription",
    artist="Au5",
    title="Snowblind",
    duration=240.0,
    path="",
):
    return {
        "id": pid,
        "kind": kind,
        "cloud": cloud,
        "artist": artist,
        "title": title,
        "duration": duration,
        "path": path,
    }


LOCAL = entry("L1", kind="fileTrack", cloud="matched", path="/music/snowblind.m4a")


def playlist(*tracks, name="Monstercat", folder=""):
    return {"id": "P1", "name": name, "folder": folder, "tracks": list(tracks)}


def local(e):
    return e["kind"] == "fileTrack" and e["cloud"] != "subscription" and bool(e["path"])


class PlanTests(unittest.TestCase):
    def test_removes_a_stream_of_a_song_held_as_a_local_file(self):
        result = plan([playlist(entry("S1"), LOCAL)], local=local)
        self.assertEqual([r["id"] for r in result[0]["remove"]], ["S1"])
        self.assertEqual(result[0]["remove"][0]["local_id"], "L1")
        self.assertEqual(result[0]["tracks_before"], 2)

    def test_keeps_a_stream_without_a_local_copy(self):
        self.assertEqual(
            plan([playlist(entry("S1", title="Other song"), LOCAL)], local=local), []
        )

    def test_keeps_a_stream_whose_local_copy_is_in_another_playlist(self):
        lists = [playlist(entry("S1")), playlist(LOCAL, name="Other")]
        self.assertEqual(plan(lists, local=local), [])

    def test_keeps_a_stream_of_another_length(self):
        self.assertEqual(
            plan([playlist(entry("S1", duration=300.0), LOCAL)], local=local), []
        )

    def test_keeps_a_remix_of_the_local_song(self):
        remix = entry("S1", title="Snowblind (Grabbitz Remix)")
        self.assertEqual(plan([playlist(remix, LOCAL)], local=local), [])

    def test_keeps_a_radio_edit_of_an_unlabelled_local_song(self):
        radio = entry("S1", title="Snowblind - Radio Edit")
        self.assertEqual(plan([playlist(radio, LOCAL)], local=local), [])

    def test_matches_a_featured_artist_and_a_small_length_difference(self):
        stream = entry(
            "S1",
            artist="Au5 & Tasha Baxter",
            title="Snowblind (feat. Tasha Baxter)",
            duration=241.5,
        )
        self.assertEqual(
            len(plan([playlist(stream, LOCAL)], local=local)[0]["remove"]), 1
        )

    def test_treats_a_subscription_download_as_a_stream_not_a_local_file(self):
        m4p = entry(
            "D1", kind="fileTrack", cloud="subscription", path="/music/snowblind.m4p"
        )
        self.assertTrue(is_stream(m4p))
        self.assertEqual(plan([playlist(m4p)], local=local), [])
        self.assertEqual(
            [r["id"] for r in plan([playlist(m4p, LOCAL)], local=local)[0]["remove"]],
            ["D1"],
        )

    def test_never_removes_a_local_file(self):
        twin = entry(
            "L2", kind="fileTrack", cloud="uploaded", path="/music/snowblind copy.m4a"
        )
        self.assertEqual(plan([playlist(LOCAL, twin)], local=local), [])

    def test_lists_a_repeated_stream_once(self):
        result = plan([playlist(entry("S1"), entry("S1"), LOCAL)], local=local)
        self.assertEqual([r["id"] for r in result[0]["remove"]], ["S1"])
        self.assertEqual(result[0]["tracks_before"], 3)

    def test_skips_the_set_folders(self):
        self.assertEqual(
            plan([playlist(entry("S1"), LOCAL, folder="DJ Sets/Techno")], local=local),
            [],
        )

    def test_limits_the_plan_to_one_playlist(self):
        lists = [
            playlist(entry("S1"), LOCAL),
            playlist(entry("S2"), LOCAL, name="house"),
        ]
        self.assertEqual(
            [p["playlist"] for p in plan(lists, only="house", local=local)], ["house"]
        )


class SwapTests(unittest.TestCase):
    def test_swaps_a_stream_for_the_one_local_file_in_the_library(self):
        result = plan([playlist(entry("S1"))], library=[LOCAL], local=local)
        self.assertEqual(result[0]["remove"], [])
        self.assertEqual(
            [(r["id"], r["local_id"]) for r in result[0]["swap"]], [("S1", "L1")]
        )

    def test_removes_a_second_stream_of_a_swapped_song(self):
        result = plan(
            [playlist(entry("S1"), entry("S2", duration=241.0))],
            library=[LOCAL],
            local=local,
        )
        self.assertEqual([r["id"] for r in result[0]["swap"]], ["S1"])
        self.assertEqual([r["id"] for r in result[0]["remove"]], ["S2"])

    def test_reviews_a_stream_with_two_local_candidates(self):
        twin = entry("L2", kind="fileTrack", cloud="uploaded", path="/music/b.m4a")
        result = plan([playlist(entry("S1"))], library=[LOCAL, twin], local=local)
        self.assertEqual(result[0]["swap"], [])
        self.assertEqual(result[0]["review"][0]["local_ids"], ["L1", "L2"])

    def test_never_swaps_in_a_set_cut(self):
        sets = playlist(LOCAL, name="Boiler Room", folder="DJ Sets/House & Melodic")
        self.assertEqual(
            plan([playlist(entry("S1")), sets], library=[LOCAL], local=local), []
        )

    def test_never_swaps_in_a_subscription_download(self):
        m4p = entry("D1", kind="fileTrack", cloud="subscription", path="/music/a.m4p")
        self.assertEqual(plan([playlist(entry("S1"))], library=[m4p], local=local), [])


if __name__ == "__main__":
    unittest.main()
