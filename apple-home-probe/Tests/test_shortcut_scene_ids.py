import plistlib
import unittest
from uuid import UUID

from shortcut_scene_ids import model_ids


def archive(*objects):
    return plistlib.dumps(
        {"$top": {"root": plistlib.UID(1)}, "$objects": ["$null", *objects]},
        fmt=plistlib.FMT_BINARY,
    )


HOME = UUID("00112233-4455-6677-8899-aabbccddeeff")
SCENE = UUID("fedcba98-7654-3210-fedc-ba9876543210")


def fixture(duplicate=False):
    uid = plistlib.UID
    inner = archive(
        {"NS.objects": [uid(2)]},
        {"homeName": uid(3), "homeUUID": uid(4), "actionSets": uid(5)},
        {"NS.string": "Example Home"},
        {"NS.uuidbytes": HOME.bytes},
        {"NS.objects": [uid(6)] * (2 if duplicate else 1)},
        {"actionSetName": "Example Scene", "actionSetUUID": uid(7)},
        {"NS.uuidbytes": SCENE.bytes},
    )
    return archive({"NS.keys": [uid(2)], "NS.objects": [uid(3)]}, "kHomeDataKey", inner)


class SceneModelIDs(unittest.TestCase):
    def test_resolves_ids_from_nested_home_archive(self):
        self.assertEqual(
            model_ids(fixture(), "Example Home", "Example Scene"), (HOME, SCENE)
        )

    def test_does_not_guess_a_scene(self):
        with self.assertRaises(ValueError):
            model_ids(fixture(), "Example Home", "Other Scene")

    def test_rejects_ambiguous_scene(self):
        with self.assertRaises(ValueError):
            model_ids(fixture(duplicate=True), "Example Home", "Example Scene")
