"""Read, write and move Gaussian splats and point clouds in PLY files.

Splat fields follow the 3D Gaussian Splatting PLY layout: log scales, opacity logits, quaternions
with w first, and `f_rest_*` ordered by colour channel. Both trainers use the same spherical
harmonics basis, `sh_basis`.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

import numpy as np

PLY_TYPES = {
    "char": "i1",
    "int8": "i1",
    "uchar": "u1",
    "uint8": "u1",
    "short": "<i2",
    "int16": "<i2",
    "ushort": "<u2",
    "uint16": "<u2",
    "int": "<i4",
    "int32": "<i4",
    "uint": "<u4",
    "uint32": "<u4",
    "float": "<f4",
    "float32": "<f4",
    "double": "<f8",
    "float64": "<f8",
}


class PlyError(ValueError):
    pass


def read_vertices(path: Path) -> np.ndarray:
    """Return the `vertex` element as a structured array. It must be the first element."""
    with path.open("rb") as f:
        if f.readline().strip() != b"ply":
            raise PlyError(f"{path.name} is not a PLY file")
        layout, count, fields, element = None, None, [], None
        for raw in iter(f.readline, b""):
            words = raw.decode("ascii", "replace").split()
            if not words or words[0] in ("comment", "obj_info"):
                continue
            if words[0] == "end_header":
                break
            if words[0] == "format":
                layout = words[1]
            elif words[0] == "element":
                element = words[1]
                if count is None:
                    if element != "vertex":
                        raise PlyError(f"{path.name}: the first element is not vertex")
                    count = int(words[2])
            elif words[0] == "property" and element == "vertex":
                if words[1] not in PLY_TYPES:
                    raise PlyError(f"{path.name}: unsupported property {words[1]}")
                fields.append((words[2], PLY_TYPES[words[1]]))
        else:
            raise PlyError(f"{path.name}: the header has no end")
        if count is None or not fields:
            raise PlyError(f"{path.name} has no vertices")
        dtype = np.dtype(fields)
        if layout == "binary_little_endian":
            data = np.fromfile(f, dtype=dtype, count=count)
        elif layout == "ascii":
            rows = [tuple(f.readline().split()[: len(fields)]) for _ in range(count)]
            data = np.array(
                [r for r in rows if len(r) == len(fields)],
                dtype=[(n, "f8") for n, _ in fields],
            ).astype(dtype)
        else:
            raise PlyError(f"{path.name}: unsupported format {layout}")
    if len(data) != count:
        raise PlyError(f"{path.name} is cut off: {len(data)} of {count} vertices")
    return data


def write_vertices(path: Path, data: np.ndarray) -> None:
    names = {"<f4": "float", "|u1": "uchar"}
    header = ["ply", "format binary_little_endian 1.0", f"element vertex {len(data)}"]
    header += [f"property {names[data.dtype[n].str]} {n}" for n in data.dtype.names]
    with path.open("wb") as f:
        f.write(("\n".join([*header, "end_header"]) + "\n").encode())
        data.tofile(f)


def read_points(path: Path) -> tuple[np.ndarray, np.ndarray]:
    """Return finite xyz (float64) and rgb (uint8). Points without a colour are grey."""
    data = read_vertices(path)
    if not {"x", "y", "z"} <= set(data.dtype.names):
        raise PlyError(f"{path.name} has no x, y, z")
    xyz = np.stack([data[c] for c in "xyz"], axis=1).astype(np.float64)
    rgb = np.full((len(data), 3), 128, np.uint8)
    if {"red", "green", "blue"} <= set(data.dtype.names):
        colour = np.stack([data[c] for c in ("red", "green", "blue")], axis=1)
        if colour.dtype.kind == "f":
            colour = colour * 255
        rgb = np.clip(colour, 0, 255).astype(np.uint8)
    good = np.isfinite(xyz).all(axis=1)
    return xyz[good], rgb[good]


def write_points(path: Path, xyz: np.ndarray, rgb: np.ndarray) -> None:
    fields = [(c, "<f4") for c in "xyz"] + [(c, "u1") for c in ("red", "green", "blue")]
    data = np.zeros(len(xyz), dtype=fields)
    for i, name in enumerate("xyz"):
        data[name] = xyz[:, i]
    for i, name in enumerate(("red", "green", "blue")):
        data[name] = rgb[:, i]
    write_vertices(path, data)


@dataclass
class Splats:
    xyz: np.ndarray  # (n, 3)
    log_scale: np.ndarray  # (n, 3)
    quat: np.ndarray  # (n, 4), w first
    opacity: np.ndarray  # (n,), logit
    sh: np.ndarray  # (n, (degree + 1)^2, 3), DC first

    def __len__(self) -> int:
        return len(self.xyz)

    @property
    def alpha(self) -> np.ndarray:
        return 1 / (1 + np.exp(-self.opacity))


def read_splats(path: Path) -> Splats:
    """Read splats and drop any with a value that is not finite or a zero quaternion."""
    data = read_vertices(path)
    names = data.dtype.names

    def columns(*wanted: str) -> np.ndarray:
        if missing := [n for n in wanted if n not in names]:
            raise PlyError(f"{path.name} is not a splat file: no {missing[0]}")
        return np.stack([data[n] for n in wanted], axis=1).astype(np.float64)

    rest = sum(n.startswith("f_rest_") for n in names)
    if rest not in (0, 9, 24, 45):
        raise PlyError(f"{path.name} has {rest} f_rest values")
    sh = columns("f_dc_0", "f_dc_1", "f_dc_2")[:, None, :]
    if rest:
        higher = columns(*(f"f_rest_{i}" for i in range(rest)))
        sh = np.concatenate(
            [sh, higher.reshape(len(data), 3, rest // 3).transpose(0, 2, 1)], axis=1
        )
    splats = Splats(
        columns("x", "y", "z"),
        columns("scale_0", "scale_1", "scale_2"),
        columns("rot_0", "rot_1", "rot_2", "rot_3"),
        columns("opacity")[:, 0],
        sh,
    )
    norm = np.linalg.norm(splats.quat, axis=1)
    good = (norm > 1e-9) & np.isfinite(norm) & np.isfinite(splats.opacity)
    for values in (splats.xyz, splats.log_scale, sh.reshape(len(data), -1)):
        good &= np.isfinite(values).all(axis=1)
    return Splats(
        splats.xyz[good],
        splats.log_scale[good],
        splats.quat[good] / norm[good, None],
        splats.opacity[good],
        sh[good],
    )


def write_splats(path: Path, splats: Splats) -> None:
    n, bases = len(splats), splats.sh.shape[1]
    rest = splats.sh[:, 1:].transpose(0, 2, 1).reshape(n, 3 * (bases - 1))
    names = [
        *("x", "y", "z", "nx", "ny", "nz", "f_dc_0", "f_dc_1", "f_dc_2"),
        *(f"f_rest_{i}" for i in range(rest.shape[1])),
        *(
            "opacity",
            "scale_0",
            "scale_1",
            "scale_2",
            "rot_0",
            "rot_1",
            "rot_2",
            "rot_3",
        ),
    ]
    table = np.concatenate(
        [
            splats.xyz,
            np.zeros((n, 3)),
            splats.sh[:, 0],
            rest,
            splats.opacity[:, None],
            splats.log_scale,
            splats.quat,
        ],
        axis=1,
    ).astype("<f4")
    write_vertices(path, table.view([(name, "<f4") for name in names]).reshape(n))


# --- moving splats ----------------------------------------------------------


def sh_basis(directions: np.ndarray, degree: int) -> np.ndarray:
    """Evaluate the 3D Gaussian Splatting basis at unit directions (camera to splat)."""
    x, y, z = np.asarray(directions, dtype=np.float64).T
    columns = [np.full_like(x, 0.28209479177387814)]
    if degree >= 1:
        columns += [c * 0.4886025119029199 for c in (-y, z, -x)]
    if degree >= 2:
        columns += [
            1.0925484305920792 * x * y,
            -1.0925484305920792 * y * z,
            0.31539156525252005 * (2 * z * z - x * x - y * y),
            -1.0925484305920792 * x * z,
            0.5462742152960396 * (x * x - y * y),
        ]
    if degree >= 3:
        columns += [
            -0.5900435899266435 * y * (3 * x * x - y * y),
            2.890611442640554 * x * y * z,
            -0.4570457994644658 * y * (4 * z * z - x * x - y * y),
            0.3731763325901154 * z * (2 * z * z - 3 * x * x - 3 * y * y),
            -0.4570457994644658 * x * (4 * z * z - x * x - y * y),
            1.445305721320277 * z * (x * x - y * y),
            -0.5900435899266435 * x * (x * x - 3 * y * y),
        ]
    return np.stack(columns, axis=1)


def rotate_sh(sh: np.ndarray, rotation: np.ndarray) -> np.ndarray:
    """Rotate coefficients so that the colour seen along `rotation @ d` equals the old one along `d`.

    A rotation maps each band onto itself, so one small exact linear solve per band is enough.
    """
    degree = round(np.sqrt(sh.shape[1])) - 1
    directions = np.random.default_rng(0).normal(size=(64, 3))
    directions /= np.linalg.norm(directions, axis=1, keepdims=True)
    before = sh_basis(directions, degree)
    after = sh_basis(directions @ rotation.T, degree)
    result = sh.copy()
    for band in range(1, degree + 1):
        part = slice(band * band, (band + 1) ** 2)
        matrix = np.linalg.lstsq(after[:, part], before[:, part], rcond=None)[0]
        result[:, part] = np.einsum("ij,njc->nic", matrix, sh[:, part])
    return result


def quat_from_matrix(m: np.ndarray) -> np.ndarray:
    """Unit quaternion, w first, from a rotation matrix."""
    k = np.array(
        [
            [m[0, 0] + m[1, 1] + m[2, 2], 0, 0, 0],
            [m[2, 1] - m[1, 2], m[0, 0] - m[1, 1] - m[2, 2], 0, 0],
            [m[0, 2] - m[2, 0], m[0, 1] + m[1, 0], m[1, 1] - m[0, 0] - m[2, 2], 0],
            [
                m[1, 0] - m[0, 1],
                m[0, 2] + m[2, 0],
                m[1, 2] + m[2, 1],
                m[2, 2] - m[0, 0] - m[1, 1],
            ],
        ]
    )
    q = np.linalg.eigh(k, UPLO="L")[1][:, -1]
    return q if q[0] >= 0 else -q


def matrices_from_quats(q: np.ndarray) -> np.ndarray:
    w, x, y, z = q.T
    rows = [
        [1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y)],
        [2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x)],
        [2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y)],
    ]
    return np.stack([np.stack(r, axis=1) for r in rows], axis=1)


def split_similarity(matrix: np.ndarray) -> tuple[float, np.ndarray, np.ndarray]:
    """Return scale, rotation and translation of a 4x4 matrix without shear or mirroring."""
    linear = matrix[:3, :3]
    determinant = np.linalg.det(linear)
    if not np.isfinite(matrix).all() or determinant <= 0:
        raise ValueError("the transform mirrors, collapses or is not finite")
    scale = float(np.cbrt(determinant))
    rotation = linear / scale
    if np.abs(rotation @ rotation.T - np.eye(3)).max() > 1e-3:
        raise ValueError("the transform has shear or uneven scale")
    if np.abs(matrix[3] - [0, 0, 0, 1]).max() > 1e-6:
        raise ValueError(
            "the last row of the transform is not 0 0 0 1; is it row-major?"
        )
    return scale, rotation, matrix[:3, 3]


def transform_splats(splats: Splats, matrix: np.ndarray) -> Splats:
    """Move splats by a similarity: positions, log scales, quaternions and spherical harmonics."""
    scale, rotation, translation = split_similarity(matrix)
    w, x, y, z = quat_from_matrix(rotation)
    left = np.array([[w, -x, -y, -z], [x, w, -z, y], [y, z, w, -x], [z, -y, x, w]])
    return Splats(
        splats.xyz @ (scale * rotation).T + translation,
        splats.log_scale + np.log(scale),
        splats.quat @ left.T,
        splats.opacity.copy(),
        rotate_sh(splats.sh, rotation),
    )
