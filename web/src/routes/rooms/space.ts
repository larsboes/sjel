import { changesOf, hit, problems, rotate, type Piece, type Plan, type Point, type Segment } from './plan.js';

/** What stands upright, from `low` to `high` in metres of the scan. */
export type Upright = Segment & { low: number; high: number };
export type Space = {
	floor: number;
	/** The outlines of the floor as scanned. An older scan has none. */
	ground: Point[][];
	walls: Upright[];
	doors: Upright[];
	windows: Upright[];
	openings: Upright[];
	/** How far above the floor a piece of the scan hangs, by its ID. Without an entry it stands on the floor. */
	low: Record<string, number>;
	/** The front of a piece as a step along its width and depth, by its ID. Without an entry, `frontOf` guesses it. */
	fronts: Record<string, Point>;
};

/** A scan has no ceiling surface. Use the lowest wall top only when the walls agree. */
export function ceilingHeight({ walls, floor }: Space): number | null {
	if (walls.length < 3 || !walls.every((w) => Math.abs(w.low - floor) <= 0.1)) return null;
	const tops = walls.map((w) => w.high - floor);
	const lowest = Math.min(...tops);
	return lowest > 0 && Math.max(...tops) - lowest <= 0.1 ? lowest : null;
}

/** Centimetres above the piece. An item tried in place of a hanging piece stands on the floor. */
export function headroom(piece: Piece, space: Space, ceiling: number | null): number | null {
	if (ceiling === null || !(piece.h > 0) || piece.away) return null;
	const bottom = piece.added ? 0 : (space.low[piece.id] ?? 0);
	return Math.round((ceiling - bottom - piece.h) * 100) || 0;
}

export function heightWarning(cm: number | null): string {
	if (cm === null || cm > 5) return '';
	if (cm < 0) return 'About ' + Math.abs(cm) + ' cm too tall for the scanned walls';
	return 'Within 5 cm of the estimated ceiling. Measure before moving.';
}

/** What is wrong with each piece in the room, in the plan and in its height. */
export function troublesOf(pieces: Piece[], plan: Plan, space: Space): { id: string; label: string; found: string[] }[] {
	const ceiling = ceilingHeight(space);
	return pieces
		.filter((p) => !p.away)
		.map((p) => ({ id: p.id, label: p.label, found: [...problems(p, plan, pieces), heightWarning(headroom(p, space, ceiling))].filter(Boolean) }))
		.filter((t) => t.found.length);
}

/** The pieces that differ from the scan. The scan can already have furniture that touches, so only these are worth a warning. */
export function changedIn(pieces: Piece[], scan: Piece[]): Set<string> {
	const { moved, added } = changesOf(pieces, scan);
	return new Set([...moved, ...added].map((p) => p.id));
}

/** The splat of a room. `start` is where one of its photos was taken, with the turns in radians. */
export type Photoreal = { source: string; start: (Point & { z: number; yaw: number; pitch: number }) | null };

/** A hole in a wall: metres along the wall from its first end, and the heights. */
export type Hole = { from: number; to: number; low: number; high: number };

/** A door can stand a little in front of its wall. */
const APART = 0.2;
const RIM = 0.01;

const along = (s: Segment) => {
	const length = Math.hypot(s.x2 - s.x1, s.y2 - s.y1);
	return { length, x: (s.x2 - s.x1) / length, y: (s.y2 - s.y1) / length };
};

/** The doors, windows and openings of this wall. A hole never touches the edge, because the shape would fall apart. */
export function holesOf(wall: Upright, others: Upright[]): Hole[] {
	const w = along(wall);
	return others.flatMap((o) => {
		const ends = [{ x: o.x1, y: o.y1 }, { x: o.x2, y: o.y2 }].map((p) => {
			const [dx, dy] = [p.x - wall.x1, p.y - wall.y1];
			return { on: dx * w.x + dy * w.y, off: Math.abs(dy * w.x - dx * w.y) };
		});
		if (ends.some((e) => e.off > APART)) return [];
		const [a, b] = ends.map((e) => e.on) as [number, number];
		const hole = {
			from: Math.max(RIM, Math.min(a, b)),
			to: Math.min(w.length - RIM, Math.max(a, b)),
			low: Math.max(wall.low + RIM, o.low),
			high: Math.min(wall.high - RIM, o.high)
		};
		return hole.to - hole.from > RIM && hole.high - hole.low > RIM ? [hole] : [];
	});
}

/** The way out of the home at this wall, or null for a wall between two rooms. */
export function outward(wall: Segment, walls: Segment[]): Point | null {
	const w = along(wall);
	const middle = { x: (wall.x1 + wall.x2) / 2, y: (wall.y1 + wall.y2) / 2 };
	const others = walls.filter((o) => o !== wall);
	// A wall that is scanned from both sides is two walls close to each other, so the ray starts at this one.
	const isFree = (way: Point) => others.every((o) => hit(middle, way, o) === null);
	return [{ x: -w.y, y: w.x }, { x: w.y, y: -w.x }].find(isFree) ?? null;
}

/** How far from furniture and walls somebody stands. */
const ELBOW = 0.45;
/** Every 20 cm inside, where somebody can stand. */
export function freePlaces(walls: Segment[], pieces: Piece[]): Point[] {
	const ends = walls.flatMap((s) => [{ x: s.x1, y: s.y1 }, { x: s.x2, y: s.y2 }]);
	const [xs, ys] = [ends.map((p) => p.x), ends.map((p) => p.y)];
	const free = (at: Point) =>
		// Inside a home, a wall stands in each direction.
		[[1, 0], [-1, 0], [0, 1], [0, -1]].every(([x, y]) => (nearest(at, { x: x!, y: y! }, walls) ?? 0) > ELBOW) &&
		pieces.every((p) => {
			const { x, y } = rotate({ x: at.x - p.x, y: at.y - p.y }, -p.turn);
			return Math.abs(x) > p.w / 2 + ELBOW || Math.abs(y) > p.d / 2 + ELBOW;
		});
	const places: Point[] = [];
	for (let x = Math.min(...xs); x <= Math.max(...xs); x += 0.2)
		for (let y = Math.min(...ys); y <= Math.max(...ys); y += 0.2) if (free({ x, y })) places.push({ x, y });
	return places;
}
export const middleOf = (pieces: Piece[]): Point => ({ x: mean(pieces.map((p) => p.x)), y: mean(pieces.map((p) => p.y)) });
/** The place inside with the widest view of the furniture, and the way to look. Null when nothing is free. */
export function standing(walls: Segment[], pieces: Piece[]): (Point & { way: Point }) | null {
	if (!pieces.length) return null;
	const middle = middleOf(pieces);
	let best: (Point & { way: Point }) | null = null;
	let farthest = 0;
	for (const { x, y } of freePlaces(walls, pieces)) {
		const far = Math.hypot(middle.x - x, middle.y - y);
		if (far <= farthest) continue;
		const way = { x: (middle.x - x) / far, y: (middle.y - y) / far };
		if ((nearest({ x, y }, way, walls) ?? 0) < far) continue;
		[best, farthest] = [{ x, y, way }, far];
	}
	return best;
}
const mean = (list: number[]) => list.reduce((a, b) => a + b, 0) / list.length;
export function nearest(from: Point, way: Point, walls: Segment[]): number | null {
	const found = walls.map((s) => hit(from, way, s)).filter((t): t is number => t !== null);
	return found.length ? Math.min(...found) : null;
}

/** The outline around the walls, for the floor. */
export function hull(walls: Segment[]): Point[] {
	const points = walls
		.flatMap((s) => [{ x: s.x1, y: s.y1 }, { x: s.x2, y: s.y2 }])
		.sort((a, b) => a.x - b.x || a.y - b.y);
	const half = (list: Point[]) => {
		const kept: Point[] = [];
		for (const p of list) {
			for (let n = kept.length; n > 1; n = kept.length) {
				const [a, b] = [kept[n - 2]!, kept[n - 1]!];
				if ((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) > 0) break;
				kept.pop();
			}
			kept.push(p);
		}
		return kept.slice(0, -1);
	};
	return [...half(points), ...half(points.reverse())];
}
