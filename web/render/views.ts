/** Where the pictures of a room are taken from. */
import { corners, hit, rotate, type Piece, type Plan, type Point } from '../src/routes/rooms/plan.js';
import { freePlaces, hull, middleOf, nearest, type Space } from '../src/routes/rooms/space.js';

/** Heights are metres above the floor. `open` leaves out the ceiling. */
export type View = { name: string; eye: Point; eyeHeight: number; at: Point; atHeight: number; lens: number; open: boolean };

const EYES = 1.55;
/** Degrees across the picture. */
const WIDE = 68;
const ABOVE = 42;
/** Width divided by height. */
export const SHAPE = 1.5;
/** A piece looks best from so far away, and so many degrees beside its front. */
const FAR = 3;
const BESIDE = 28;
const NEAREST = 1.5;
const MOST_BESIDE = 60;
const OTHER_WAY = 100;
const CLOSE = 1.5;
/** Furniture below this height hides little. */
const LOW = 0.9;

const degrees = (a: Point, b: Point) => (Math.acos(Math.max(-1, Math.min(1, (a.x * b.x + a.y * b.y) / (Math.hypot(a.x, a.y) * Math.hypot(b.x, b.y))))) * 180) / Math.PI;
const inside = (name: string, eye: Point, at: Point, atHeight: number): View => ({ name, eye, eyeHeight: EYES, at, atHeight, lens: WIDE, open: false });

/** How much of the way to the piece is hidden by others, as their number. */
function hiding(eye: Point, piece: Piece, others: Piece[]): number {
	const way = { x: piece.x - eye.x, y: piece.y - eye.y };
	return others.filter((o) => {
		const c = corners(o);
		return c.some((p, i) => {
			const q = c[(i + 1) % c.length]!;
			const t = hit(eye, way, { x1: p.x, y1: p.y, x2: q.x, y2: q.y });
			return t !== null && t < 1;
		});
	}).length;
}

/** A free place on the side of `side` with a clear view of the piece, or null. */
function beside(piece: Piece, side: Point, places: Point[], plan: Plan, pieces: Piece[]): Point | null {
	const tall = pieces.filter((p) => p.id !== piece.id && p.h > LOW);
	const low = pieces.filter((p) => p.id !== piece.id && p.h <= LOW);
	let best: Point | null = null;
	let least = Infinity;
	for (const eye of places) {
		const way = { x: eye.x - piece.x, y: eye.y - piece.y };
		const far = Math.hypot(way.x, way.y);
		const turned = degrees(way, side);
		if (far < NEAREST || turned > MOST_BESIDE) continue;
		if (isWalled(eye, piece, far - Math.min(piece.w, piece.d) / 2, plan)) continue;
		if (hiding(eye, piece, tall)) continue;
		const cost = Math.abs(far - FAR) + Math.abs(turned - BESIDE) / 30 + hiding(eye, piece, low) * 0.7;
		if (cost < least) [best, least] = [eye, cost];
	}
	return best;
}

/** The free place that has the most furniture in its picture, when it looks at the middle. Among equal ones, the farthest. */
function wide(middle: Point, places: Point[], plan: Plan, pieces: Piece[], not?: Point): Point | null {
	let best: Point | null = null;
	let most = -Infinity;
	for (const eye of places) {
		const way = { x: middle.x - eye.x, y: middle.y - eye.y };
		const far = Math.hypot(way.x, way.y);
		if (far < NEAREST || (not && degrees(way, { x: middle.x - not.x, y: middle.y - not.y }) < OTHER_WAY)) continue;
		if (isWalled(eye, middle, far, plan)) continue;
		const ahead = pieces.map((p) => ({ p, far: Math.hypot(p.x - eye.x, p.y - eye.y), beside: degrees(way, { x: p.x - eye.x, y: p.y - eye.y }) })).filter((o) => o.beside < WIDE / 2);
		const seen = ahead.filter((o) => o.far > CLOSE && !isWalled(eye, o.p, o.far - Math.min(o.p.w, o.p.d) / 2, plan)).length;
		// A tall piece next to the camera fills the picture.
		const worth = seen - 2 * ahead.filter((o) => o.far <= CLOSE && o.p.h > LOW).length + far * 0.3;
		if (worth > most) [best, most] = [eye, worth];
	}
	return best;
}
function isWalled(eye: Point, to: Point, far: number, plan: Plan): boolean {
	const length = Math.hypot(to.x - eye.x, to.y - eye.y);
	const wall = nearest(eye, { x: (to.x - eye.x) / length, y: (to.y - eye.y) / length }, plan.walls);
	return wall !== null && wall < far;
}

/** From above, straight to the walls and with all of them in the picture. */
function above(space: Space, angle: number): View {
	const ends = hull(space.walls).map((p) => rotate(p, -angle));
	const [xs, ys] = [ends.map((p) => p.x), ends.map((p) => p.y)];
	const [left, right, back, front] = [Math.min(...xs), Math.max(...xs), Math.min(...ys), Math.max(...ys)];
	const middle = rotate({ x: (left + right) / 2, y: (back + front) / 2 }, angle);
	const top = Math.max(...space.walls.map((w) => w.high)) - space.floor;
	const reach = Math.max(right - left, (front - back) * SHAPE) * 0.54;
	return { name: 'above', eye: middle, eyeHeight: top + reach / Math.tan((ABOVE * Math.PI) / 360), at: middle, atHeight: 0, lens: ABOVE, open: true };
}

/**
 * The largest changed piece from its front and from behind, the room from its widest place and from the other side, and from above.
 * `front` tells which way a piece looks, as a step along its width and depth.
 */
export function viewsOf(plan: Plan, space: Space, pieces: Piece[], changed: Piece[], front: (piece: Piece) => Point, angle: number): View[] {
	const here = pieces.filter((p) => !p.away);
	const views: View[] = [];
	const places = freePlaces(plan.walls, here);
	const main = changed.filter((p) => !p.away).sort((a, b) => b.w * b.d * b.h - a.w * a.d * a.h)[0];
	if (main) {
		const side = rotate(front(main), main.turn);
		for (const [name, way] of [['front', side], ['behind', { x: -side.x, y: -side.y }]] as const) {
			const eye = beside(main, way, places, plan, here);
			if (eye) views.push(inside(name, eye, main, Math.max(0.75, main.h * 0.6)));
		}
	}
	if (here.length) {
		const middle = middleOf(here);
		const first = wide(middle, places, plan, here);
		// From the other side too, so that no part of the room stays behind the camera in every picture.
		const second = first && wide(middle, places, plan, here, first);
		if (first) views.push(inside('room', first, middle, 0.95));
		if (second) views.push(inside('across', second, middle, 0.95));
	}
	return [...views, above(space, angle)];
}
