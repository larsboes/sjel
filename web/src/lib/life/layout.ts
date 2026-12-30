/** Where pins stand on the board. Units are the ones of JSON Canvas, 1 for a pixel at full size. */
export type Box = { x: number; y: number; width: number; height: number };
export type Placed = { id: string; area: string; box: Box };

export const WIDTH = 240;
const GAP = 16;
/** Inside the field of an area, and the room for its name. */
const PAD = 16;
const HEAD = 72;
/** Between two fields. */
const BETWEEN = 32;

const right = (b: Box) => b.x + b.width;
const bottom = (b: Box) => b.y + b.height;
const touch = (a: Box, b: Box) => a.x < right(b) && b.x < right(a) && a.y < bottom(b) && b.y < bottom(a);

/** The field of an area: everything in it and the room for its name. */
export function fieldOf(boxes: Box[]): Box {
	const x = Math.min(...boxes.map((b) => b.x)) - PAD;
	const y = Math.min(...boxes.map((b) => b.y)) - HEAD;
	return { x, y, width: Math.max(...boxes.map(right)) + PAD - x, height: Math.max(...boxes.map(bottom)) + PAD - y };
}
/** Pins without an area have no field on the board, but they stay together. */
export const fields = (pins: Placed[]) =>
	[...Map.groupBy(pins, (pin) => pin.area)].map(([area, members]) => ({ area, members, box: fieldOf(members.map((pin) => pin.box)) }));

/** The size of a new pin. A very long or wide picture is cut, so it does not fill the board. */
export const sizeFor = (ratio: number) => ({ width: WIDTH, height: Math.round(WIDTH * Math.min(1.6, Math.max(0.6, ratio))) });

/** All pins in two columns in their area, and the areas in two columns. The order on the board and the shapes stay. */
export function tidy(pins: Placed[]): Placed[] {
	const wide = 2 * WIDTH + GAP + 2 * PAD;
	const ends = [0, 0];
	const asRead = pins.toSorted((a, b) => a.box.y - b.box.y || a.box.x - b.box.x);
	return fields(asRead).flatMap(({ members }) => {
		const side = ends[0]! <= ends[1]! ? 0 : 1;
		const [x, y] = [side * (wide + BETWEEN) + PAD, ends[side]! + HEAD];
		const columns = [y, y];
		const moved = members.map((pin) => {
			const column = columns[0]! <= columns[1]! ? 0 : 1;
			const box = { x: x + column * (WIDTH + GAP), y: columns[column]!, width: WIDTH, height: Math.round((pin.box.height / pin.box.width) * WIDTH) };
			columns[column] = bottom(box) + GAP;
			return { ...pin, box };
		});
		ends[side] = Math.max(...columns) - GAP + PAD + BETWEEN;
		return moved;
	});
}

/** A free place for a new pin: below the shorter column of its area, or a new field below all others. */
export function placeFor(pins: Placed[], area: string, size: { width: number; height: number }): Box {
	const members = pins.filter((pin) => pin.area === area).map((pin) => pin.box);
	if (!members.length) {
		if (!pins.length) return { x: PAD, y: HEAD, ...size };
		const all = fields(pins).map(({ box }) => box);
		return { x: Math.min(...all.map((b) => b.x)) + PAD, y: Math.max(...all.map(bottom)) + BETWEEN + HEAD, ...size };
	}
	const [left, top] = [Math.min(...members.map((b) => b.x)), Math.min(...members.map((b) => b.y))];
	return [0, 1]
		.map((column) => {
			const x = left + column * (WIDTH + GAP);
			const above = members.filter((b) => b.x < x + size.width && right(b) > x);
			return { x, y: above.length ? Math.max(...above.map(bottom)) + GAP : top, ...size };
		})
		.reduce((a, b) => (b.y < a.y ? b : a));
}

/** The pins that must move down so that the field of `area` covers no other field. */
export function makeRoom(pins: Placed[], area: string): Placed[] {
	const all = fields(pins);
	const grown = all.find((field) => field.area === area);
	if (!grown) return [];
	const still = [grown.box];
	return all
		.filter((field) => field !== grown)
		.sort((a, b) => a.box.y - b.box.y)
		.flatMap(({ members, box }) => {
			let down = 0;
			const at = () => ({ ...box, y: box.y + down });
			for (let hit = still.find((b) => touch(b, at())); hit; hit = still.find((b) => touch(b, at()))) down = bottom(hit) + BETWEEN - box.y;
			still.push(at());
			return down ? members.map((pin) => ({ ...pin, box: { ...pin.box, y: pin.box.y + down } })) : [];
		});
}

/** The area under the middle of a pin that was moved. Outside every field it keeps its own. */
export function areaAt(pins: Placed[], moved: Placed): string {
	const middle = { x: moved.box.x + moved.box.width / 2, y: moved.box.y + moved.box.height / 2, width: 1, height: 1 };
	const under = fields(pins.filter((pin) => pin.id !== moved.id)).filter(({ box }) => touch(box, middle));
	return under.length && !under.some(({ area }) => area === moved.area) ? under[0]!.area || moved.area : moved.area;
}
