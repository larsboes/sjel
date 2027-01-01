"""web/render-room with an invented room and a stand-in for the app and for Blender."""

import importlib.machinery
import importlib.util
import json
import os
import sys
import tempfile
import unittest
from contextlib import chdir, redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
PATH = Path(__file__).resolve().parents[1] / "render-room"
URL = "http://127.0.0.1:1"
STAMP = "2030-01-02"
WALL = {"x1": 0, "y1": 0, "x2": 4, "y2": 0, "low": 0, "high": 2.5}


def load():
    loader = importlib.machinery.SourceFileLoader("render_room", str(PATH))
    module = importlib.util.module_from_spec(
        importlib.util.spec_from_loader(loader.name, loader)
    )
    loader.exec_module(module)
    return module


class RenderTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.render = load()
        self.orders = []
        sofa = {"id": "s", "label": "Sofa", "w": 2, "d": 1, "h": 0.8}
        self.room = {
            "flat": "Invented flat",
            "stamp": STAMP,
            "layout": {"id": "one", "name": "By the/window", "revision": 1},
            "plan": {"pieces": [{**sofa, "x": 2, "y": 2, "turn": 90}]},
            "space": {"floor": 0, "low": {}, "walls": [WALL]},
        }

    def run_main(self, *args, scans=None):
        names = [{"id": "one", "name": "By the/window"}, {"id": "two", "name": "Empty"}]
        scans = scans or [{"flat": "Invented flat", "stamp": STAMP, "layouts": names}]

        def call(url, path, *_):
            self.path = path
            return {"scans": scans} if path == self.render.SCANS else self.room

        def render(order, folder, size):
            self.orders.append((order, size))
            (folder / "front.png").write_bytes(b"picture")
            return [folder / "front.png"]

        with (
            mock.patch.object(self.render, "call", call),
            mock.patch.object(self.render, "render", render),
            mock.patch.dict(os.environ, {"SJEL_CAPTURES": str(self.root / "captures")}),
            redirect_stdout(StringIO()) as out,
            redirect_stderr(StringIO()) as err,
        ):
            code = self.render.main(
                ["--url", URL, "--out", str(self.root / "renders"), *args]
            )
        return code, out.getvalue(), err.getvalue()

    def capture(self):
        folder = self.root / "captures/Rooms/Invented flat" / STAMP
        folder.mkdir(parents=True)
        return folder

    def test_without_a_layout_it_lists_the_names(self):
        code, out, _ = self.run_main()
        self.assertEqual((code, self.orders), (0, []))
        self.assertIn("By the/window  one", out)

    def test_relative_output_stays_in_the_callers_folder(self):
        with chdir(self.root):
            code, out, _ = self.run_main("one", "--out", "pictures")
        self.assertEqual(code, 0)
        picture = Path(out.splitlines()[-1])
        self.assertTrue(picture.is_relative_to(self.root.resolve() / "pictures"))
        self.assertTrue(picture.is_file())

    def test_a_room_without_usable_walls_never_creates_output(self):
        self.room["space"]["walls"] = []
        code, _, err = self.run_main("one")
        self.assertEqual((code, self.orders), (2, []))
        self.assertIn("walls", err)
        self.assertFalse((self.root / "renders").exists())

    def test_two_runs_keep_both_results(self):
        for _ in range(2):
            self.assertEqual(self.run_main("by the/WINDOW", "--before")[0], 0)
        self.assertEqual(len(list(self.root.glob("renders/*/*/*/*/front.png"))), 2)
        self.assertTrue(
            (self.root / "renders/Invented flat" / STAMP / "By the-window").is_dir()
        )
        self.assertTrue(self.path.endswith(f"/Invented%20flat/{STAMP}?layout=one"))
        order, size = self.orders[0]
        self.assertEqual((order["before"], size), (True, self.render.FULL))

    def test_the_room_as_scanned_has_no_before(self):
        self.room["layout"] = None
        self.assertEqual(self.run_main("--stamp", STAMP, "--before", "--draft")[0], 0)
        order, size = self.orders[0]
        self.assertEqual((order["before"], size), (False, self.render.DRAFT))
        self.assertTrue(self.path.endswith(STAMP))

    def test_a_name_that_fits_no_room_or_two_rooms_renders_nothing(self):
        code, _, err = self.run_main("Cellar")
        self.assertEqual(code, 2)
        self.assertIn("No room fits", err)
        layouts = [{"id": "x", "name": "Empty"}]
        scans = [
            {"flat": "A", "stamp": STAMP, "layouts": layouts},
            {"flat": "B", "stamp": STAMP, "layouts": layouts},
        ]
        code, _, err = self.run_main("Empty", scans=scans)
        self.assertEqual(code, 2)
        self.assertIn("More than one", err)
        self.assertEqual(self.orders, [])
        self.assertFalse((self.root / "renders").exists())

    def test_own_colours_are_checked(self):
        file = self.capture() / "colours.json"
        file.write_text(json.dumps({"s": {"cloth": "#3b3c3e"}}))
        self.assertEqual(self.run_main("one")[0], 0)
        self.assertEqual(self.orders[0][0]["colours"], {"s": {"cloth": "#3b3c3e"}})
        for wrong in ('{"s": {"cloth": "grey"}}', '{"s": "#3b3c3e"}', "{"):
            file.write_text(wrong)
            self.assertEqual(self.run_main("one")[0], 2)
        missing = str(self.root / "none.json")
        self.assertEqual(self.run_main("one", "--colours", missing)[0], 2)
        self.assertEqual(len(self.orders), 1)

    def test_a_piece_gets_the_colour_of_its_points_as_if_the_walls_were_white(self):
        grey = [(i % 20 / 10, 2.1, 0, 0.4, 0.4, 0.4) for i in range(100)]
        # Turned by 90 degrees, the sofa is 1 m wide along x and 2 m along y.
        sofa = [(2, 0.4, 1.1 + i % 19 / 10, 0.3, 0.1, 0.1) for i in range(100)]
        found = self.render.measure(grey + sofa, self.room)
        red, green, blue = (int(found["s"][i : i + 2], 16) for i in (1, 3, 5))
        self.assertGreater(red, 0.3 * 255 + 40)
        self.assertEqual(green, blue)
        self.assertGreater(red, green + 50)
        beside = [(x + 1, *rest) for x, *rest in sofa]
        self.assertEqual(self.render.measure(grey + beside, self.room), {})
        self.room["plan"]["pieces"][0]["h"] = 0.05
        self.assertEqual(self.render.measure(grey + sofa, self.room), {})

    def test_a_failed_render_leaves_no_empty_folder(self):
        failed = self.render.Failed("No.")
        with (
            mock.patch.object(self.render, "choose", lambda *_: (self.room, "one")),
            mock.patch.object(self.render, "run", side_effect=failed),
            mock.patch.object(
                self.render, "call", lambda url, path, *_: {**self.room, "scans": []}
            ),
            redirect_stdout(StringIO()),
            redirect_stderr(StringIO()),
        ):
            code = self.render.main(
                ["one", "--url", URL, "--out", str(self.root / "renders")]
            )
        self.assertEqual(code, 2)
        self.assertEqual(list(self.root.glob("renders/*/*/*/*")), [])


if __name__ == "__main__":
    unittest.main()
