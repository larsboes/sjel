/** The geometry of the planner, in metres from above. `turn` is in degrees, clockwise. */
export type Point = { x: number; y: number };
export type Segment = { x1: number; y1: number; x2: number; y2: number };
export type Size = { w: number; d: number; h: number };
export type Piece = Point &
	Size & {
		id: string;
		label: string;
		/** The item of the records that this tries out. */
		item: string;
		turn: number;
		/** Taken out of this layout. Only furniture of the scan can be away. */
		away: boolean;
		added: boolean;
	};
export type Plan = {
	walls: Segment[];
	doors: Segment[];
	windows: Segment[];
	openings: Segment[];
	pieces: Piece[];
	/** Measured, but the scan does not say where. */
	unplaced: (Size & { id: string; label: string; item: string })[];
};

const rad = (degrees: number) => (degrees * Math.PI) / 180;
export const rotate = (p: Point, degrees: number): Point => {
	const [c, s] = [Math.cos(rad(degrees)), Math.sin(rad(degrees))];
	return { x: p.x * c - p.y * s, y: p.x * s + p.y * c };
};
/** Between -180 and 180. */
export const normal = (degrees: number) => {
	const turned = (((degrees % 360) + 540) % 360) - 180;
	return Math.round(turned * 100) / 100;
};

export type Box = Point & { w: number; d: number; turn: number };
export function corners(p: Box, inset = 0): Point[] {
	const [w, d] = [Math.max(0, p.w / 2 - inset), Math.max(0, p.d / 2 - inset)];
	return [[-w, -d], [w, -d], [w, d], [-w, d]].map(([x, y]) => {
		const r = rotate({ x: x!, y: y! }, p.turn);
		return { x: p.x + r.x, y: p.y + r.y };
	});
}
const edges = (points: Point[]): Segment[] =>
	points.map((a, i) => {
		const b = points[(i + 1) % points.length]!;
		return { x1: a.x, y1: a.y, x2: b.x, y2: b.y };
	});

/** The angle of the longest wall, so that the plan can stand straight on the screen. */
export function mainAngle(walls: Segment[]): number {
	const length = (s: Segment) => Math.hypot(s.x2 - s.x1, s.y2 - s.y1);
	const longest = walls.reduce((a, b) => (length(b) > length(a) ? b : a));
	const angle = (Math.atan2(longest.y2 - longest.y1, longest.x2 - longest.x1) * 180) / Math.PI;
	return angle - Math.round(angle / 90) * 90;
}

/** How far a ray goes until it meets the segment, or null. */
export function hit(from: Point, way: Point, s: Segment): number | null {
	const [ex, ey] = [s.x2 - s.x1, s.y2 - s.y1];
	const cross = way.x * ey - way.y * ex;
	if (Math.abs(cross) < 1e-9) return null;
	const [px, py] = [s.x1 - from.x, s.y1 - from.y];
	const t = (px * ey - py * ex) / cross;
	const u = (px * way.y - py * way.x) / cross;
	return t >= 0 && u >= -1e-9 && u <= 1 + 1e-9 ? t : null;
}

export type Gap = { from: Point; to: Point; way: Point; metres: number };
const SIDES: [Point, 'w' | 'd'][] = [
	[{ x: 1, y: 0 }, 'w'],
	[{ x: -1, y: 0 }, 'w'],
	[{ x: 0, y: 1 }, 'd'],
	[{ x: 0, y: -1 }, 'd']
];

/** From the middle of each side to the next wall or piece. A piece that reaches through it has a negative gap. */
export function gaps(piece: Piece, walls: Segment[], others: Piece[]): Gap[] {
	const obstacles = [...walls, ...others.filter((o) => !o.away && o.id !== piece.id).flatMap((o) => edges(corners(o)))];
	return SIDES.flatMap(([side, size]) => {
		const way = rotate(side, piece.turn);
		const half = piece[size] / 2;
		const reach = obstacles.map((s) => hit(piece, way, s)).filter((t): t is number => t !== null);
		if (!reach.length) return [];
		const next = Math.min(...reach);
		const at = (t: number): Point => ({ x: piece.x + way.x * t, y: piece.y + way.y * t });
		return [{ from: at(half), to: at(next), way, metres: next - half }];
	});
}

const NEAR_TABLE = 1.3;
/**
 * Where the front of a scanned piece is, as a step along its own width (x) and depth (y). The scan does not say it.
 * A chair looks at its table. Anything else has its back to the nearest wall.
 */
export function frontOf(piece: Piece, kind: string, walls: Segment[], tables: Piece[]): Point {
	if (kind === 'chair') {
		const table = tables
			.map((t) => ({ t, far: Math.hypot(t.x - piece.x, t.y - piece.y) }))
			.filter(({ far }) => far > 0.05 && far < NEAR_TABLE)
			.sort((a, b) => a.far - b.far)[0]?.t;
		if (table) {
			const way = rotate({ x: table.x - piece.x, y: table.y - piece.y }, -piece.turn);
			return Math.abs(way.x) > Math.abs(way.y) ? { x: Math.sign(way.x), y: 0 } : { x: 0, y: Math.sign(way.y) };
		}
	}
	const square = Math.min(piece.w, piece.d) / Math.max(piece.w, piece.d) > 0.8;
	const sides = SIDES.map(([side]) => side).filter((side) =>
		kind === 'bed' ? (piece.w > piece.d ? side.x : side.y) : (square && (kind === 'chair' || kind === 'sofa')) || side.y
	);
	let front: Point = { x: 0, y: 1 };
	let least = Infinity;
	for (const { way, metres } of gaps(piece, walls, [])) {
		const back = sides.find((side) => {
			const w = rotate(side, piece.turn);
			return w.x * way.x + w.y * way.y > 0.99;
		});
		if (!back || metres >= least) continue;
		least = metres;
		front = { x: 0 - back.x, y: 0 - back.y };
	}
	return front;
}

const SNAP = 0.1;
const SNAP_TURN = 7;

/** Pulls a dragged piece to a wall or a neighbour that is close: first its angle, then one gap on each axis. */
export function snap(piece: Piece, walls: Segment[], others: Piece[]): Piece {
	let next = { ...piece };
	const close = gaps(next, walls, []).filter((g) => Math.abs(g.metres) < SNAP * 2);
	if (close.length) {
		const nearest = close.reduce((a, b) => (Math.abs(b.metres) < Math.abs(a.metres) ? b : a));
		const wall = walls.find((s) => {
			const t = hit(next, nearest.way, s);
			const reach = Math.hypot(nearest.to.x - next.x, nearest.to.y - next.y);
			return t !== null && Math.abs(t - reach) < 1e-6;
		});
		if (wall) {
			const angle = (Math.atan2(wall.y2 - wall.y1, wall.x2 - wall.x1) * 180) / Math.PI;
			const off = angle - next.turn - Math.round((angle - next.turn) / 90) * 90;
			if (Math.abs(off) < SNAP_TURN) next.turn = normal(next.turn + off);
		}
	}
	for (const axis of [0, 2]) {
		const way = rotate(SIDES[axis]![0], next.turn);
		const pair = gaps(next, walls, others).filter((g) => Math.abs(g.way.x * way.x + g.way.y * way.y) > 0.99);
		const best = pair.filter((g) => Math.abs(g.metres) < SNAP).sort((a, b) => Math.abs(a.metres) - Math.abs(b.metres))[0];
		if (best) next = { ...next, x: next.x + best.way.x * best.metres, y: next.y + best.way.y * best.metres };
	}
	return next;
}

/** Two boxes overlap when no side of either one separates them. */
function overlap(a: Point[], b: Point[]): boolean {
	return [a, b].every((shape) =>
		[0, 1].every((i) => {
			const [p, q] = [shape[i]!, shape[i + 1]!];
			const axis = { x: q.y - p.y, y: p.x - q.x };
			const range = (points: Point[]) => points.map((c) => c.x * axis.x + c.y * axis.y);
			const [ra, rb] = [range(a), range(b)];
			return Math.min(...ra) < Math.max(...rb) && Math.min(...rb) < Math.max(...ra);
		})
	);
}
const crosses = (s: Segment, t: Segment): boolean => {
	const [dx, dy] = [s.x2 - s.x1, s.y2 - s.y1];
	const reach = hit({ x: s.x1, y: s.y1 }, { x: dx, y: dy }, t);
	return reach !== null && reach <= 1;
};

/** Touching is fine. This much is an overlap. */
const SLACK = 0.03;
/** A door needs its own width, and at least this much, as in the native planner. */
const DOOR = 0.9;

/** The furniture that stands in this box. */
export function inTheWay(box: Box, others: Piece[]): Piece[] {
	const own = corners(box, SLACK);
	const reach = Math.hypot(box.w, box.d) / 2;
	// Most furniture is far away, so the exact check is for the rest.
	return others.filter((o) => !o.away && Math.hypot(o.x - box.x, o.y - box.y) < reach + Math.hypot(o.w, o.d) / 2 && overlap(own, corners(o, SLACK)));
}
export function throughWall(box: Box, walls: Segment[]): boolean {
	const own = edges(corners(box, SLACK));
	return walls.some((wall) => own.some((edge) => crosses(edge, wall)));
}
export function atDoor(box: Box, doors: Segment[]): boolean {
	const own = corners(box, SLACK);
	return doors.some((door) => {
		const width = Math.hypot(door.x2 - door.x1, door.y2 - door.y1);
		const zone = {
			x: (door.x1 + door.x2) / 2,
			y: (door.y1 + door.y2) / 2,
			w: width,
			d: 2 * Math.max(width, DOOR),
			turn: (Math.atan2(door.y2 - door.y1, door.x2 - door.x1) * 180) / Math.PI
		};
		return overlap(own, corners(zone));
	});
}

export function problems(piece: Piece, plan: Pick<Plan, 'walls' | 'doors'>, others: Piece[]): string[] {
	if (piece.away) return [];
	const found = inTheWay(piece, others.filter((o) => o.id !== piece.id)).map((o) => `Overlaps ${o.label}`);
	if (throughWall(piece, plan.walls)) found.push('Goes through a wall');
	if (atDoor(piece, plan.doors)) found.push('Is in the way of a door');
	return found;
}

/** The place closest to the middle of the home where the piece fits. The middle itself when it fits nowhere. */
export function freePlace(piece: Piece, plan: Pick<Plan, 'walls' | 'doors'>, others: Piece[]): Piece {
	const angle = mainAngle(plan.walls);
	const ends = plan.walls.flatMap((s) => [{ x: s.x1, y: s.y1 }, { x: s.x2, y: s.y2 }]).map((p) => rotate(p, -angle));
	const range = (list: number[]) => [Math.min(...list), Math.max(...list)] as const;
	const [[left, right], [top, bottom]] = [range(ends.map((p) => p.x)), range(ends.map((p) => p.y))];
	const middle = { x: (left + right) / 2, y: (top + bottom) / 2 };
	const start = { ...piece, turn: normal(angle), ...rotate(middle, angle) };
	const spots: (Point & { far: number })[] = [];
	const step = Math.max(0.25, (right - left) / 60, (bottom - top) / 60);
	for (let x = left; x <= right; x += step)
		for (let y = top; y <= bottom; y += step) spots.push({ x, y, far: Math.hypot(x - middle.x, y - middle.y) });
	for (const { x, y } of spots.sort((a, b) => a.far - b.far)) {
		const there = { ...start, ...rotate({ x, y }, angle) };
		// Outside an L-shaped home a side has no wall to meet.
		if (gaps(there, plan.walls, []).length === 4 && !problems(there, plan, others).length) return there;
	}
	return start;
}

const directions = ['right', 'below', 'left', 'above'];
/** Centre-line measurements along the four sides, in the order shown on the plan. */
function clearances(piece: Piece, plan: Pick<Plan, 'walls'>, others: Piece[]) {
	const angle = mainAngle(plan.walls);
	return gaps(piece, plan.walls, others)
		.map((g) => {
			const way = rotate(g.way, -angle);
			const quarter = Math.round(Math.atan2(way.y, way.x) / (Math.PI / 2));
			return { quarter: (quarter + 4) % 4, metres: g.metres };
		})
		.sort((a, b) => a.quarter - b.quarter);
}

export function gapWords(piece: Piece, plan: Pick<Plan, 'walls'>, others: Piece[]): string[] {
	return clearances(piece, plan, others)
		.filter((g) => g.metres >= 0)
		.map((g) => `${g.metres.toFixed(2)} m ${directions[g.quarter]}`);
}

/** Both pieces occupy the same spot in turn. Neither is an obstacle to the other. */
export function compareGaps(current: Piece, option: Piece, plan: Pick<Plan, 'walls'>, others: Piece[]) {
	const bySide = (p: Piece) => new Map(clearances(p, plan, others).map((g) => [g.quarter, Math.round(g.metres * 100)]));
	const before = bySide(current);
	const after = bySide(option);
	return directions.map((side, i) => ({ side, before: before.get(i), after: after.get(i) }));
}

/** What a layout stores: only what differs from the scan. */
export function changesOf(pieces: Piece[], scan: Piece[]) {
	const start = new Map(scan.map((p) => [p.id, p]));
	return {
		moved: pieces
			.filter((p) => {
				const old = start.get(p.id);
				return old && (old.x !== p.x || old.y !== p.y || old.turn !== p.turn || old.away !== p.away);
			})
			.map(({ id, x, y, turn, away }) => ({ id, x, y, turn, away })),
		added: pieces
			.filter((p) => p.added)
			.map(({ id, x, y, turn, label, item, w, d, h }) => ({ id, x, y, turn, label, item, w, d, h }))
	};
}
