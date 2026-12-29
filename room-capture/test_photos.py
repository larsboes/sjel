"""Fast tests of the photo import. They start neither COLMAP nor a trainer."""

from __future__ import annotations

import json
import unittest
from pathlib import Path
from unittest import mock

import numpy as np

import photos
import registration
import splats as gs
from synthetic import rotation
from test_room_capture import TemporaryRoot


def element(
    centre: list[float], x: list[float], normal: list[float], size: list[float]
) -> dict:
    m = np.eye(4)
    m[:3, 0], m[:3, 2], m[:3, 3] = x, normal, centre
    m[:3, 1] = np.cross(normal, x)
    return {"transform": m.T.ravel().tolist(), "dimensions": [*size, 0]}


def l_shaped_scan() -> dict:
    """An L-shaped room, so that only one of the four quarter turns fits."""
    corners = [(-2, -3), (2, -3), (2, 0.5), (0.5, 0.5), (0.5, 3), (-2, 3)]
    walls = []
    for a, b in zip(corners, corners[1:] + corners[:1], strict=True):
        along = np.array([b[0] - a[0], 0, b[1] - a[1]], float)
        length = float(np.linalg.norm(along))
        along /= length
        centre = [(a[0] + b[0]) / 2, 0, (a[1] + b[1]) / 2]
        walls.append(element(centre, along, np.cross(along, [0, 1, 0]), [length, 2.5]))
    floor = element([0, -1.25, 0], [1, 0, 0], [0, 1, 0], [4, 6])
    # The local y axis of this floor is -z.
    floor["polygonCorners"] = [[x, -z, 0] for x, z in corners]
    return {"walls": walls, "floors": [floor]}


class RegistrationTests(unittest.TestCase):
    def test_finds_size_turn_and_place_in_the_scan(self) -> None:
        rng, scan = np.random.default_rng(1), l_shaped_scan()
        parts = []
        for p in registration.planes_of(scan):
            flat = rng.uniform(-1, 1, (300, 2)) * p.half @ p.axes[:, :2].T
            parts.append(p.centre + flat + rng.normal(0, 0.01, (300, 3)))
        parts.append(rng.uniform([-2, -1.2, -3], [2, 1, 3], (600, 3)))  # furniture
        points = np.concatenate(parts)
        eyes = np.stack(
            [
                rng.uniform(-1.7, 0.2, 30),
                rng.uniform(-0.2, 0.4, 30),
                rng.uniform(-2.7, 2.7, 30),
            ],
            1,
        )
        cameras = np.tile(np.eye(4), (30, 1, 1))
        for camera, eye in zip(cameras, eyes, strict=True):
            camera[:3, :3] = rotation(1, rng.uniform(0, 360)) @ rotation(
                0, rng.uniform(-40, 30)
            )
            camera[:3, 3] = eye
        turn, scale, shift = rotation(0, 50) @ rotation(2, 110), 0.3, [4.0, -1.0, 2.0]
        moved = cameras.copy()
        moved[:, :3, :3] = turn @ cameras[:, :3, :3]
        moved[:, :3, 3] = eyes @ turn.T * scale + shift
        fit = registration.register(points @ turn.T * scale + shift, moved, scan)
        found = moved[:, :3, 3] @ fit.matrix[:3, :3].T + fit.matrix[:3, 3]
        self.assertLess(np.linalg.norm(found - eyes, axis=1).max(), 0.02)
        self.assertEqual(fit.inside, 1)
        self.assertLess(fit.runner_up, photos.MAX_RUNNER_UP)

    def test_furniture_faces_enclose_the_piece(self) -> None:
        box = element([1, 0, 2], [1, 0, 0], [0, 0, 1], [2, 1]) | {
            "dimensions": [2, 1, 4]
        }
        faces = registration.furniture({"objects": [box]})
        distance = registration.nearest(
            np.array([[2.5, 0, 2], [1, 0, 4], [1, 0, 2]]), faces
        )[0]
        np.testing.assert_allclose(distance, [0.5, 0, 0.5])


class ModelTests(TemporaryRoot):
    def test_reads_camera_centre_and_direction(self) -> None:
        # World to camera: x right, y down, z forward. The camera is at (1, 2, 3).
        turn = rotation(1, 40) @ rotation(0, 20)
        q, t = gs.quat_from_matrix(turn), -turn @ [1, 2, 3]
        values = " ".join(map(str, [*q, *t]))
        (self.root / "images.txt").write_text(
            f"# header\n1 {values} 7 lens/IMG_2.jpg\n0 0 -1\n"
        )
        name, camera, pose = photos.read_cameras(self.root)[0]
        self.assertEqual((name, camera), ("lens/IMG_2.jpg", 7))
        np.testing.assert_allclose(pose[:3, 3], [1, 2, 3], atol=1e-6)
        np.testing.assert_allclose(-pose[:3, 2], turn[2], atol=1e-6)
        np.testing.assert_allclose(pose[:3, 1], -turn[1], atol=1e-6)

    def test_drops_points_seen_in_two_photos(self) -> None:
        track = "1 0 2 0"
        (self.root / "points3D.txt").write_text(
            f"1 1 2 3 9 8 7 0.5 {track} 3 0\n2 1 2 3 9 8 7 0.5 {track}\n3 1 2 3 9 8 7 5 {track} 3 0\n"
        )
        xyz, rgb = photos.read_points(self.root)
        self.assertEqual((xyz.tolist(), rgb.tolist()), ([[1, 2, 3]], [[9, 8, 7]]))

    def test_compares_neighbours_and_closes_the_walk(self) -> None:
        chosen = set(photos.pairs(90))
        self.assertIn((10, 18), chosen)
        self.assertIn((0, 87), chosen)
        self.assertLess(len(chosen), 90 * 89 / 2 / 3)

    def test_reuses_solved_cameras_for_the_same_photos(self) -> None:
        settings = [
            ["a"],
            photos.WORK_SIDE,
            photos.MATCH_SIDE,
            photos.FEATURES,
            photos.NEIGHBOURS,
            photos.LOOP_STEP,
        ]
        (self.root / "sparse/0").mkdir(parents=True)
        (self.root / "solved.json").write_text(
            json.dumps({"settings": settings, "model": "sparse/0"})
        )
        with mock.patch.object(photos, "tool", side_effect=AssertionError):
            self.assertEqual(
                photos.solve([], ["a"], self.root, print), self.root / "sparse/0"
            )

    def test_never_replaces_a_capture(self) -> None:
        with self.assertRaisesRegex(photos.PhotoError, "already exists"):
            photos.import_photos(
                [], Path("/none"), "f", "s", self.root, self.root, print
            )


class QualityFilterTests(unittest.TestCase):
    def _sample(self) -> list[dict]:
        return [
            {"path": Path("1.jpg"), "lens": "wide", "exposure_s": 0.01},
            {"path": Path("2.jpg"), "lens": "wide", "exposure_s": 0.02},
            {"path": Path("3.jpg"), "lens": "wide", "exposure_s": 0.05},
            {"path": Path("4.jpg"), "lens": "wide", "exposure_s": 0.015},
            {"path": Path("5.jpg"), "lens": "main", "exposure_s": 0.02},
        ]

    def test_warns_without_dropping_by_default(self) -> None:
        kept, warnings, quality = photos.filter_photos(self._sample())
        self.assertEqual(len(kept), 5)
        self.assertEqual(quality["lens_groups"], 2)
        self.assertEqual(quality["slow_exposure"], 1)
        self.assertEqual(quality["dropped_other_lens"], 0)
        self.assertEqual(quality["dropped_slow"], 0)
        self.assertEqual(len(warnings), 2)

    def test_drops_slow_and_secondary_lens_when_requested(self) -> None:
        kept, warnings, quality = photos.filter_photos(
            self._sample(), max_exposure=0.033, single_lens=True
        )
        self.assertEqual([p["path"].name for p in kept], ["1.jpg", "2.jpg", "4.jpg"])
        self.assertEqual(quality["dropped_other_lens"], 1)
        self.assertEqual(quality["dropped_slow"], 1)
        self.assertEqual(warnings, [])

    def test_refuses_when_too_few_remain(self) -> None:
        with self.assertRaisesRegex(photos.PhotoError, "at least 3"):
            photos.filter_photos(self._sample(), max_exposure=0.012)


if __name__ == "__main__":
    unittest.main()
