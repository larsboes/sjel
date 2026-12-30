"""A rigid fit should recover both capture offsets, even for differently placed world origins."""

import shutil
import subprocess
from unittest import mock
import auto_refresh
import guide
import combine
import numpy as np
import room_capture as rc
import registration
import splats
import synthetic
from test_photos import l_shaped_scan
from test_room_capture import TemporaryRoot


class CombineTests(TemporaryRoot):
    def setUp(self):
        super().setUp()
        self.vault = self.root / "vault"
        self.scans = self.vault / "Areas/Housing" / synthetic.FLAT / "Scans"
        self.first = synthetic.make(self.root, frames=16, width=64)
        self.second = self.first.with_name("2029-01-02_1234")
        shutil.copytree(self.first, self.second)
        self.motion = np.eye(4)
        self.motion[:3, :3] = registration.yaw_matrix(-113)
        self.motion[:3, 3] = [1, -0.25, 2]
        for folder, offset in [(self.first, np.eye(4)), (self.second, self.motion)]:
            plan = l_shaped_scan()
            scan = self.scans / folder.name
            scan.mkdir(parents=True)
            for item in plan["walls"] + plan["floors"]:
                m = np.array(item["transform"]).reshape(4, 4).T
                item["transform"] = (offset @ m).T.ravel().tolist()
            rc.write_json(scan / "room.json", plan)
            rc.write_json(scan / "objects.json", {"objects": []})
            manifest = rc.room_manifest(folder)
            transform = offset @ rc.room_from_capture(manifest)
            rc.write_json(
                folder / "capture.json",
                manifest
                | {
                    "stamp": folder.name,
                    "room_from_capture": transform.T.ravel().tolist(),
                },
            )

    def test_combine(self):
        def join(save):
            return rc.combine_rooms(self.first.parent, self.vault, save)

        name = "2030-01-02_1250"
        self.assertEqual(join(None)["frames"], 16)
        for frame in rc.read_frames(self.first):
            with frame.image.open("ab") as file:
                file.write(b"variant")
        target = self.first.with_name(name)
        self.assertFalse(target.exists())
        self.assertEqual(join(name)["frames"], 32)
        frames = rc.read_frames(target)
        self.assertEqual(len(frames), 32)
        self.assertEqual(len({f.image for f in frames}), 32)
        np.testing.assert_allclose(frames[0].pose, frames[16].pose, atol=1e-6)
        xyz, _ = splats.read_points(target / "points.ply")
        self.assertEqual(len(xyz), 80000)
        np.testing.assert_allclose(xyz[:40000], xyz[40000:], atol=1e-5)
        self.assertEqual(rc.verify_room(target)["stamp"], name)
        self.assertEqual(join(name)["unchanged"], name)
        with (self.first / "images/frame_00000.jpg").open("ab") as file:
            file.write(b"change")
        with self.assertRaisesRegex(rc.CaptureError, "already exists"):
            join(name)
        self.assertTrue((self.scans / name / "merge.json").exists())
        self.assertEqual(rc.verify_room(self.first)["frame_count"], 16)

    def test_ambiguous(self):
        for folder in (self.first, self.second):
            file = self.scans / folder.name / "room.json"
            plan = rc.read_json(file)
            plan["walls"] = plan["walls"][:1] * 4
            rc.write_json(file, plan)
        with self.assertRaisesRegex(rc.CaptureError, "weak or ambiguous"):
            rc.combine_rooms(self.first.parent, self.vault, "2030-01-02_1250")

    def test_refresh(self):
        old = splats.Splats(
            np.zeros((1, 3)),
            np.zeros((1, 3)),
            np.array([[1.0, 0, 0, 0]]),
            np.ones(1),
            np.zeros((1, 1, 3)),
        )
        splats.write_splats(self.second / "splat.ply", old)
        rc.write_json(self.second / "splat.json", dict(format=rc.SPLAT_FORMAT))

        def fake(job):
            initial = splats.read_splats(job.dataset / "init.ply")
            self.assertGreater(len(initial), 1)
            np.testing.assert_allclose(initial.xyz[0], 0, atol=1e-6)
            self.assertTrue(job.refreshing)
            shutil.copyfile(job.dataset / "init.ply", job.ply)

        with (
            mock.patch.object(rc, "vault_root", return_value=self.vault),
            mock.patch.object(rc, "brush_binary"),
            mock.patch.object(rc, "free_memory", return_value=10**11),
            mock.patch.dict(rc.TRAINERS, {"brush": ("fake", fake)}),
            mock.patch.object(rc, "held_out_psnr", return_value=21.5),
        ):
            result = rc.refresh(self.root, synthetic.FLAT, lambda *a, **k: None)
            self.assertEqual(result["refresh_psnr"], 21.5)
            self.assertEqual(result["prior_splats"], 1)
            self.assertFalse(
                rc.refresh(self.root, synthetic.FLAT, lambda *a, **k: None)["trained"]
            )
        np.testing.assert_array_equal(
            splats.read_splats(self.second / "splat.ply").xyz, old.xyz
        )
        with self.assertRaisesRegex(rc.CaptureError, "changed"):
            rc.write_json(
                self.second / "splat.json", dict(format=rc.SPLAT_FORMAT, iterations=2)
            )
            rc.warm_start(self.first.parent / result["stamp"], self.root)

    def test_guided_walk_keeps_the_apartment_and_retries_only_the_upload(self):
        source = "2030-01-02_1250"
        base = self.second.parent
        rc.combine_rooms(base, self.vault, source)
        original = base / source
        (original / "splat.ply").write_bytes(b"existing")
        rc.write_json(original / "splat.json", {"format": rc.SPLAT_FORMAT})
        reference = self.scans / self.second.name
        (reference / "worldmap.arworldmap").write_bytes(b"map")
        guidance = guide.make(original, self.scans)
        self.assertTrue(guidance["targets"])
        self.assertEqual(guidance["primary"], self.second.name)
        stamp = "2030-01-02_1300"
        scan = self.scans / stamp
        shutil.copytree(reference, scan)
        plan = rc.read_json(scan / "room.json")
        plan["walls"] = plan["walls"][:4]
        rc.write_json(scan / "room.json", plan)
        rc.write_json(scan / "labels.json", {})
        rc.write_json(scan / "walk-request.json", guidance | {"photos": 16})
        # A second walk with no matching photos must not block this one.
        waiting = self.scans / "2030-01-02_1301"
        shutil.copytree(scan, waiting)
        rc.write_json(waiting / "walk-status.json", {"state": "review"})
        with mock.patch.object(rc.Phone, "paired", return_value=[]):
            auto_refresh.process(self.root, scan, {})
        self.assertEqual(rc.read_json(scan / "walk-status.json")["state"], "waiting")
        walk = base / stamp
        shutil.copytree(self.second, walk)
        rc.write_json(walk / "capture.json", rc.room_manifest(walk) | {"stamp": stamp})
        for frame in rc.read_frames(walk):
            with frame.image.open("ab") as file:
                file.write(b"new")

        def fake_train(root, folder, *args, **kwargs):
            record = rc.read_json(folder / "merge.json")
            self.assertEqual(record["seed"]["stamp"], source)
            self.assertEqual(record["primary"], self.second.name)
            self.assertEqual(record["unique_frames"][stamp], 16)
            self.assertEqual(record["frames"], 32)
            self.assertEqual(
                len(rc.read_json(self.scans / folder.name / "room.json")["walls"]), 6
            )
            (folder / "splat.ply").write_bytes(b"new")
            rc.write_json(folder / "splat.json", {"format": rc.SPLAT_FORMAT})
            return {"stamp": folder.name}

        with (
            mock.patch.object(rc, "vault_root", return_value=self.vault),
            mock.patch.object(rc, "train", side_effect=fake_train) as train,
            mock.patch.object(
                auto_refresh,
                "sync",
                side_effect=[subprocess.TimeoutExpired("send", 1), None],
            ) as sync,
        ):
            with mock.patch.object(rc, "refresh", side_effect=rc.BusyError("busy")):
                auto_refresh.process(self.root, *next(auto_refresh.pending(self.vault)))
            self.assertEqual(
                next(auto_refresh.pending(self.vault))[1]["state"], "waiting"
            )
            with mock.patch.object(
                rc, "train", side_effect=rc.CaptureError("low memory")
            ) as interrupted:
                auto_refresh.process(self.root, *next(auto_refresh.pending(self.vault)))
            self.assertEqual(
                next(auto_refresh.pending(self.vault))[1]["state"], "retry"
            )
            with self.assertRaises(subprocess.TimeoutExpired):
                auto_refresh.process(self.root, *next(auto_refresh.pending(self.vault)))
            queued, state = next(auto_refresh.pending(self.vault))
            self.assertEqual(state["state"], "sync")
            auto_refresh.process(self.root, queued, state)
            train.assert_called_once()
            self.assertEqual(train.call_args.args[1], interrupted.call_args.args[1])
            self.assertEqual(sync.call_count, 2)
            self.assertEqual(sync.call_args.args, (synthetic.FLAT, state["stamp"]))
        self.assertFalse(list(auto_refresh.pending(self.vault)))
        self.assertEqual(
            rc.combine_rooms(base, self.vault, None)["unchanged"], state["stamp"]
        )
        self.assertEqual((original / "splat.ply").read_bytes(), b"existing")
        (reference / "worldmap.arworldmap").write_bytes(b"different")
        with self.assertRaisesRegex(rc.CaptureError, "does not match"):
            rc.walk_reference(scan, base)

    def test_guided_walk_rejects_bad_alignment(self):
        plan = l_shaped_scan()
        for i in [0, 1, 2]:
            delta = np.eye(4)
            delta[i, 3] = 0.5
            with self.assertRaises(ValueError):
                combine.check_walk(plan, plan, delta)
        with self.assertRaises(ValueError):
            combine.check_walk(
                plan, plan | {"walls": [plan["walls"][0]] * 4}, np.eye(4)
            )

    def test_fixture(self):
        def item(key, category, height):
            matrix = np.eye(4)
            matrix[1, 3] = height
            return dict(
                identifier=key,
                category={category: {}},
                dimensions=[1, 0.2, 1],
                transform=matrix.T.ravel().tolist(),
            )

        current = {"objects": [item("a", "oven", 0.5)]}
        older = {"objects": [item("b", "stove", 0.7), item("c", "chair", 0.8)]}
        listing = {"objects": []}
        args = (
            current,
            listing,
            older,
            [dict(source_id="b", category="Stove")],
            np.eye(4),
        )
        self.assertEqual(combine.fixtures(*args), ["b"])
        self.assertEqual(combine.fixtures(*args), [])
        self.assertEqual(current["objects"][1]["parentIdentifier"], "a")
        self.assertEqual(len(current["objects"]), 2)

    def test_depth_corrects_photo_scale_and_separate_offset(self):
        rng = np.random.default_rng(42)
        points = rng.uniform(-1, 1, (3500, 3))
        points[:800, 0] += 4
        depth = points * 0.93
        depth[:800, 1] += 0.18
        tracks = [[0, 1, 2, 3, 4]] * 800 + [[5, 6, 7, 8, 9, 10]] * 2699 + [[4, 5, 6]]
        group = combine.camera_group(tracks, 11)
        self.assertEqual(int(group[2].sum()), 1)
        fit = combine.refine_points(
            points, depth, np.array([[0, 0, 0], [4, 0, 0]]), group
        )
        self.assertAlmostEqual(fit["scale"], 0.93, delta=0.01)
        self.assertEqual(fit["local"]["cameras"], list(range(5)))
        self.assertLess(fit["after_m"], 0.02)
        adjusted = points.copy()
        for mask, matrix in combine.corrections(len(points), fit, "points"):
            adjusted[mask] = combine.moved(points[mask], matrix)
        self.assertLess(np.linalg.norm(adjusted - depth, axis=1).mean(), 0.02)

    def test_missing_original_is_not_an_update(self):
        def join():
            return rc.combine_rooms(self.first.parent, self.vault, "2030-01-02_1250")

        join()
        (self.first / "points.ply").rename(self.root / "saved.ply")
        with self.assertRaisesRegex(rc.CaptureError, "missing"):
            join()
        self.first.rename(self.root / "offline")
        with self.assertRaisesRegex(rc.CaptureError, "missing"):
            join()
