/** Where a piece can stand with its back to a wall. */
import { atDoor, gaps, inTheWay, normal, throughWall, type Box, type Piece, type Point } from './plan.js';
import { holesOf, outward, type Space, type Upright } from './space.js';

/** The space to walk in front of a piece, in metres. The planner names the same width. */
export const WALK = 0.75;
const STEP = 0.05;
/** Somebody pushes at most this many things aside for a wish. */
const MOVES = 2;
/** Nobody moves these for a wish. The words are those of RoomPlan. */
const FIXED = /toilet|sink|bathtub|stove|oven|dishwasher|refrigerator|washer|dryer|fireplace|stairs/i;
const NEAR = 1.5;
const MOST = 5;

export type WallPlace = Point & {
	turn: number;
	/** Metres from the front to the next thing. */
	front: number;
	/** The closest furniture, as a name for the place. */
	near: string;
	/** The furniture that has to move first. Empty when the place is free. */
	blockers: string[];
};
type Spot = { on: number; box: Box; blockers: Piece[] };

/** The free places along the walls, the widest view first. When there is none, the places with the least to move. */
export function wallPlaces(piece: Piece, space: Space, pieces: Piece[]): WallPlace[] {
	const others = pieces.filter((p) => p.id !== piece.id && !p.away);
	const all = space.walls.flatMap((wall) => sidesOf(wall, space.walls).flatMap((way) => runsOf(spotsOf(piece, wall, way, space, others)).map((run) => placeOf(piece, run, lengthOf(wall), space, others))));
	const least = Math.min(...all.map((p) => p.blockers.length));
	const best = all.filter((p) => p.blockers.length === least).sort((a, b) => b.front - a.front);
	if (!least) return best.slice(0, MOST);
	// One answer for the same things to move.
	return [...new Map(best.toReversed().map((p) => [p.blockers.toSorted().join(), p])).values()].toReversed().slice(0, MOST);
}

const lengthOf = (w: Upright) => Math.hypot(w.x2 - w.x1, w.y2 - w.y1);

/** The ways from a wall into the home. A wall between two rooms has both. */
function sidesOf(wall: Upright, walls: Upright[]): Point[] {
	const length = lengthOf(wall);
	const way = { x: -(wall.y2 - wall.y1) / length, y: (wall.x2 - wall.x1) / length };
	const out = outward(wall, walls);
	return [way, { x: -way.x, y: -way.y }].filter((side) => !out || side.x * out.x + side.y * out.y < 0);
}

/** Every place along one side of a wall where only other furniture can be in the way. */
function spotsOf(piece: Piece, wall: Upright, way: Point, space: Space, others: Piece[]): Spot[] {
	const length = lengthOf(wall);
	const along = { x: (wall.x2 - wall.x1) / length, y: (wall.y2 - wall.y1) / length };
	// The front of a piece that is tried out is at +y of its own.
	const turn = normal((Math.atan2(-way.x, way.y) * 180) / Math.PI);
	const at = (on: number, off: number, d: number): Box => ({ x: wall.x1 + along.x * on + way.x * off, y: wall.y1 + along.y * on + way.y * off, w: piece.w, d, turn });
	const covered = [
		...holesOf(wall, space.openings),
		// Something low may stand below a window.
		...holesOf(wall, space.windows).filter((hole) => piece.h > hole.low - space.floor)
	];
	const passages = [...space.doors, ...space.openings];
	const last = length - piece.w / 2;
	const spots: Spot[] = [];
	for (let n = 0; ; n++) {
		const on = Math.min(piece.w / 2 + n * STEP, last);
		if (on < piece.w / 2 - 1e-9) break;
		const box = at(on, piece.d / 2, piece.d);
		const walk = at(on, piece.d + WALK / 2, WALK);
		const fixed =
			covered.some((hole) => hole.from < on + piece.w / 2 - STEP && hole.to > on - piece.w / 2 + STEP) ||
			throughWall(box, space.walls) ||
			throughWall(walk, space.walls) ||
			atDoor(box, passages) ||
			// Beside an L-shaped home, a side has no wall to meet.
			gaps({ ...piece, ...box }, space.walls, []).length < 4;
		if (!fixed) {
			const blockers = [...new Set([...inTheWay(box, others), ...inTheWay(walk, others)])];
			if (blockers.length <= MOVES && !blockers.some((b) => FIXED.test(b.label) || space.low[b.id])) spots.push({ on, box, blockers });
		}
		if (on >= last) break;
	}
	return spots;
}

/** Neighbouring spots with the same furniture in the way are one place. */
function runsOf(spots: Spot[]): Spot[][] {
	const runs: Spot[][] = [];
	const key = (s: Spot) => s.blockers.map((b) => b.id).sort().join();
	for (const spot of spots) {
		const before = runs.at(-1)?.at(-1);
		if (before && spot.on - before.on < STEP * 1.5 && key(before) === key(spot)) runs.at(-1)!.push(spot);
		else runs.push([spot]);
	}
	return runs;
}

/** In a corner when the run reaches one, because that leaves the most wall. Otherwise in its middle. */
function placeOf(piece: Piece, run: Spot[], length: number, space: Space, others: Piece[]): WallPlace {
	const [first, last] = [run[0]!, run.at(-1)!];
	const corner = [first, last].find((s, i) => Math.abs(s.on - (i ? length - piece.w / 2 : piece.w / 2)) < 1e-6);
	const { box, blockers } = corner ?? run[Math.floor(run.length / 2)]!;
	const { x, y, turn } = box;
	const there = { ...piece, x, y, turn };
	const gone = new Set(blockers);
	const left = others.filter((o) => !gone.has(o));
	const [dx, dy] = [-Math.sin((turn * Math.PI) / 180), Math.cos((turn * Math.PI) / 180)];
	const front = gaps(there, space.walls, left).find((g) => g.way.x * dx + g.way.y * dy > 0.99)?.metres ?? 0;
	const near = left
		.map((o) => ({ label: o.label, far: Math.hypot(o.x - x, o.y - y) - (Math.max(o.w, o.d) + piece.w) / 2 }))
		.filter((o) => o.far < NEAR)
		.sort((a, b) => a.far - b.far)[0];
	return { x, y, turn, front, near: near?.label ?? '', blockers: blockers.map((b) => b.label) };
}
