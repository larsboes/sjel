import type { Piece, Plan, Point, Segment } from '../../../routes/rooms/plan.js';
import type { Space, Upright } from '../../../routes/rooms/space.js';
import { RequestError } from '../body.js';
import { anything, exactly, filled, list, number, object, optional, ShapeError, type Shape } from '../shape.js';

/** One upload has the measured furniture and the walls of one scan. */
export const MAX_SCAN_BYTES = 16 * 1024 * 1024;
/** No home is larger. A value beyond it is a broken file. */
const FARTHEST = 500;

const metres: Shape<number> = (value, path) => {
	const n = number(value, path);
	if (Math.abs(n) > FARTHEST) throw new ShapeError(`${path} is not a length in a home.`);
	return n;
};
const sizes: Shape<number[]> = (value, path) => {
	const found = list(metres)(value, path);
	if (found.length !== 3 || found.some((n) => n < 0)) throw new ShapeError(`${path} is not three sizes.`);
	return found;
};
/** Four columns of four numbers, one after the other, as RoomPlan writes them. */
const matrix: Shape<number[]> = (value, path) => {
	const found = list(metres)(value, path);
	if (found.length !== 16) throw new ShapeError(`${path} is not a matrix of 16 numbers.`);
	if (Math.hypot(found[0]!, found[2]!) < 0.5) throw new ShapeError(`${path} is not upright.`);
	return found;
};
const surface = object({ dimensions: sizes, transform: matrix });
const corner: Shape<number[]> = (value, path) => {
	const found = list(metres)(value, path);
	if (found.length !== 3) throw new ShapeError(`${path} is not a place.`);
	return found;
};
const ground = object({ transform: matrix, polygonCorners: optional(list(corner), []) });
const placed = object({ identifier: filled, dimensions: sizes, transform: matrix });
const room = {
	walls: optional(list(surface), []),
	doors: optional(list(surface), []),
	windows: optional(list(surface), []),
	openings: optional(list(surface), []),
	floors: optional(list(ground), []),
	objects: optional(list(placed), [])
};
const upload = object({
	schema_version: exactly(1),
	flat: filled,
	stamp: filled,
	/** The file `objects.json` as the iPhone writes it. */
	objects: object({
		units: exactly('meters'),
		objects: list(
			object({
				id: filled,
				category: filled,
				dimensions_m: sizes,
				source_id: optional(filled, ''),
				confidence: optional(anything, null)
			})
		)
	}),
	/** The file `room.json` or `structure.json` as RoomPlan encodes it. */
	plan: object({ ...room, rooms: optional(list(object(room)), []) })
});
export type Upload = ReturnType<typeof upload>;

function unique(values: string[], name: string): void {
	if (new Set(values).size !== values.length) throw new ShapeError(`${name} has the same value twice.`);
}

export function parseScan(value: unknown): Upload {
	try {
		const scan = upload(value, '');
		if (scan.flat.length > 100 || /[/\\\p{Cc}]/u.test(scan.flat) || scan.flat !== scan.flat.trim() || /^\.+$/.test(scan.flat))
			throw new ShapeError('flat is not the name of a folder.');
		if (!/^\d{4}-\d{2}-\d{2}(_\d{4})?$/.test(scan.stamp))
			throw new ShapeError('stamp is not a time such as 2026-01-31_1830.');
		unique(scan.objects.objects.map((o) => o.id), 'objects.objects.id');
		unique(scan.objects.objects.map((o) => o.source_id).filter(Boolean), 'objects.objects.source_id');
		unique(surfaces(scan).objects.map((o) => o.identifier), 'plan.objects.identifier');
		if (!surfaces(scan).walls.length) throw new ShapeError('plan.walls is empty.');
		return scan;
	} catch (error) {
		if (error instanceof ShapeError) throw new RequestError(422, `${error.message} Nothing was stored.`);
		throw error;
	}
}

/** A scan of several rooms can have its surfaces in each room and none at the top, as the Mac reads it. */
function surfaces({ plan }: Upload) {
	const pick = <K extends keyof typeof room>(name: K): Upload['plan'][K] =>
		plan[name].length ? plan[name] : (plan.rooms.flatMap((r) => r[name] as never[]) as Upload['plan'][K]);
	return { walls: pick('walls'), doors: pick('doors'), windows: pick('windows'), openings: pick('openings'), floors: pick('floors'), objects: pick('objects') };
}

/** Only the plan from above: x goes right and z goes down. */
function segment({ dimensions, transform: t }: { dimensions: number[]; transform: number[] }): Segment {
	const length = Math.hypot(t[0]!, t[2]!);
	const [dx, dz] = [((t[0]! / length) * dimensions[0]!) / 2, ((t[2]! / length) * dimensions[0]!) / 2];
	return { x1: t[12]! - dx, y1: t[14]! - dz, x2: t[12]! + dx, y2: t[14]! + dz };
}

/** A corner in the coordinates of its surface, seen from above. */
const onPlan = (t: number[], [x, y, z]: number[]): Point => ({
	x: t[0]! * x! + t[4]! * y! + t[8]! * z! + t[12]!,
	y: t[2]! * x! + t[6]! * y! + t[10]! * z! + t[14]!
});

/** `LivingRoom-Sofa0` and `sofa` both read as a word. */
export function labelOf(category: string): string {
	const words = category.replace(/[_-]+/g, ' ').replace(/([a-z])([A-Z])/g, '$1 $2').trim().toLowerCase();
	return words.charAt(0).toUpperCase() + words.slice(1);
}

export function planOf(scan: Upload): Plan {
	const all = surfaces(scan);
	const places = new Map(all.objects.map((o) => [o.identifier, o]));
	const pieces: Piece[] = [];
	const unplaced: Plan['unplaced'] = [];
	for (const o of scan.objects.objects) {
		const [w, h, d] = o.dimensions_m as [number, number, number];
		const place = places.get(o.source_id);
		const known = { id: o.id, label: labelOf(o.category), w, d, h, item: '' };
		if (!place || !w || !d) {
			unplaced.push(known);
			continue;
		}
		const t = place.transform;
		pieces.push({
			...known,
			x: t[12]!,
			y: t[14]!,
			turn: (Math.atan2(t[2]!, t[0]!) * 180) / Math.PI,
			away: false,
			added: false
		});
	}
	const flat = (list: Upload['plan']['walls']) => list.filter((s) => s.dimensions[0]! > 0).map(segment);
	return {
		walls: flat(all.walls),
		doors: flat(all.doors),
		windows: flat(all.windows),
		openings: flat(all.openings),
		pieces,
		unplaced
	};
}

/** Lower than this above the floor, furniture stands on it. The scan is not exact to the centimetre. */
const STANDS = 0.1;

/** The heights that the plan leaves out. Heights are metres of the scan, and `low` is metres above the floor. */
export function spaceOf(scan: Upload): Space {
	const all = surfaces(scan);
	const upright = (list: Upload['plan']['walls']): Upright[] =>
		list
			.filter((s) => s.dimensions[0]! > 0 && s.dimensions[1]! > 0)
			.map((s) => ({ ...segment(s), low: s.transform[13]! - s.dimensions[1]! / 2, high: s.transform[13]! + s.dimensions[1]! / 2 }));
	const walls = upright(all.walls);
	const floor = walls.length ? Math.min(...walls.map((w) => w.low)) : 0;
	const places = new Map(all.objects.map((o) => [o.identifier, o]));
	const low: Space['low'] = {};
	for (const o of scan.objects.objects) {
		const place = places.get(o.source_id);
		if (!place) continue;
		const above = place.transform[13]! - o.dimensions_m[1]! / 2 - floor;
		if (above > STANDS) low[o.id] = above;
	}
	const ground = all.floors.filter((f) => f.polygonCorners.length >= 3).map((f) => f.polygonCorners.map((c) => onPlan(f.transform, c)));
	return { floor, ground, walls, doors: upright(all.doors), windows: upright(all.windows), openings: upright(all.openings), low, fronts: {} };
}
