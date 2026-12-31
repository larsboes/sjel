/** Goals, projects and pins as open files. The board is a JSON Canvas (https://jsoncanvas.org), which Obsidian opens. */
import type { Database } from 'bun:sqlite';
import { readAllShared, type SharedRecord } from '../records/store.js';

type Box = { x: number; y: number; width: number; height: number };
type CanvasNode = Box & { id: string } & (
		| { type: 'file'; file: string }
		| { type: 'text'; text: string }
		| { type: 'link'; url: string }
		| { type: 'group'; label: string }
	);

const DEFAULT = { width: 320, height: 240 };
/** Around the pins of an area, and between pins without a place. */
const GAP = 40;

const textOf = (value: unknown) => (typeof value === 'string' ? value : '');
const numberOf = (value: unknown, other: number) => (typeof value === 'number' ? value : other);

function around(boxes: Box[]): Box {
	const x = Math.min(...boxes.map((b) => b.x)) - GAP;
	const y = Math.min(...boxes.map((b) => b.y)) - GAP;
	return {
		x,
		y,
		width: Math.max(...boxes.map((b) => b.x + b.width)) + GAP - x,
		height: Math.max(...boxes.map((b) => b.y + b.height)) + GAP - y
	};
}

/** Later nodes lie on top, so the groups come first. A pin without a place stands in a row below the others. */
export function toCanvas(pins: SharedRecord[]): { nodes: CanvasNode[]; edges: [] } {
	const sorted = pins.toSorted((a, b) => numberOf(a.fields.order, 0) - numberOf(b.fields.order, 0));
	const isPlaced = ({ fields }: SharedRecord) => typeof fields.x === 'number' && typeof fields.y === 'number';
	const size = ({ fields }: SharedRecord) => ({ width: numberOf(fields.width, DEFAULT.width), height: numberOf(fields.height, DEFAULT.height) });
	const boxes = new Map(sorted.filter(isPlaced).map((pin) => [pin.id, { x: pin.fields.x as number, y: pin.fields.y as number, ...size(pin) }]));
	const end = boxes.size ? around([...boxes.values()]) : { x: 0, y: 0, width: 0, height: 0 };
	const row = { x: end.x, y: end.y + end.height + GAP };
	for (const pin of sorted) {
		if (boxes.has(pin.id)) continue;
		boxes.set(pin.id, { ...row, ...size(pin) });
		row.x += size(pin).width + GAP;
	}

	const areas = Map.groupBy(sorted.filter((pin) => isPlaced(pin) && textOf(pin.fields.area)), (pin) => textOf(pin.fields.area));
	const groups = [...areas].map(([area, members]): CanvasNode => ({ id: `area-${area}`, type: 'group', label: area, ...around(members.map((pin) => boxes.get(pin.id)!)) }));
	const nodes = sorted.map((pin): CanvasNode => {
		const { picture, line, url, why } = pin.fields;
		const place = { id: pin.id, ...boxes.get(pin.id)! };
		if (textOf(picture)) return { ...place, type: 'file', file: `pictures/${picture}.jpg` };
		if (textOf(url)) return { ...place, type: 'link', url: textOf(url) };
		return { ...place, type: 'text', text: [textOf(line) || pin.name, textOf(why)].filter(Boolean).join('\n\n') };
	});
	return { nodes: [...groups, ...nodes], edges: [] };
}

/** `steps` are the tasks of the goals. The pictures come one by one from their own address. */
export function exportLife(db: Database) {
	const goals = readAllShared(db, 'goals');
	const pins = readAllShared(db, 'pins');
	const steps = readAllShared(db, 'tasks').filter(({ fields }) => textOf(fields.goal));
	const projects = readAllShared(db, 'projects');
	const pictures = [...new Set(pins.map(({ fields }) => textOf(fields.picture)).filter(Boolean))].sort();
	return { schema: 1, goals, steps, projects, pins, canvas: toCanvas(pins), pictures };
}
