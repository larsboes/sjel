# /// script
# requires-python = "==3.13.*"
# dependencies = ["bpy==5.3.1", "numpy"]
# ///
"""Blender renders the rooms that model.ts wrote. `web/render-room` starts it:

uv run --script render/scene.py <folder with scene.json> <folder for pictures> <width> <samples>

It prints the path of each finished picture.
"""

from __future__ import annotations

import json
import math
import sys
from pathlib import Path

import bpy
import numpy as np
from mathutils import Vector

SHAPE = 1.5
EXPOSURE = 0.3
SKY = ((0.72, 0.84, 1), 2.2)
DAY = (0.86, 0.93, 1)
DAY_WATTS = 45  # for each square metre of window
LAMP = ((1, 0.84, 0.66), 130)
# The real direction of the sun is unknown. It shines through the largest window, from the side and not too high.
SUN = {"energy": 5, "angle": 0.012, "color": (1, 0.87, 0.7)}
SUN_BESIDE, SUN_FALLS = 0.45, 0.62
# The boards of the floor: metres of the picture, and how many rows it holds.
BOARDS, ROWS, PIXELS = 2.6, 13, 2048


def grain(obj: bpy.types.Object) -> None:
    """Puts metres on each face, with the first axis along the longer side, so that wood runs the right way."""
    mesh = obj.data
    layer = mesh.uv_layers.new(name="grain")
    layer.active = layer.active_render = True
    places = [v.co for v in mesh.vertices]
    if material_look(obj) == "floor":
        for loop in mesh.loops:
            at = obj.matrix_world @ places[loop.vertex_index]
            layer.data[loop.index].uv = (at.x, at.y)
        return
    size = [max(p[i] for p in places) - min(p[i] for p in places) for i in range(3)]
    # Each board starts at another place of the pattern.
    shift = math.fmod(abs(obj.matrix_world.translation.dot((7.3, 3.1, 5.7))), 20)
    for face in mesh.polygons:
        flat = max(range(3), key=lambda i: abs(face.normal[i]))
        long, short = sorted((i for i in range(3) if i != flat), key=lambda i: -size[i])
        for index in face.loop_indices:
            p = places[mesh.loops[index].vertex_index]
            layer.data[index].uv = (p[long] + shift, p[short] + shift + flat * 0.7)


def material_look(obj: bpy.types.Object) -> str:
    return obj.data.materials[0].name.split("|")[0] if obj.data.materials else ""


def boards() -> bpy.types.Image:
    """Boards as brightness around one, which the colour of the floor multiplies. The same numbers give the same floor."""
    random = np.random.default_rng(7)
    light = np.ones((PIXELS, PIXELS))
    edges = np.linspace(0, PIXELS, ROWS + 1).astype(int)
    for top, bottom in zip(edges, edges[1:]):
        along = (np.arange(PIXELS) - random.integers(PIXELS)) % PIXELS
        tones = random.uniform(0.86, 1.12, 2)
        streaks = np.zeros((bottom - top, PIXELS))
        for strength, fine in ((0.08, 5), (0.08, 14), (0.05, 60)):
            steps = np.linspace(0, fine, PIXELS, endpoint=False)
            for row in streaks:
                points = random.normal(size=fine)
                row += strength * np.interp(
                    steps, np.arange(fine + 1), np.append(points, points[0])
                )
        row = np.where(along < PIXELS // 2, *tones) * (1 + streaks)
        row[:3] *= 0.45
        row[:, (along < 3) | (abs(along - PIXELS // 2) < 2)] *= 0.45
        light[top:bottom] = row
    image = bpy.data.images.new("boards", PIXELS, PIXELS, float_buffer=True)
    image.colorspace_settings.name = "Non-Color"
    pixels = np.ones((PIXELS, PIXELS, 4), "f4")
    pixels[..., :3] = np.clip(light, 0.1, 1.6)[..., None]
    image.pixels.foreach_set(pixels.ravel())
    return image


class Paint:
    """Builds one material from its look and the colour that the file gives it."""

    def __init__(self, material: bpy.types.Material, angle: float):
        look = material.name.split("|")[0]
        old = material.node_tree.nodes.get("Principled BSDF")
        self.colour = tuple(old.inputs["Base Color"].default_value)[:3]
        self.nodes, self.links = material.node_tree.nodes, material.node_tree.links
        self.nodes.clear()
        self.body = self.add("ShaderNodeBsdfPrincipled")
        self.link(self.body, 0, self.add("ShaderNodeOutputMaterial"), 0)
        self.set("Base Color", (*self.colour, 1))
        rough = {"metal": 0.25, "gloss": 0.25, "wood": 0.42, "floor": 0.42}
        self.set(
            "Roughness",
            rough.get(look, 0.9 if look in ("cloth", "walls", "ceiling") else 0.4),
        )
        self.set("Metallic", float(look == "metal"))
        if look == "wood":
            self.wood()
        elif look == "floor":
            self.floor(angle)
        elif look == "cloth":
            self.set("Sheen Weight", 0.25)
            self.rough_surface(420, 0.5, 0.006)
        elif look == "walls":
            self.rough_surface(90, 0.04, 0.001)

    def add(self, kind: str, **inputs: object) -> bpy.types.Node:
        node = self.nodes.new(kind)
        for name, value in inputs.items():
            node.inputs[name.replace("_", " ")].default_value = value
        return node

    def set(self, name: str, value: object) -> None:
        self.body.inputs[name].default_value = value

    def link(self, a: bpy.types.Node, out: object, b: bpy.types.Node, into: object):
        self.links.new(a.outputs[out], b.inputs[into])

    def bump(self, node: bpy.types.Node, strength: float, metres: float) -> None:
        bump = self.add("ShaderNodeBump", Strength=strength, Distance=metres)
        self.link(node, 0, bump, "Height")
        self.link(bump, 0, self.body, "Normal")

    def rough_surface(self, scale: float, strength: float, metres: float) -> None:
        noise = self.add("ShaderNodeTexNoise", Scale=scale, Detail=3)
        self.link(self.add("ShaderNodeTexCoord"), "Object", noise, "Vector")
        self.bump(noise, strength, metres)

    def mapped(self, scale: tuple, turn: float = 0) -> bpy.types.Node:
        mapping = self.add("ShaderNodeMapping", Scale=scale, Rotation=(0, 0, turn))
        self.link(self.add("ShaderNodeTexCoord"), "UV", mapping, 0)
        return mapping

    def wood(self) -> None:
        noise = self.add("ShaderNodeTexNoise", Detail=8, Distortion=0.6)
        self.link(self.mapped((1.4, 34, 1)), 0, noise, "Vector")
        ramp = self.add("ShaderNodeValToRGB")
        for stop, at, light in zip(ramp.color_ramp.elements, (0.3, 0.72), (0.62, 1.3)):
            stop.position = at
            stop.color = (*(min(0.9, c * light) for c in self.colour), 1)
        self.link(noise, 0, ramp, 0)
        self.link(ramp, 0, self.body, "Base Color")
        self.bump(noise, 0.08, 0.002)

    def floor(self, angle: float) -> None:
        image = self.add("ShaderNodeTexImage")
        image.image = boards()
        self.link(self.mapped((1 / BOARDS,) * 3, angle), 0, image, 0)
        mix = self.add("ShaderNodeMix")
        mix.data_type, mix.blend_type = "RGBA", "MULTIPLY"
        mix.inputs[0].default_value = 1
        mix.inputs[6].default_value = (*self.colour, 1)
        self.link(image, 0, mix, 7)
        self.link(mix, 2, self.body, "Base Color")
        self.bump(image, 0.25, 0.002)


def place(name: str, data: object, at: object, way: Vector) -> bpy.types.Object:
    """An object that looks along `way`."""
    made = bpy.data.objects.new(name, data)
    bpy.context.scene.collection.objects.link(made)
    made.location = at
    made.rotation_euler = way.to_track_quat("-Z", "Y").to_euler()
    return made


def light(plan: dict) -> None:
    world = bpy.data.worlds.new("sky")
    bpy.context.scene.world = world
    world.use_nodes = True
    sky = world.node_tree.nodes["Background"]
    sky.inputs[0].default_value, sky.inputs[1].default_value = (*SKY[0], 1), SKY[1]
    windows = plan["lights"]
    for window in windows:
        area = bpy.data.lights.new("window", "AREA")
        area.shape, area.color = "RECTANGLE", DAY
        area.size, area.size_y = window["width"], window["height"]
        area.energy = DAY_WATTS * area.size * area.size_y
        place(
            "window", area, window["at"], Vector(window["way"])
        ).visible_camera = False
    if not windows:
        lamp = bpy.data.lights.new("lamp", "POINT")
        lamp.color, lamp.energy = LAMP
        lamp.shadow_soft_size = 0.2
        place("lamp", lamp, plan["lamp"], Vector((0, 0, -1)))
        return
    sun = bpy.data.lights.new("sun", "SUN")
    for name, value in SUN.items():
        setattr(sun, name, value)
    way = Vector(max(windows, key=lambda w: w["width"] * w["height"])["way"])
    beside = Vector((-way.y, way.x, 0)) * SUN_BESIDE
    place("sun", sun, (0, 0, 0), way + beside - Vector((0, 0, SUN_FALLS)))


def prepare(width: int, samples: int) -> None:
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    settings = bpy.context.preferences.addons["cycles"].preferences
    settings.compute_device_type = "METAL"
    settings.get_devices()
    for device in settings.devices:
        device.use = device.type == "METAL"
    cycles = scene.cycles
    cycles.device, cycles.samples = "GPU", samples
    cycles.use_adaptive_sampling = cycles.use_denoising = True
    cycles.max_bounces, cycles.diffuse_bounces = 10, 6
    cycles.sample_clamp_indirect = 8
    scene.render.resolution_x = width
    scene.render.resolution_y = round(width / SHAPE)
    scene.view_settings.view_transform = "AgX"
    scene.view_settings.look = "AgX - Medium High Contrast"
    scene.view_settings.exposure = EXPOSURE


def main(folder: Path, pictures: Path, width: int, samples: int) -> None:
    plan = json.loads((folder / "scene.json").read_text())
    for room in plan["files"]:
        bpy.ops.wm.read_factory_settings(use_empty=True)
        bpy.ops.import_scene.gltf(filepath=room["file"])
        for obj in [o for o in bpy.data.objects if o.type == "MESH"]:
            grain(obj)
        for material in bpy.data.materials:
            Paint(material, math.radians(plan["angle"]))
        light(plan)
        prepare(width, samples)
        scene = bpy.context.scene
        for view in plan["views"]:
            eye, at = Vector(view["eye"]), Vector(view["at"])
            camera = bpy.data.cameras.new("camera")
            camera.sensor_fit, camera.clip_start = "HORIZONTAL", 0.05
            camera.angle = math.radians(view["lens"])
            scene.camera = place("camera", camera, eye, at - eye)
            if view["open"]:
                # Straight down has no side that is up, so the picture turns with the walls.
                turn = -math.radians(plan["angle"])
                scene.camera.rotation_euler = (0, 0, turn)
            for obj in bpy.data.objects:
                if obj.type == "MESH" and material_look(obj) == "ceiling":
                    obj.hide_render = view["open"]
            target = pictures / f"{view['name']}{room['suffix']}.png"
            scene.render.filepath = str(target)
            bpy.ops.render.render(write_still=True)
            print(f"picture {target}", flush=True)


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]))
