"""Fast tests with temporary roots. They start no trainer and use no iPhone. See README.md."""

from __future__ import annotations

import contextlib
import hashlib
import io
import json
import os
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import time
import unicodedata
import unittest
from pathlib import Path
from unittest import mock

import numpy as np
from PIL import Image

import room_capture as rc
import splats as gs
import synthetic


def quiet(*_args: object, **_extra: object) -> None:
    pass


def some_splats(n: int = 50) -> gs.Splats:
    rng = np.random.default_rng(3)
    quat = rng.normal(size=(n, 4))
    return gs.Splats(
        rng.normal(size=(n, 3)),
        rng.normal(-3, 0.5, size=(n, 3)),
        quat / np.linalg.norm(quat, axis=1, keepdims=True),
        rng.normal(size=n),
        rng.normal(size=(n, 16, 3)),
    )


def covariances(s: gs.Splats) -> np.ndarray:
    axes = gs.matrices_from_quats(s.quat) * np.exp(s.log_scale)[:, None, :]
    return axes @ axes.transpose(0, 2, 1)


class TemporaryRoot(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)


class SplatTests(TemporaryRoot):
    def test_transform_moves_shape_position_and_colour(self) -> None:
        before, matrix = some_splats(), synthetic.room_from_capture()
        turn, scale = matrix[:3, :3].copy(), 1.7
        matrix[:3, :3] *= scale
        after = gs.transform_splats(before, matrix)
        np.testing.assert_allclose(
            after.xyz, before.xyz @ matrix[:3, :3].T + matrix[:3, 3]
        )
        np.testing.assert_allclose(
            covariances(after),
            scale**2 * turn @ covariances(before) @ turn.T,
            atol=1e-9,
        )
        views = np.random.default_rng(4).normal(size=(20, 3))
        views /= np.linalg.norm(views, axis=1, keepdims=True)
        for degree in (1, 2, 3):
            n = (degree + 1) ** 2
            old = np.einsum("vb,nbc->nvc", gs.sh_basis(views, degree), before.sh[:, :n])
            new = np.einsum(
                "vb,nbc->nvc",
                gs.sh_basis(views @ turn.T, degree),
                gs.rotate_sh(before.sh[:, :n], turn),
            )
            np.testing.assert_allclose(new, old, atol=1e-9)

    def test_quaternion_from_any_rotation(self) -> None:
        for angles in (
            (0, 0, 0),
            (180, 0, 0),
            (0, 180, 0),
            (0, 0, 180),
            (50, -120, 170),
        ):
            m = np.linalg.multi_dot(
                [synthetic.rotation(i, a) for i, a in enumerate(angles)]
            )
            np.testing.assert_allclose(
                gs.matrices_from_quats(gs.quat_from_matrix(m)[None])[0], m, atol=1e-9
            )

    def test_file_round_trip_drops_broken_splats(self) -> None:
        splats, path = some_splats(), self.root / "a.ply"
        gs.write_splats(path, splats)
        back = gs.read_splats(path)
        for name in ("xyz", "log_scale", "quat", "opacity", "sh"):
            np.testing.assert_allclose(
                getattr(back, name), getattr(splats, name), atol=1e-6
            )
        splats.xyz[3, 1] = np.nan
        splats.quat[5] = 0
        gs.write_splats(path, splats)
        self.assertEqual(len(gs.read_splats(path)), len(splats) - 2)

    def test_reads_ascii_points_and_refuses_a_short_file(self) -> None:
        path = self.root / "p.ply"
        head = "ply\nformat ascii 1.0\nelement vertex 2\n"
        head += "".join(f"property float {c}\n" for c in "xyz")
        head += "".join(f"property uchar {c}\n" for c in ("red", "green", "blue"))
        path.write_text(head + "end_header\n1 2 3 10 20 30\n4 5 6 40 50 60\n")
        xyz, rgb = gs.read_points(path)
        self.assertEqual((xyz[1].tolist(), rgb[1].tolist()), ([4, 5, 6], [40, 50, 60]))
        gs.write_points(path, xyz, rgb)
        path.write_bytes(path.read_bytes()[:-4])
        with self.assertRaises(gs.PlyError):
            gs.read_points(path)


class CaptureTests(TemporaryRoot):
    @classmethod
    def setUpClass(cls) -> None:
        cls.shared = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.shared.cleanup)
        synthetic.make(Path(cls.shared.name), frames=16, width=64)

    def setUp(self) -> None:
        super().setUp()
        shutil.copytree(Path(self.shared.name), self.root, dirs_exist_ok=True)
        self.folder = self.root / "Rooms" / synthetic.FLAT / synthetic.STAMP
        # The tests must not depend on how busy this Mac is.
        for name, value in (("free_memory", 10**12), ("free_memory_percent", 100)):
            patch = mock.patch.object(rc, name, return_value=value)
            patch.start()
            self.addCleanup(patch.stop)

    def edit(self, name: str, **changes: object) -> None:
        path = self.folder / name
        rc.write_json(path, rc.read_json(path) | changes)

    def states(self) -> list[str]:
        return [row["state"] for row in rc.list_captures(self.root)]

    def add_item(self, root: Path, count: int, claimed: int) -> Path:
        folder = root / "Items/Chair/2026-01-02_0304"
        (folder / "Images").mkdir(parents=True)
        for i in range(count):
            (folder / f"Images/{i}.heic").touch()
        manifest = {"item": "Chair", "stamp": folder.name, "image_count": claimed}
        rc.write_json(folder / "item.json", {"format": rc.ITEM_FORMAT} | manifest)
        return folder

    # list

    def test_list_reports_each_state(self) -> None:
        self.add_item(self.root, 2, 2)
        self.assertEqual(self.states(), ["ready", "ready"])
        (self.folder / "splat.ply").touch()
        self.assertEqual(self.states()[0], "ready")
        rc.write_json(self.folder / "splat.json", {"format": rc.SPLAT_FORMAT})
        self.assertEqual(self.states()[0], "trained")
        next((self.folder / "images").iterdir()).unlink()
        self.assertEqual(self.states()[0], "incomplete")
        (self.folder / "capture.json").unlink()
        self.assertEqual(self.states()[0], "incomplete")

    def test_finds_a_flat_in_either_unicode_form(self) -> None:
        for form in ("NFC", "NFD"):
            name = unicodedata.normalize(form, synthetic.FLAT)
            self.assertTrue(rc.find_room(self.root, name, synthetic.STAMP).is_dir())

    def test_refuses_paths_as_names(self) -> None:
        for name in ("..", ".", "", " ", "a/b", "../x", ".hidden", "a\0b", "a\nb"):
            with self.subTest(name=name), self.assertRaises(rc.CaptureError):
                rc.safe_name(name)

    def test_refuses_an_image_outside_the_capture(self) -> None:
        data = rc.read_json(self.folder / "transforms.json")
        data["frames"][0]["file_path"] = "../../../elsewhere.jpg"
        rc.write_json(self.folder / "transforms.json", data)
        with self.assertRaisesRegex(rc.CaptureError, "outside"):
            rc.read_frames(self.folder)

    def test_room_matrix_is_column_major_and_rigid(self) -> None:
        matrix = synthetic.room_from_capture()
        good = {"room_from_capture": matrix.T.reshape(-1).tolist()}
        np.testing.assert_allclose(rc.room_from_capture(good), matrix)
        scaled = np.diag([2.0, 2, 2, 1])
        for bad in (matrix, scaled, np.diag([1.0, 1, -1, 1])):
            with self.assertRaises(rc.CaptureError):
                rc.room_from_capture({"room_from_capture": bad.reshape(-1).tolist()})

    # check

    def test_check_compares_with_the_scanned_walls(self) -> None:
        scan = (
            self.root
            / "vault/Areas/Housing"
            / synthetic.FLAT
            / "Scans"
            / synthetic.STAMP
        )
        scan.mkdir(parents=True)
        walls = []
        size = synthetic.ROOM_HIGH - synthetic.ROOM_LOW
        middle = (synthetic.ROOM_HIGH + synthetic.ROOM_LOW) / 2
        for turn, width, axis, sign in (
            (0, size[0], 2, 1),
            (0, size[0], 2, -1),
            (90, size[2], 0, 1),
            (90, size[2], 0, -1),
        ):
            m = np.eye(4)
            m[:3, :3] = synthetic.rotation(1, turn)
            m[:3, 3] = middle
            m[axis, 3] += sign * size[axis] / 2
            walls.append(
                {
                    "dimensions": [width, size[1], 0],
                    "transform": m.T.reshape(-1).tolist(),
                }
            )
        rc.write_json(scan / "room.json", {"walls": walls})
        good = rc.check_room(self.folder, self.root / "vault")
        self.assertEqual(
            (good["scan"]["walls"], good["scan"]["cameras_inside"]), (4, 1.0)
        )
        self.assertGreater(good["scan"]["points_within_10_cm"], 0.4)
        self.edit("capture.json", room_from_capture=np.eye(4).reshape(-1).tolist())
        bad = rc.check_room(self.folder, self.root / "vault")
        self.assertLess(bad["scan"]["points_within_10_cm"], 0.2)
        self.assertTrue(any("transform" in w for w in bad["warnings"]))

    def test_alignment_warnings_are_hints(self) -> None:
        for value, words in (
            (0, None),
            (0.05, None),
            (0.12, "12 cm"),
            (None, "unknown"),
        ):
            self.edit("capture.json", alignment_error_m=value)
            with self.subTest(value=value), self.trainer(some_splats()):
                checked = rc.check_room(self.folder, self.root / "vault")["warnings"]
                trained = self.run_train()["warnings"]
                self.assertEqual(len(trained), 0 if words is None else 1)
                self.assertTrue(set(trained) <= set(checked))
                if words:
                    self.assertIn(words, trained[0])
                    self.assertIn("Both view", trained[0])
        self.assertEqual(len(rc.alignment_warnings({})), 1)
        self.assertNotIn("warnings", rc.read_json(self.folder / "splat.json"))

    # pull

    def phone(self, source: Path, name: str = "Phone") -> mock.Mock:
        phone = mock.Mock(spec=rc.Phone)
        phone.name = name

        def files(folder: str, *, recurse: bool) -> list[tuple[str, int]]:
            if not recurse:
                return [("Captures/", 0)]
            return [
                (str(p.relative_to(source)) + "/" * p.is_dir(), p.stat().st_size)
                for p in source.glob("[RI]*/**/*")
            ]

        def copy(folder: str, destination: Path) -> None:
            shutil.copytree(
                source / folder.removeprefix(rc.PHONE_ROOT + "/"),
                destination,
                symlinks=True,
            )

        phone.files.side_effect, phone.copy.side_effect = files, copy
        return phone

    def test_pull_copies_once_and_leaves_no_temporary_folder(self) -> None:
        self.add_item(self.root, 2, 2)
        mac, phone = self.root / "mac", self.phone(self.root)
        first = rc.pull(mac, [phone], quiet)
        self.assertEqual((len(first["pulled"]), first["failed"]), (2, []))
        self.assertEqual(
            [r["state"] for r in rc.list_captures(mac)], ["ready", "ready"]
        )
        marker = mac / "Rooms" / synthetic.FLAT / synthetic.STAMP / "splat.ply"
        marker.write_text("keep")
        second = rc.pull(mac, [phone], quiet)
        self.assertEqual((len(second["present"]), second["pulled"]), (2, []))
        self.assertEqual(marker.read_text(), "keep")
        self.assertEqual(phone.copy.call_count, 2)
        self.assertEqual(list(mac.glob("*/*/.pull-*")), [])

    def test_refresh_pulls_only_the_selected_flat(self) -> None:
        self.add_item(self.root, 2, 2)
        mac, phone = self.root / "mac", self.phone(self.root)
        self.assertEqual(rc.pull(mac, [phone], quiet, flat="Other")["pulled"], [])
        phone.copy.assert_not_called()
        selected = unicodedata.normalize("NFD", synthetic.FLAT)
        result = rc.pull(mac, [phone], quiet, flat=selected)
        self.assertEqual(len(result["pulled"]), 1)
        self.assertTrue(result["pulled"][0]["path"].startswith("Rooms/"))
        phone.copy.assert_called_once()

    def test_pull_ignores_a_capture_without_manifest(self) -> None:
        (self.folder / "capture.json").unlink()
        phone = self.phone(self.root)
        self.assertEqual(rc.pull(self.root / "mac", [phone], quiet)["pulled"], [])
        phone.copy.assert_not_called()

    def test_pull_refuses_bad_captures_and_continues(self) -> None:
        self.add_item(self.root, 1, 2)
        result = rc.pull(self.root / "mac", [self.phone(self.root)], quiet)
        self.assertEqual((len(result["pulled"]), len(result["failed"])), (1, 1))
        self.assertFalse((self.root / "mac/Items/Chair/2026-01-02_0304").exists())
        for change in ({"stamp": "other"}, {"frame_count": 15}):
            self.edit(
                "capture.json", **{"stamp": synthetic.STAMP, "frame_count": 16} | change
            )
            with self.subTest(change), tempfile.TemporaryDirectory() as mac:
                result = rc.pull(Path(mac), [self.phone(self.root)], quiet)
                self.assertEqual((len(result["pulled"]), len(result["failed"])), (0, 2))

    def test_pull_refuses_a_link_and_a_path_as_name(self) -> None:
        (self.folder / "images/extra.jpg").symlink_to("/etc/hosts")
        key = ("Rooms", synthetic.FLAT, synthetic.STAMP)
        with self.assertRaisesRegex(rc.CaptureError, "link"):
            rc.pull_capture(self.phone(self.root), self.root / "mac", key, 0)
        with self.assertRaisesRegex(rc.CaptureError, "Unsafe"):
            rc.pull_capture(
                self.phone(self.root), self.root / "mac", ("Rooms", "..", "x"), 0
            )

    def test_pull_needs_one_phone_that_answers(self) -> None:
        locked = mock.Mock(spec=rc.Phone)
        locked.name = "Locked"
        locked.files.side_effect = rc.NoPhoneError("the iPhone is locked")
        result = rc.pull(self.root / "mac", [locked, self.phone(self.root)], quiet)
        self.assertEqual((len(result["pulled"]), len(result["unavailable"])), (1, 1))
        for phones in ([locked], []):
            with self.assertRaises(rc.NoPhoneError):
                rc.pull(self.root / "mac", phones, quiet)

    def test_pull_ignores_a_second_phone_without_the_app(self) -> None:
        empty = mock.Mock(spec=rc.Phone)
        empty.name = "Second"
        empty.files.side_effect = rc.NoAppError("the Sjel app is not installed")
        result = rc.pull(self.root / "mac", [empty, self.phone(self.root)], quiet)
        self.assertEqual((len(result["pulled"]), result["unavailable"]), (1, []))
        with self.assertRaisesRegex(rc.NoPhoneError, "Second.*not installed"):
            rc.pull(self.root / "mac", [empty], quiet)

    def test_complete_on_phone_keeps_the_name_form(self) -> None:
        flat = unicodedata.normalize("NFD", "Süd")
        files = [
            (f"Rooms/{flat}/s/capture.json", 1),
            (f"Rooms/{flat}/s/images/", 96),
            (f"Rooms/{flat}/s/images/a.jpg", 5),
            ("Rooms/B/s/images/a.jpg", 5),
            ("Items/C/s/capture.json", 5),
        ]
        self.assertEqual(rc.complete_on_phone(files), {("Rooms", flat, "s"): 6})

    def test_reads_devicectl_reports(self) -> None:
        def answer(report: dict, stderr: str = "") -> mock.Mock:
            def run(command: list[str], **_: object) -> mock.Mock:
                Path(command[command.index("--json-output") + 1]).write_text(
                    json.dumps(report)
                )
                return mock.Mock(returncode=0 if not stderr else 1, stderr=stderr)

            return mock.patch.object(rc.subprocess, "run", side_effect=run)

        def device(name: str, reality: str, kind: str = "iPhone") -> dict:
            return {
                "identifier": f"id-{name}",
                "deviceProperties": {"name": name},
                "hardwareProperties": {"deviceType": kind, "reality": reality},
                "connectionProperties": {"pairingState": "paired"},
            }

        devices = [
            device("A", "physical"),
            device("B", "simulated"),
            device("C", "physical", "iPad"),
        ]
        ok = {"info": {"outcome": "success"}}
        with answer(ok | {"result": {"devices": devices}}):
            self.assertEqual([p.name for p in rc.Phone.paired()], ["A"])
        files = [
            {
                "relativePath": "Captures",
                "resources": {"isDirectory": True},
                "metadata": {},
            }
        ]
        with answer(ok | {"result": {"files": files}}):
            found = rc.Phone("id", "A").files("Documents", recurse=False)
        self.assertEqual(found, [("Captures/", 0)])
        locked = "ERROR: x\n the device was still locked."
        with answer({}, locked), self.assertRaises(rc.NoPhoneError):
            rc.Phone.paired()

    # train

    def test_dataset_scales_images_and_cameras_and_ignores_exif(self) -> None:
        image = Image.open(self.folder / "images/frame_00000.jpg")
        exif = Image.Exif()
        exif[0x0112] = 6
        image.save(self.folder / "images/frame_00000.jpg", exif=exif)
        frames = rc.prepare_dataset(self.folder, self.root / "stage", 32, quiet)
        first, original = frames[0], rc.read_frames(self.folder)[0]
        self.assertEqual((first.width, first.height), (32, 24))
        with Image.open(first.image) as small:
            self.assertEqual(small.size, (32, 24))
        self.assertAlmostEqual(first.cx, original.cx / 2)
        self.assertAlmostEqual(first.fy, original.fy / 2)
        self.assertEqual(len(gs.read_points(self.root / "stage/points.ply")[0]), 40_000)

    def test_long_walks_get_smaller_images(self) -> None:
        frame = rc.Frame(Path("x"), np.eye(4), 1, 1, 1, 1, 1920, 1440)
        self.assertAlmostEqual(rc.training_size([frame] * 20, 1600), 1600 / 1920)
        scale = rc.training_size([frame] * 400, 1600)
        used = 400 * 1920 * 1440 * scale**2 * rc.IMAGE_BYTES_PER_PIXEL
        self.assertAlmostEqual(used / rc.IMAGE_MEMORY_BYTES, 1)

    def test_training_must_fit_into_the_free_memory(self) -> None:
        frame = rc.Frame(Path("x"), np.eye(4), 1, 1, 1, 1, 1920, 1440)
        frames = [frame] * 600

        def choose(free: int, wanted: str | None = None) -> tuple[str, list[str]]:
            with mock.patch.object(rc, "free_memory", return_value=free):
                return rc.choose_trainer(self.folder, wanted, frames, rc.MAX_SIDE)

        self.assertEqual(choose(13 * 10**9), ("msplat", []))
        trainer, warnings = choose(10 * 10**9)
        self.assertEqual((trainer, len(warnings)), ("brush", 1))
        for free, wanted in ((10 * 10**9, "msplat"), (10**9, None), (10**9, "brush")):
            with self.assertRaisesRegex(rc.CaptureError, "GB are free"):
                choose(free, wanted)

    def test_low_memory_stops_a_running_trainer(self) -> None:
        command = [sys.executable, "-c", "import time; time.sleep(30)"]
        start = time.monotonic()
        with (
            mock.patch.object(rc, "WATCH_SECONDS", 0.05),
            mock.patch.object(rc, "free_memory_percent", return_value=5),
            self.assertRaisesRegex(rc.CaptureError, "low on memory"),
        ):
            rc.run_trainer(command, self.root / "log", quiet, None)
        self.assertLess(time.monotonic() - start, 10)

    def test_random_points_are_in_front_of_the_cameras(self) -> None:
        self.assertEqual(rc.default_trainer(self.folder), "msplat")
        manifest = json.loads((self.folder / "capture.json").read_text())
        rc.write_json(self.folder / "capture.json", manifest | {"has_depth": False})
        self.assertEqual(rc.default_trainer(self.folder), "brush")
        rc.write_json(self.folder / "capture.json", manifest)
        (self.folder / "points.ply").unlink()
        self.assertEqual(rc.default_trainer(self.folder), "brush")
        frames = rc.prepare_dataset(self.folder, self.root / "stage", 64, quiet)
        xyz, _ = gs.read_points(self.root / "stage/points.ply")
        self.assertEqual(len(xyz), rc.RANDOM_SEED_POINTS)
        local = rc.random_points(frames[:1], 100) - frames[0].pose[:3, 3]
        self.assertTrue((local @ -frames[0].pose[:3, 2] > 0.49).all())

    def trainer(self, splats: gs.Splats) -> object:
        """A trainer that returns these splats and the true held-out views."""

        def run(job: rc.Job) -> None:
            gs.write_splats(job.ply, splats)
            for path in sorted((job.dataset / "images").iterdir())[:: rc.TEST_EVERY]:
                shutil.copy(path, job.renders / path.name)

        return mock.patch.dict(rc.TRAINERS, {"msplat": ("fake 1", run)})

    def run_train(self) -> dict:
        return rc.train(self.root, self.folder, "msplat", 5, False, quiet)

    def test_train_writes_room_coordinates_and_manifest(self) -> None:
        splats = some_splats()
        with self.trainer(splats):
            result = self.run_train()
        self.assertEqual((result["splat_count"], result["iterations"]), (50, 5))
        self.assertGreater(result["held_out_psnr"], 90)
        expected = gs.transform_splats(splats, synthetic.room_from_capture())
        written = gs.read_splats(self.folder / "splat.ply")
        np.testing.assert_allclose(written.xyz, expected.xyz, atol=1e-5)
        np.testing.assert_allclose(written.sh, expected.sh, atol=1e-5)
        self.assertEqual(self.states(), ["trained"])
        self.assertEqual(list(self.root.glob(".train-*/")), [])

    def test_failed_training_keeps_the_old_splat(self) -> None:
        with self.trainer(some_splats()):
            self.run_train()
        old = (self.folder / "splat.ply").read_bytes()
        broken = mock.Mock(side_effect=rc.CaptureError("no"))
        with (
            mock.patch.dict(rc.TRAINERS, {"msplat": ("fake", broken)}),
            self.assertRaises(rc.CaptureError),
        ):
            self.run_train()
        self.assertEqual((self.folder / "splat.ply").read_bytes(), old)
        self.assertEqual(self.states(), ["trained"])
        self.assertEqual(list(self.root.glob(".train-*/")), [])

    def train_pair(self) -> tuple[str, str]:
        with self.trainer(some_splats()):
            self.run_train()
        first = rc.version_id(self.folder)
        with self.trainer(some_splats(20)):
            self.run_train()
        return first, rc.version_id(self.folder)

    def test_restore_keeps_both_trainings(self) -> None:
        first, second = self.train_pair()
        for key, count in [(first, 50), (first, 50), (second, 20)]:
            active = rc.restore(self.root, self.folder, key)
            self.assertEqual(active["active"], key)
            self.assertEqual(rc.version_id(self.folder), key)
            self.assertEqual(len(gs.read_splats(self.folder / "splat.ply")), count)
            rows = rc.versions(self.folder)
            self.assertEqual({r["id"] for r in rows}, {first, second})
            self.assertEqual([r["active"] for r in rows], [True, False])
            self.assertEqual(rows[0]["splat"]["splat_count"], count)

    def test_restore_refuses_busy_or_damaged_versions(self) -> None:
        first, second = self.train_pair()
        with rc.exclusive(self.root, "train", "busy"), self.assertRaises(rc.BusyError):
            rc.restore(self.root, self.folder, first)
        (self.folder / "Splats" / first / "splat.ply").write_bytes(b"broken")
        for key in [first, "../" + first]:
            with self.assertRaises(rc.CaptureError):
                rc.restore(self.root, self.folder, key)
        self.assertEqual(rc.version_id(self.folder), second)

    def test_manifest_failure_restores_both_files(self) -> None:
        first, second = self.train_pair()
        replace = Path.replace

        def fail_manifest(path: Path, target: Path) -> Path:
            if target == self.folder / "splat.json" and path.name == "splat.json":
                raise OSError("disk full")
            return replace(path, target)

        with (
            mock.patch.object(Path, "replace", fail_manifest),
            self.assertRaisesRegex(OSError, "disk full"),
        ):
            rc.restore(self.root, self.folder, first)
        self.assertEqual(rc.version_id(self.folder), second)
        self.assertEqual(self.states(), ["trained"])

    def test_second_training_is_refused(self) -> None:
        with rc.exclusive(self.root, "train", "busy"), self.assertRaises(rc.BusyError):
            self.run_train()

    def test_trainer_failure_shows_its_last_lines(self) -> None:
        with self.assertRaisesRegex(rc.CaptureError, "code 3: boom"):
            rc.run_trainer(
                ["sh", "-c", "echo boom; exit 3"], self.root / "log", quiet, None
            )

    # stopping through `uv run`

    def stop_training(
        self,
        child_exits_late: bool,
        *signals: tuple[str, int, float],
        slow_start: bool = False,
    ) -> int:
        """Start a fake trainer below `uv run`, send signals, and return the exit code.

        Each signal is (target, number, seconds to wait before it). With `slow_start`, the trainer runs
        for a second before Python knows its process.
        """
        child, cleaning = self.root / "child.pid", self.root / "cleaning"
        trainer = (
            "import os, signal, sys, time\n"
            "def late(*_): time.sleep(0.7); sys.exit(1)\n"
            f"for s in (signal.SIGINT, signal.SIGTERM): signal.signal(s, late if {child_exits_late}"
            " else signal.SIG_DFL)\n"
            f"open({str(child)!r}, 'w').write(str(os.getpid()))\n"
            "time.sleep(60)\n"
        )
        # The slow removal keeps the cleanup busy while the second signal arrives.
        script = (
            "import pathlib, shutil, sys, time, room_capture as rc\n"
            "remove = shutil.rmtree\n"
            "def slow(*a, **k):\n"
            f"    pathlib.Path({str(cleaning)!r}).touch(); time.sleep(0.7); remove(*a, **k)\n"
            "shutil.rmtree = slow\n"
            "class SlowStart(rc.subprocess.Popen):\n"
            "    def __init__(self, *a, **k): super().__init__(*a, **k); time.sleep(1)\n"
            f"if {slow_start}: rc.subprocess.Popen = SlowStart\n"
            "def fake(job):\n"
            f"    rc.run_trainer([sys.executable, '-c', {trainer!r}], job.output / 'log',"
            " lambda line: None, job.lock)\n"
            "rc.TRAINERS['msplat'] = ('fake', fake)\n"
            "rc.free_memory, rc.free_memory_percent = lambda: 10**12, lambda: 100\n"
            "sys.exit(rc.main(sys.argv[1:]))\n"
        )
        here = Path(rc.__file__).resolve().parent
        command = [
            "uv",
            "run",
            "--locked",
            "--directory",
            str(here),
            "python",
            "-c",
            script,
        ]
        process = subprocess.Popen(
            [
                *command,
                "train",
                synthetic.FLAT,
                synthetic.STAMP,
                "--trainer",
                "msplat",
                "--json",
            ],
            # Keep the injected trainer in this process when testing cancellation.
            env=os.environ | {"SJEL_CAPTURES": str(self.root), "SJEL_BUILD_SLOT": "1"},
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        try:
            deadline = time.monotonic() + 20
            while not (child.is_file() and child.read_text()):
                self.assertLess(
                    time.monotonic(), deadline, "the fake trainer did not start"
                )
                time.sleep(0.05)
            self.assertEqual(len(list(self.root.glob(".train-*/"))), 1)
            for target, number, wait in signals:
                time.sleep(wait)
                if target == "group":
                    os.killpg(process.pid, number)
                else:
                    process.send_signal(number)
            code = process.wait(20)
            # uv can end first, so give the Python process a moment to finish its cleanup.
            deadline = time.monotonic() + 5
            while list(self.root.glob(".train-*/")) and time.monotonic() < deadline:
                time.sleep(0.05)
            self.assertTrue(cleaning.exists())
            self.assertEqual(list(self.root.glob(".train-*/")), [])
            with self.assertRaises(ProcessLookupError):
                os.kill(int(child.read_text()), 0)
            with rc.exclusive(self.root, "train", "the lock is still held"):
                pass
            self.assertEqual(self.states(), ["ready"])
            return code
        finally:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(process.pid, signal.SIGKILL)
            process.wait()

    def test_sigterm_to_uv_stops_the_trainer_and_cleans_up(self) -> None:
        self.assertEqual(self.stop_training(False, ("uv", signal.SIGTERM, 0)), 143)

    def test_sigint_to_the_group_cleans_up(self) -> None:
        self.assertEqual(self.stop_training(False, ("group", signal.SIGINT, 0)), 130)

    def test_a_second_signal_does_not_stop_the_cleanup(self) -> None:
        for late in (False, True):
            (self.root / "child.pid").unlink(missing_ok=True)
            with self.subTest(child_exits_late=late):
                self.stop_training(
                    late, ("group", signal.SIGINT, 0), ("group", signal.SIGTERM, 0.4)
                )

    def test_a_signal_during_the_start_stops_the_trainer(self) -> None:
        # The second signal keeps the trainer alive for longer than the cleanup of the folder takes.
        code = self.stop_training(
            True,
            ("group", signal.SIGINT, 0),
            ("group", signal.SIGTERM, 0.4),
            slow_start=True,
        )
        self.assertEqual(code, 130)

    # command line

    def test_command_line_prints_json_and_exit_codes(self) -> None:
        def call(*arguments: str) -> tuple[int, dict]:
            out = io.StringIO()
            with (
                mock.patch.dict("os.environ", {"SJEL_CAPTURES": str(self.root)}),
                contextlib.redirect_stdout(out),
            ):
                code = rc.main([*arguments, "--json"])
            return code, json.loads(out.getvalue().splitlines()[-1])

        code, listed = call("list")
        self.assertEqual((code, listed["captures"][0]["flat"]), (0, synthetic.FLAT))
        code, answer = call("check", "Nowhere", "x")
        self.assertEqual((code, answer["event"]), (1, "error"))
        with mock.patch.object(rc.Phone, "paired", return_value=[]):
            self.assertEqual(call("pull")[0], rc.EXIT_NO_PHONE)


class RefineTests(TemporaryRoot):
    def setUp(self) -> None:
        super().setUp()
        self.folder = self.root / "Rooms" / "Flat" / "Walk"
        images = self.folder / "images"
        images.mkdir(parents=True)
        frames = []
        for i in range(rc.MIN_FRAMES):
            path = images / f"{i}.png"
            Image.new("RGB", (8, 8), (i, i, i)).save(path)
            frames.append(
                dict(
                    file_path=f"images/{path.name}", transform_matrix=np.eye(4).tolist()
                )
            )
        rc.write_json(
            self.folder / "transforms.json",
            dict(frames=frames, fl_x=6, fl_y=6, cx=4, cy=4, w=8, h=8),
        )
        names = dict(flat="Flat", stamp="Walk")
        rc.write_json(
            self.folder / "capture.json",
            dict(
                **names,
                format=rc.ROOM_FORMAT,
                frame_count=len(frames),
                room_from_capture=synthetic.room_from_capture().T.ravel().tolist(),
            ),
        )
        rc.write_json(
            self.folder / "splat.json",
            dict(**names, format=rc.SPLAT_FORMAT, splat_count=50),
        )
        gs.write_splats(self.folder / "splat.ply", some_splats())
        self.active = rc.version_id(self.folder)
        self.calls = []
        self.errors = [10, 10, 7]
        self.output_count = 50
        for name, value in (
            ("free_memory", 10**12),
            ("free_memory_percent", 100),
            ("brush_binary", "brush"),
        ):
            self.enterContext(mock.patch.object(rc, name, return_value=value))
        self.enterContext(mock.patch.object(rc, "BRUSH_CACHE", self.root / "cache"))

    def brush(self, command, log, _line, lock, environment, _folder):
        self.assertEqual(environment["RAYON_NUM_THREADS"], "1")
        self.assertEqual(environment["TOKIO_WORKER_THREADS"], "1")
        self.assertIsNotNone(lock)
        args = command[2:]
        args.remove("--eval-save-to-disk")
        options = dict(zip(args[::2], args[1::2], strict=True))
        self.assertEqual(options["--eval-split-every"], "8")
        self.assertEqual(options["--mean-noise-weight"], "0")
        self.assertEqual(options["--growth-stop-iter"], "0")
        self.assertEqual(options["--max-splats"], "50")
        self.assertGreater(int(options["--refine-every"]), rc.REFINE_STEPS)
        steps = int(options["--total-steps"])
        self.assertEqual(steps, 1 if len(self.calls) < 2 else rc.REFINE_STEPS)
        for key in (
            "mean",
            "mean-end",
            "coeffs-dc",
            "opac",
            "scale",
            "scale-end",
            "rotation",
        ):
            rate = float(options[f"--lr-{key}"])
            if steps == 1:
                self.assertEqual(rate, 1e-30)
            else:
                self.assertTrue(1e-30 < rate < 0.01)
        dataset = Path(command[1])
        self.assertEqual(
            (dataset / "init.ply").read_bytes(),
            (self.folder / "splat.ply").read_bytes(),
        )
        self.assertFalse((dataset / "points.ply").exists())
        frames = rc.read_frames(dataset)
        np.testing.assert_allclose(frames[0].pose, synthetic.room_from_capture())
        self.calls.append([frame.image.stat().st_ino for frame in frames])
        renders = log.parent / f"eval_{steps}"
        renders.mkdir()
        err = self.errors[len(self.calls) - 1]
        for frame in frames[::8]:
            with Image.open(frame.image) as image:
                image.point(lambda n: n + err).save(renders / frame.image.name)
        gs.write_splats(log.parent / "raw.ply", some_splats(self.output_count))

    def run_refine(self):
        with mock.patch.object(rc, "run_trainer", side_effect=self.brush):
            return rc.refine(self.root, self.folder, quiet)

    def test_saves_only_a_better_alternative_with_one_dataset(self):
        with mock.patch.object(shutil, "which", return_value=None) as lookup:
            result = self.run_refine()
        self.assertNotIn("macmon", [call.args[0] for call in lookup.call_args_list])
        self.assertEqual(len(self.calls), 3)
        self.assertEqual(self.calls, [self.calls[0]] * 3)
        self.assertEqual(result["comparison_views"], 2)
        self.assertEqual(result["baseline_psnr"][0], result["baseline_psnr"][1])
        self.assertGreater(result["gain_db"], 3)
        self.assertEqual(rc.version_id(self.folder), self.active)
        self.assertEqual(len(rc.versions(self.folder)), 2)
        candidate = result["saved_version"]
        self.assertEqual(
            rc.restore(self.root, self.folder, candidate)["active"], candidate
        )
        rc.restore(self.root, self.folder, self.active)
        self.assertEqual(rc.version_id(self.folder), self.active)

    def test_inconclusive_comparison_does_not_save(self):
        self.errors = [14, 10, 9]
        self.assertIsNone(self.run_refine()["saved_version"])
        self.assertEqual(len(rc.versions(self.folder)), 1)
        self.assertEqual(rc.version_id(self.folder), self.active)

    def test_count_change_and_busy_lock_do_not_replace_active(self):
        with rc.exclusive(self.root, "train", "busy"), self.assertRaises(rc.BusyError):
            self.run_refine()
        self.output_count = 51
        with self.assertRaisesRegex(rc.CaptureError, "changed the splat count"):
            self.run_refine()
        self.assertEqual(rc.version_id(self.folder), self.active)
        self.assertEqual(list(self.root.glob(".train-*")), [])

    def test_extra_evaluation_frame_stops_comparison(self):
        def wrong_split(*args, **kwargs):
            self.brush(*args, **kwargs)
            (args[1].parent / "eval_1" / "00001.png").touch()

        with (
            mock.patch.object(rc, "run_trainer", side_effect=wrong_split),
            self.assertRaisesRegex(rc.CaptureError, "evaluation split"),
        ):
            rc.refine(self.root, self.folder, quiet)
        self.assertEqual(len(self.calls), 1)
        self.assertEqual(rc.version_id(self.folder), self.active)
        self.assertEqual(list(self.root.glob(".train-*")), [])


class SlotTests(unittest.TestCase):
    def test_heavy_commands_enter_the_slot_once(self):
        for command in (
            ["photos", "Flat", "Walk", "photo.jpg"],
            ["combine", "Flat", "--save", "Combined"],
            ["train", "Flat", "Walk", "--preview"],
            ["refresh", "Flat", "--pull"],
            ["refine", "Flat", "Walk"],
        ):
            args = [*command, "--json"]
            with (
                self.subTest(command=command),
                mock.patch.dict(os.environ, {"SJEL_BUILD_SLOT": ""}),
                mock.patch.object(os, "execv", side_effect=SystemExit) as execute,
                mock.patch.object(rc, "run_command", return_value=({}, 0)) as run,
                mock.patch.object(rc, "print_json"),
                mock.patch.object(signal, "signal"),
            ):
                with self.assertRaises(SystemExit):
                    rc.main(args)
                run.assert_not_called()
                slot = Path(rc.__file__).resolve().parents[1] / "shell/build-slot"
                execute.assert_called_once_with(
                    slot, [str(slot), sys.executable, rc.__file__, *args]
                )
                os.environ["SJEL_BUILD_SLOT"] = "1"
                self.assertEqual(rc.main(args), 0)
                run.assert_called_once()
                self.assertEqual(execute.call_count, 1)

    def test_synthetic_jobs_take_the_slot_before_starting(self):
        for command in ("make", "bench", "measure"):
            with (
                self.subTest(command=command),
                mock.patch.object(sys, "argv", [synthetic.__file__, command, "sample"]),
                mock.patch.object(
                    rc, "take_build_slot", side_effect=SystemExit
                ) as take,
                self.assertRaises(SystemExit),
            ):
                synthetic.main()
            take.assert_called_once_with(synthetic.__file__)


class SetupTests(TemporaryRoot):
    def test_installs_only_an_archive_with_the_pinned_hash(self) -> None:
        archive = self.root / "a.tar.xz"
        with tarfile.open(archive, "w:xz") as tar:
            for name in ("top/brush_app", "top/README.md", "../LICENSE"):
                member = tarfile.TarInfo(name)
                member.size = 2
                tar.addfile(member, io.BytesIO(b"hi"))
        folder, link = self.root / "share/0", self.root / "bin/brush_app"
        with self.assertRaisesRegex(rc.CaptureError, "SHA-256"):
            rc.install_brush(archive, folder, link)
        self.assertFalse(folder.exists() or link.exists())
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        for _ in range(2):
            rc.install_brush(archive, folder, link, digest)
        self.assertEqual(link.resolve(), (folder / "brush_app").resolve())
        self.assertEqual(
            sorted(p.name for p in folder.iterdir()), ["LICENSE", "brush_app"]
        )
        link.unlink()
        link.write_text("mine")
        with self.assertRaisesRegex(rc.CaptureError, "not a link"):
            rc.install_brush(archive, folder, link, digest)


if __name__ == "__main__":
    unittest.main()
