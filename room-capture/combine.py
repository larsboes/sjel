"""Align two metric RoomPlan captures of the same space. Keep the primary scan as the model."""

import numpy as np
import registration as reg


def layout(plan):
    walls = reg.planes_of(plan, ("walls",))
    floors = reg.planes_of(plan, ("floors",))
    if len(walls) < 4 or not floors or np.ptp([p.centre[1] for p in floors]) > 0.15:
        raise ValueError(
            "Use scans of the same level with a floor and at least four walls."
        )
    centre = np.mean([p.centre for p in floors], axis=0)
    # Average headings modulo 90 degrees. RoomPlan can split one wall into several segments.
    axis = sum(w.half[0] * complex(w.axes[0, 0], -w.axes[2, 0]) ** 4 for w in walls)
    heading = np.degrees(np.angle(axis)) / 4
    samples = np.vstack(
        [
            w.centre
            + np.linspace(-w.half[0], w.half[0], max(3, round(25 * w.half[0])))[:, None]
            * w.axes[:, 0]
            for w in walls
        ]
    )
    return walls, centre, heading, samples


def alignment(primary, secondary):
    """Fit only yaw and horizontal translation. Floors set height. Never stretch a room."""
    walls, centre, angle, check = layout(primary)
    other, origin, start, points = layout(secondary)
    normal = np.array([p.axes[:, 2] for p in walls])
    trials = []
    for quarter in range(4):
        yaw = angle - start + 90 * quarter
        offset = centre - reg.yaw_matrix(yaw) @ origin
        # Robust point-to-plane ICP. Downweight doorways, short returns and trimmed ends.
        for radius in (0.32, 0.2, 0.16, 0.12, 0.12, 0.12):
            rotated = points @ reg.yaw_matrix(yaw).T
            dist, idx, signed = reg.nearest(rotated + offset, walls)
            nx, _, nz = normal[idx].T
            jac = np.column_stack([nx, nz, nx * rotated[:, 2] - nz * rotated[:, 0]])
            weight = 1 / np.hypot(1, dist / radius)
            dx, dz, turn = np.linalg.lstsq(
                jac * weight[:, None], -signed * weight, rcond=None
            )[0]
            offset += np.array([dx, 0, dz])
            yaw += np.degrees(turn)
        rot = reg.yaw_matrix(yaw)
        forward = reg.nearest(points @ rot.T + offset, walls)[0]
        reverse = reg.nearest((check - offset) @ rot, other)[0]
        error = np.concatenate([forward, reverse])
        matrix = np.eye(4)
        matrix[:3, :3] = rot
        matrix[:3, 3] = offset
        trials.append((float(np.minimum(error, 0.35).mean()), matrix, error))
    trials.sort(key=lambda t: t[0])
    score, matrix, err = trials[0]
    return matrix, dict(
        median_m=float(np.median(err)),
        max_m=float(np.max(err)),
        p90_m=float(np.quantile(err, 0.9)),
        within_10cm=float(np.mean(err <= 0.1)),
        margin_m=trials[1][0] - score,
    )


def check_walk(primary, walk, transform):
    """Check a relocalized partial outline against two axes of the old room."""
    walls, centre, _, _ = layout(primary)
    _, origin, _, samples = layout(walk)
    level = moved(origin, transform)[1] - centre[1]
    if abs(level) > 0.1 or transform[1, 1] < 0.999:
        raise ValueError("Floor mismatch")
    distances, index, _ = reg.nearest(moved(samples, transform), walls)
    support = np.bincount(index[distances <= 0.1], minlength=len(walls))
    axes = np.array([w.axes[[0, 2], 2] for w in walls])[support >= 8]
    if len(axes) < 2 or np.min(np.abs(axes @ axes.T)) > 0.4:
        raise ValueError("Need matching walls in two directions")
    if np.mean(distances <= 0.1) < 0.80 or np.quantile(distances, 0.9) >= 0.20:
        raise ValueError("Wall mismatch")
    return dict(
        method="worldmap",
        within_10cm=float(np.mean(distances <= 0.1)),
        p90_m=float(np.quantile(distances, 0.9)),
        max_m=float(np.max(distances)),
    )


def from_draft(draft):
    """The first scan format stored floor and wall rectangles in one list."""
    surfaces = draft["room"]["surfaces"]
    return {
        kind.lower() + "s": [
            dict(transform=s["transform"], dimensions=s["dimensions_m"])
            for s in surfaces
            if s["category"] == kind
        ]
        for kind in ("Wall", "Floor")
    }


def fixtures(model, listing, previous, measurements, matrix):
    """Keep the current furniture. Recover missing fixed fixtures beside their measured supports."""
    added = []
    items = model["objects"]
    by_id = {i["source_id"]: i for i in measurements if "source_id" in i}
    for obj in previous.get("objects", []):
        kind = next(iter(obj["category"]))
        support = {"stove": "oven", "sink": "storage"}.get(kind)
        details = by_id.get(obj["identifier"])
        if not support or not details:
            continue
        pose = matrix @ np.array(obj["transform"]).reshape(4, 4).T

        def nearby(category, radius, pose=pose):
            return [
                i
                for i in items
                if category in i["category"]
                and np.linalg.norm(np.array(i["transform"][12:15:2]) - pose[::2, 3])
                < radius
            ]

        if nearby(kind, 0.65) or any(
            i["identifier"] == obj["identifier"] for i in items
        ):
            continue
        below = [b for b in nearby(support, 0.35) if b["transform"][13] < pose[1, 3]]
        if len(below) != 1:
            continue
        base = below[0]
        top = base["transform"][13] + base["dimensions"][1] / 2
        y = top + (1 if kind == "stove" else -1) * obj["dimensions"][1] / 2
        if abs(pose[1, 3] - y) > 0.15:
            continue
        pose[1, 3] = y
        items.append(
            obj
            | {
                "parentIdentifier": base["identifier"],
                "transform": pose.T.ravel().tolist(),
            }
        )
        listing["objects"].append(
            details | {"id": f"{details['category']}-{obj['identifier']}"}
        )
        added.append(obj["identifier"])
    return added


def add_depth(old, xyz, rgb, limit):
    """Initialize one faint Gaussian in each newly observed 5 cm cell, up to the seed budget."""
    import splats as gs

    cells = np.floor(np.vstack((old.xyz, xyz)) / 0.05).astype(np.int64)
    _, first = np.unique(cells, axis=0, return_index=True)
    pick = first[first >= len(old)] - len(old)
    if len(pick) > limit:
        pick = np.random.default_rng(0).choice(pick, limit, replace=False)
    n = len(pick)
    sh = np.zeros((n, old.sh.shape[1], 3))
    sh[:, 0] = (rgb[pick] / 255.0 - 0.5) / 0.28209479177387814
    return gs.Splats(
        np.vstack((old.xyz, xyz[pick])),
        np.vstack((old.log_scale, np.full((n, 3), np.log(0.022)))),
        np.vstack((old.quat, np.tile([1, 0, 0, 0], (n, 1)))),
        np.concatenate((old.opacity, np.full(n, -2.2))),
        np.vstack((old.sh, sh)),
    )


def moved(points, matrix):
    return points @ matrix[:3, :3].T + matrix[:3, 3]


def camera_group(tracks, count):
    """Spectral cut on cameras that share COLMAP points. Refuse a split across many tracks."""
    from scipy.sparse import csr_matrix

    if count < 10 or count > 600 or not tracks:
        return None
    ids = np.array([i for track in tracks for i in track])
    if ids.min() < 0 or ids.max() >= count:
        raise ValueError("Invalid COLMAP track.")
    lengths = np.array(list(map(len, tracks)))
    observations = csr_matrix(
        (np.ones(len(ids)), (ids, np.repeat(np.arange(len(tracks)), lengths))),
        shape=(count, len(tracks)),
    )
    weights = (
        observations.multiply(1 / np.maximum(lengths - 1, 1)) @ observations.T
    ).toarray()
    np.fill_diagonal(weights, 0)
    degree = weights.sum(1)
    if np.min(degree) <= 0:
        return None
    norm = 1 / np.sqrt(degree)
    _, vec = np.linalg.eigh(np.eye(count) - weights * norm[:, None] * norm[None, :])
    order = np.argsort(vec[:, 1] * norm)
    links = weights[order][:, order]
    volume = np.cumsum(degree[order])
    internal = np.diag(links.cumsum(0).cumsum(1))
    candidates = np.arange(4, count - 5)
    scores = (volume - internal)[candidates] * (
        1 / volume[candidates] + 1 / (volume[-1] - volume[candidates])
    )
    if scores.min() > 0.05:
        return None
    mask = np.zeros(count, dtype=bool)
    mask[order[: candidates[scores.argmin()] + 1]] = True
    if mask.sum() > count / 2:
        mask = ~mask
    votes = np.asarray(observations[mask].sum(axis=0)).ravel()
    shared = (votes > 0) & (votes < lengths)
    if np.minimum(votes, lengths - votes).sum() > 0.01 * len(ids):
        return None
    return mask, votes > lengths / 2, shared


def refine_points(source, depth, centres, group=None):
    """Fit a photo cloud to metric depth. Reserve half the points for checking each correction."""
    from scipy.spatial import cKDTree

    tree = cKDTree(depth)
    train = np.random.default_rng(1).random(len(source)) < 0.5

    def distances(points):
        return tree.query(points, workers=1)

    def fit(points, scale):
        matrix = np.eye(4)
        for iteration in range(80):
            transformed = moved(points, matrix)
            dist, index = distances(transformed)
            keep = dist < max(0.10, 0.40 * 0.95**iteration)
            if np.sum(keep) < 50:
                break
            a, b = transformed[keep], depth[index[keep]]
            ca, cb = a.mean(axis=0), b.mean(axis=0)
            u, s, v = np.linalg.svd((a - ca).T @ (b - cb))
            sign = np.array([1.0, 1.0, np.sign(np.linalg.det(v.T @ u.T))])
            step = np.eye(4)
            step[:3, :3] = (v.T * sign) @ u.T
            if scale:
                spread = np.sum((a - ca) ** 2)
                if spread < 1e-6:
                    break
                step[:3, :3] *= s @ sign / spread
            step[:3, 3] = cb - step[:3, :3] @ ca
            matrix = step @ matrix
            if np.max(abs(step - np.eye(4))) < 1e-6:
                break
        return matrix

    def median(points):
        return float(np.median(distances(points)[0]))

    def bounded(matrix, centre):
        scale = np.cbrt(np.linalg.det(matrix[:3, :3]))
        return (
            0.8 < scale < 1.2
            and np.trace(matrix[:3, :3]) / scale > 2.93
            and np.linalg.norm(moved(centre, matrix) - centre) < 0.65
        )

    before = median(source[~train])
    global_fit = fit(source[train], True)
    if (
        not bounded(global_fit, source.mean(axis=0))
        or median(moved(source[~train], global_fit)) >= before
    ):
        global_fit = np.eye(4)
    output = moved(source, global_fit)
    local = None
    if group is not None and len(centres) > 1:
        cameras, region, shared = group
        labels = nearest_section(source, centres)
        # Use the section for a geometric estimate only. A camera and its observed
        # features must move together, even across a doorway.
        selected = np.bincount(labels[region]).argmax() if region.any() else -1
        mask = labels == selected
        test = region & ~train
        if test.sum() >= 150 and (mask & train).sum() >= 150:
            prior = median(output[test])
            extra = fit(output[mask & train], False)
            after = median(moved(output[test], extra))
            if after < min(0.10, prior * 0.7) and bounded(
                extra, output[region].mean(axis=0)
            ):
                output[region] = moved(output[region], extra)
                local = dict(
                    matrix=extra.tolist(),
                    before_m=prior,
                    after_m=after,
                    cameras=np.flatnonzero(cameras).tolist(),
                    points=np.flatnonzero(region).tolist(),
                    shared=np.flatnonzero(shared).tolist(),
                )
    if local:
        # Removing a displaced group can improve the pose of the remaining cameras as well.
        rest = ~region
        test = rest & ~train
        if test.sum() >= 150 and (rest & train).sum() >= 150:
            adjust = fit(output[rest & train], False)
            if (
                bounded(adjust, output[rest].mean(axis=0))
                and median(moved(output[test], adjust)) < median(output[test]) * 0.95
            ):
                global_fit = adjust @ global_fit
                output[rest] = moved(output[rest], adjust)
                local["matrix"] = (extra @ np.linalg.inv(adjust)).tolist()
    d = distances(output[~train])[0]
    return dict(
        matrix=global_fit.tolist(),
        scale=float(np.cbrt(np.linalg.det(global_fit[:3, :3]))),
        local=local,
        before_m=before,
        after_m=float(np.median(d)),
        within_10cm=float(np.mean(d <= 0.10)),
        checked=len(d),
    )


def nearest_section(points, centres):
    return np.argmin(
        [np.sum((points[:, ::2] - c[::2]) ** 2, axis=1) for c in centres], axis=0
    )


def corrections(count, fit, kind):
    matrix = np.array(fit["matrix"])
    remaining = np.ones(count, bool)
    if local := fit["local"]:
        remaining[local[kind]] = False
        yield ~remaining, np.array(local["matrix"]) @ matrix
    yield remaining, matrix
