"""Place a photo reconstruction without scale in the coordinates of a RoomPlan scan.

COLMAP gives points and cameras in any orientation and size. The scan gives walls and a floor in metres, y up.
"""

from __future__ import annotations

from dataclasses import dataclass

import numpy as np

CELL_M = 0.1
GRID = 128
YAW_STEP_DEG = 3
SCALE_STEP = 1.04
MAX_POINTS = 20_000
TRIAL_POINTS = 3_000
TRIALS = 24
POLISH_STARTS = 40
# Positions closer than this are the same answer before the polish.
SAME_PLACE_M = 0.6
# A handheld phone is this high above the floor. Without this limit, a small copy of the flat fits into one room.
EYE_HEIGHT_M = (0.9, 2.0)


@dataclass
class Plane:
    """A rectangle: the axes are its width, its height and its normal."""

    centre: np.ndarray
    axes: np.ndarray  # columns
    half: np.ndarray  # half width, half height


@dataclass
class Fit:
    matrix: np.ndarray  # reconstruction to room, a similarity
    near: float  # share of the points within 10 cm of a wall or the floor
    median_m: float  # median distance of those points
    inside: float  # share of the cameras inside the floor plan
    walls: int  # walls with enough points beside them
    runner_up: float  # score of the best different position, relative to this one


def planes_of(scan: dict, kinds: tuple[str, ...] = ("walls", "floors")) -> list[Plane]:
    result = []
    for kind in kinds:
        for item in scan.get(kind) or []:
            m = np.array(item["transform"], dtype=np.float64).reshape(4, 4).T
            size = np.array(item["dimensions"][:2], dtype=np.float64)
            result.append(Plane(m[:3, 3], m[:3, :3], size / 2))
    return result


def furniture(scan: dict) -> list[Plane]:
    """Return the faces of the scanned furniture. It can have moved, so it ranks positions but never moves them."""
    result = []
    for item in scan.get("objects") or []:
        m = np.array(item["transform"], dtype=np.float64).reshape(4, 4).T
        half = np.array(item["dimensions"], dtype=np.float64) / 2
        for axis in range(3):
            order = [(axis + 1) % 3, (axis + 2) % 3, axis]
            for side in (-1, 1):
                centre = m[:3, 3] + m[:3, axis] * half[axis] * side
                result.append(Plane(centre, m[:3, :3][:, order], half[order[:2]]))
    return result


def floor_outline(scan: dict) -> list[np.ndarray]:
    """Return each floor as a polygon of (x, z)."""
    result = []
    for item in scan.get("floors") or []:
        m = np.array(item["transform"], dtype=np.float64).reshape(4, 4).T
        w, h = np.array(item["dimensions"][:2]) / 2
        corners = item.get("polygonCorners") or [
            [-w, -h, 0],
            [w, -h, 0],
            [w, h, 0],
            [-w, h, 0],
        ]
        result.append((np.array(corners) @ m[:3, :3].T + m[:3, 3])[:, [0, 2]])
    return result


def inside(xz: np.ndarray, outlines: list[np.ndarray]) -> np.ndarray:
    result = np.zeros(len(xz), bool)
    x, z = xz.T
    for outline in outlines:
        hit = np.zeros(len(xz), bool)
        for (x1, z1), (x2, z2) in zip(outline, np.roll(outline, -1, 0), strict=True):
            crosses = (z1 > z) != (z2 > z)
            if z1 != z2:
                hit ^= crosses & (x < (x2 - x1) * (z - z1) / (z2 - z1) + x1)
        result |= hit
    return result


def up_direction(cameras: np.ndarray) -> np.ndarray:
    """Return up from upright photos: it is perpendicular to the horizontal axis of every camera."""
    right, up = cameras[:, :3, 0], cameras[:, :3, 1]
    keep = np.ones(len(right), bool)
    for _ in range(5):
        axis = np.linalg.svd(right[keep], full_matrices=False)[2][2]
        roll = np.abs(right @ axis)
        keep = roll <= max(np.median(roll) * 2.5, 0.02)
    return axis if (up @ axis).mean() > 0 else -axis


def turn_to_y(up: np.ndarray) -> np.ndarray:
    side = np.cross([0, 0, 1] if abs(up[2]) < 0.9 else [1, 0, 0], up)
    side /= np.linalg.norm(side)
    return np.stack([side, up, np.cross(side, up)])


def yaw_matrix(degrees: float) -> np.ndarray:
    c, s = np.cos(np.radians(degrees)), np.sin(np.radians(degrees))
    return np.array([[c, 0, s], [0, 1, 0], [-s, 0, c]])


def histogram(xz: np.ndarray) -> np.ndarray:
    edges = (np.arange(GRID + 1) - GRID / 2) * CELL_M
    return np.histogram2d(xz[:, 0], xz[:, 1], [edges, edges])[0]


def blur(image: np.ndarray, sigma: float) -> np.ndarray:
    f = np.fft.fftfreq(GRID)
    g = np.exp(-2 * (np.pi * f * sigma) ** 2)
    return np.fft.ifft2(np.fft.fft2(image) * g[:, None] * g).real


def candidates(
    xyz: np.ndarray, cameras: np.ndarray, scan: dict
) -> list[tuple[float, float, float, np.ndarray]]:
    """Search heading, size and floor position. Return (score, yaw, scale, shift), best first.

    A position is good when the points lie on walls, the walls have points, and the cameras stand inside.
    """
    outlines = floor_outline(scan)
    corners = np.concatenate(outlines)
    middle = (corners.min(0) + corners.max(0)) / 2
    walls = []
    for p in planes_of(scan, ("walls",)):
        steps = np.linspace(-1, 1, max(2, int(p.half[0] * 2 / CELL_M * 2)))
        walls.append((p.centre + np.outer(steps * p.half[0], p.axes[:, 0]))[:, [0, 2]])
    wall_cells = (histogram(np.concatenate(walls) - middle) > 0).astype(float)
    centres = (np.arange(GRID) - GRID / 2 + 0.5) * CELL_M
    grid = np.stack(np.meshgrid(centres, centres, indexing="ij"), -1).reshape(-1, 2)
    room = inside(grid + middle, outlines).reshape(GRID, GRID).astype(float)
    near = np.minimum(blur(wall_cells, 1) * 2.5, 1)
    fnear, froom = np.fft.fft2(near), np.fft.fft2(room)
    fwall = np.fft.fft2(wall_cells / wall_cells.sum())

    eye = cameras[:, [0, 2]].mean(0)
    size = np.linalg.norm(np.ptp(cameras[:, [0, 2]], axis=0))
    largest = np.linalg.norm(np.ptp(corners, axis=0)) * 1.1 / size
    height = np.median(cameras[:, 1]) - np.percentile(xyz[:, 1], 2)
    if height <= 0:
        raise ValueError("the photos show no floor below the cameras")
    smallest, largest = EYE_HEIGHT_M[0] / height, min(largest, EYE_HEIGHT_M[1] / height)
    steps = max(1, int(np.log(largest / smallest) / np.log(SCALE_STEP)) + 1)
    found = []
    for scale in largest / SCALE_STEP ** np.arange(steps):
        for yaw in np.arange(0, 360, YAW_STEP_DEG):
            turn = yaw_matrix(yaw) * scale
            p = ((xyz - [eye[0], 0, eye[1]]) @ turn.T)[:, [0, 2]]
            c = ((cameras - [eye[0], 0, eye[1]]) @ turn.T)[:, [0, 2]]
            cells = np.minimum(histogram(p), 8)
            fc = np.conj(np.fft.fft2(cells / max(cells.sum(), 1)))
            fcover = np.conj(
                np.fft.fft2(np.minimum(blur((cells > 1) * 1.0, 1) * 2.5, 1))
            )
            fe = np.conj(np.fft.fft2(histogram(c) / len(c)))
            on, covered, stands = np.fft.ifft2(
                np.stack([fnear * fc, fwall * fcover, froom * fe])
            ).real
            score = on * covered * np.clip(stands, 0, 1) ** 4
            i, j = np.unravel_index(score.argmax(), score.shape)
            shift = np.array([(i + GRID // 2) % GRID, (j + GRID // 2) % GRID])
            shift = (
                (shift - GRID // 2) * CELL_M
                + middle
                - (eye @ turn[[0, 2]][:, [0, 2]].T)
            )
            found.append((float(score[i, j]), float(yaw), float(scale), shift))
    found.sort(key=lambda f: -f[0])
    return found


def nearest(xyz: np.ndarray, planes: list[Plane]) -> tuple[np.ndarray, ...]:
    """Return for each point its distance to the nearest rectangle, that rectangle, and the signed distance."""
    best = np.full(len(xyz), np.inf)
    index, signed = np.zeros(len(xyz), int), np.zeros(len(xyz))
    for i, p in enumerate(planes):
        local = (xyz - p.centre) @ p.axes
        over = np.maximum(np.abs(local[:, :2]) - p.half, 0)
        distance = np.sqrt((over**2).sum(1) + local[:, 2] ** 2)
        better = distance < best
        best[better], index[better] = distance[better], i
        signed[better] = local[better, 2]
    return best, index, signed


def refine(
    xyz: np.ndarray, matrix: np.ndarray, planes: list[Plane], start_m: float = 0.5
) -> np.ndarray:
    """Fit all seven degrees of freedom to the walls and the floor, with a shrinking reach."""
    normals = np.stack([p.axes[:, 2] for p in planes])
    for reach in np.geomspace(start_m, 0.06, 30):
        p = xyz @ matrix[:3, :3].T + matrix[:3, 3]
        distance, index, signed = nearest(p, planes)
        use = distance < reach
        if use.sum() < 50:
            break
        weight = 1 - (distance[use] / reach) ** 2
        q, n = p[use], normals[index[use]]
        middle = q.mean(0)
        a = np.concatenate(
            [np.cross(q - middle, n), n, ((q - middle) * n).sum(1)[:, None]], axis=1
        )
        step = np.linalg.lstsq(a * weight[:, None], -signed[use] * weight, rcond=1e-6)[
            0
        ]
        w = step[:3]
        angle = np.linalg.norm(w)
        k = np.array([[0, -w[2], w[1]], [w[2], 0, -w[0]], [-w[1], w[0], 0]])
        turn = np.eye(3)
        if angle > 1e-12:
            k /= angle
            turn += np.sin(angle) * k + (1 - np.cos(angle)) * k @ k
        change = np.eye(4)
        change[:3, :3] = turn * (1 + step[6])
        change[:3, 3] = middle + step[3:6] - change[:3, :3] @ middle
        matrix = change @ matrix
    return matrix


def measure(
    xyz: np.ndarray, eyes: np.ndarray, matrix: np.ndarray, scan: dict
) -> tuple[float, float, float, int]:
    planes = planes_of(scan)
    p = xyz @ matrix[:3, :3].T + matrix[:3, 3]
    distance, index, _ = nearest(p, planes)
    close = distance < 0.1
    e = eyes @ matrix[:3, :3].T + matrix[:3, 3]
    counts = np.bincount(index[close], minlength=len(planes))[: len(scan["walls"])]
    return (
        float(close.mean()),
        float(np.median(distance[close])) if close.any() else 1.0,
        float(inside(e[:, [0, 2]], floor_outline(scan)).mean()),
        int((counts >= 20).sum()),
    )


def surface_score(
    xyz: np.ndarray, matrix: np.ndarray, planes: list[Plane], extra: list[Plane]
) -> float:
    """Reward points close to walls and floor, and half as much those close to furniture."""
    p = xyz @ matrix[:3, :3].T + matrix[:3, 3]
    wall, thing = (
        np.exp(-((nearest(p, s)[0] / 0.05) ** 2)) if s else np.zeros(len(p))
        for s in (planes, extra)
    )
    return float(np.maximum(wall, thing / 2).mean())


def polish(
    xyz: np.ndarray,
    eyes: np.ndarray,
    matrix: np.ndarray,
    planes: list[Plane],
    extra: list[Plane],
) -> np.ndarray:
    """Refine again from small offsets, because one start can stop beside the best position."""
    rng = np.random.default_rng(0)
    middle = (eyes @ matrix[:3, :3].T + matrix[:3, 3]).mean(0)
    best, best_score = matrix, surface_score(xyz, matrix, planes, extra)
    for _ in range(POLISH_STARTS):
        change = np.eye(4)
        change[:3, :3] = yaw_matrix(rng.uniform(-6, 6)) * np.exp(rng.uniform(-0.1, 0.1))
        change[:3, 3] = middle + rng.uniform(-0.3, 0.3, 3) - change[:3, :3] @ middle
        trial = refine(xyz, change @ matrix, planes, start_m=0.3)
        score = surface_score(xyz, trial, planes, extra)
        if score > best_score:
            best, best_score = trial, score
    return best


def register(xyz: np.ndarray, cameras: np.ndarray, scan: dict) -> Fit:
    """Return the similarity that puts the points on the walls and floor of the scan.

    `cameras` are camera-to-world matrices with x right, y up, z back, from upright photos.
    """
    xyz = np.random.default_rng(0).permutation(xyz)[:MAX_POINTS]
    level = turn_to_y(up_direction(cameras))
    points, eyes = xyz @ level.T, cameras[:, :3, 3]
    few = xyz[:TRIAL_POINTS]
    level_eyes = eyes @ level.T
    planes = planes_of(scan)
    surfaces = planes + furniture(scan)
    floor = float(np.mean([p.centre[1] for p in planes_of(scan, ("floors",))]))
    fits: list[tuple[float, np.ndarray]] = []
    tried: list[tuple[float, float, np.ndarray]] = []
    options = candidates(points, level_eyes, scan)
    middle_scale = float(np.median([o[2] for o in options]))
    for _, yaw, scale, shift in options:
        if any(
            abs((yaw - y + 180) % 360 - 180) < 10
            and abs(np.log(scale / s)) < 0.1
            and np.linalg.norm(shift - t) < 0.4
            for y, s, t in tried
        ):
            continue
        if len(tried) == TRIALS:
            break
        tried.append((yaw, scale, shift))
        matrix = np.eye(4)
        matrix[:3, :3] = yaw_matrix(yaw) @ level * scale
        height = floor - np.percentile(points[:, 1], 2) * scale
        matrix[:3, 3] = [shift[0], height, shift[1]]
        matrix = refine(few, matrix, planes)
        p, e = (v @ matrix[:3, :3].T + matrix[:3, 3] for v in (few, eyes))
        if not EYE_HEIGHT_M[0] <= np.median(e[:, 1]) - floor <= EYE_HEIGHT_M[1]:
            continue
        _, _, stands, walls = measure(few, eyes, matrix, scan)
        # A smaller copy has smaller distances, so measure them in units of its own size.
        reach = 0.1 * np.cbrt(np.linalg.det(matrix[:3, :3])) / middle_scale
        on = np.exp(-((nearest(p, surfaces)[0] / reach) ** 2)).mean()
        fits.append((float(on * stands**2 * walls), matrix))
    if not fits:
        raise ValueError("no position in the scan fits the photos")
    fits.sort(key=lambda f: -f[0])
    score, matrix = fits[0]
    other = 0.0
    for s, m in fits[1:]:
        gap = eyes @ (m - matrix)[:3, :3].T + (m - matrix)[:3, 3]
        if np.linalg.norm(gap, axis=1).mean() > SAME_PLACE_M:
            other = s / score if score else 1.0
            break
    matrix = polish(few, eyes, matrix, planes, furniture(scan))
    matrix = refine(xyz, matrix, planes, start_m=0.15)
    return Fit(matrix, *measure(xyz, eyes, matrix, scan), runner_up=float(other))
