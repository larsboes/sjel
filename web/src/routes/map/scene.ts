/** Where everything on the map stands. Pure geometry, so the same data and size always give the same picture. */
import type { Focus, MapNode, Neighbour, OverviewNode, Region } from '#lib/server/map/map.js';

export type Box = { x: number; y: number; w: number; h: number };
export type Placed = Box & {
	id: string;
	node: MapNode;
	/** The label, cut so that it stays inside the box. */
	label: string;
	/** A second line, only beside a selected node. */
	detail: string;
	font: number;
	/** How many projects use it, after the label. */
	count: string;
	role: 'overview' | 'project' | 'centre' | 'neighbour';
	region: number;
};
export type Title = { text: string; x: number; y: number; w: number; region: number; more: number };
export type Line = { id: string; d: string; inferred: boolean };
export type Scene = {
	placed: Placed[];
	titles: Title[];
	lines: Line[];
	bounds: Box;
	/** One box for each region of the overview, to zoom into it. */
	regions: Box[];
};
export type Camera = { x: number; y: number; k: number };

export const FONT = 14;
/** Below this size a label is only grey noise, so the map leaves it out. */
export const READABLE = 0.78;
/** The smallest labels that the overview starts with. */
export const START = 0.82;
const ZOOM = { least: 0.2, most: 2.5 };
const PAD = 16;
/** Free space below the map for its buttons. */
const FOOT = 60;

/**
 * A width that a label never exceeds in the system fonts, in pixels at the size `FONT`. SVG text cannot shorten
 * itself, and measuring hundreds of labels in the page would be slow.
 */
function charWidth(char: string): number {
	if (/[ijl.,:;|'!()[\]]/.test(char)) return 4.4;
	if (/[frtI/ -]/.test(char)) return 5.6;
	if (/[mwMW@%]/.test(char)) return 13;
	if (/[A-Z0-9]/.test(char)) return 9.6;
	return char.charCodeAt(0) > 0x2e80 ? 15 : 8.2;
}
export const textWidth = (text: string, size = FONT) =>
	([...text].reduce((sum, char) => sum + charWidth(char), 0) * size) / FONT;
export function fitText(text: string, width: number, size = FONT): string {
	if (textWidth(text, size) <= width) return text;
	let kept = '';
	for (const char of text) {
		if (textWidth(`${kept}${char}…`, size) > width) break;
		kept += char;
	}
	return `${kept.trimEnd()}…`;
}

const around = (boxes: Box[]): Box => {
	if (!boxes.length) return { x: 0, y: 0, w: 1, h: 1 };
	const x = Math.min(...boxes.map((b) => b.x));
	const y = Math.min(...boxes.map((b) => b.y));
	return {
		x,
		y,
		w: Math.max(...boxes.map((b) => b.x + b.w)) - x,
		h: Math.max(...boxes.map((b) => b.y + b.h)) - y
	};
};

// --- Overview --------------------------------------------------------------------------------------

const REGION = { least: 146, most: 400, title: 32, gapX: 24, gapY: 24 };
const PILL = { gap: 6, padding: 10, mark: 13, count: 6 };
/** A finger needs more room than a pointer. */
const FINGER = 36;
/** From this width on, the projects stand on the left and what they use on the right. */
const BESIDE = { from: 540, share: 0.36, gap: 48 };

/** A technology is as large as its use: in many projects, in some, or in one or none. */
function sizeOf(node: OverviewNode, most: number): { font: number; h: number } {
	if (node.kind !== 'technology') return { font: 15, h: 34 };
	if (node.uses >= 3 && node.uses >= most * 0.5) return { font: 18, h: 36 };
	return node.uses >= 2 ? { font: 15, h: 30 } : { font: 13, h: 26 };
}

/** Labels of different sizes in one row share their middle. */
function centre(pills: Pill[], y: number, row: number): void {
	for (const pill of pills) if (pill.y === y) pill.y += (row - pill.h) / 2;
}
type Pill = Box & { label: string; count: string; font: number };
/** The pills of one region, in rows from the left. */
function flow(nodes: OverviewNode[], width: number, most: number, coarse: boolean): { pills: Pill[]; height: number } {
	const pills: Pill[] = [];
	let [x, y, row] = [0, REGION.title, 0];
	for (const node of nodes) {
		const { font, h: fine } = sizeOf(node, most);
		const h = coarse ? Math.max(FINGER, fine) : fine;
		const count = node.kind === 'technology' && node.uses ? String(node.uses) : '';
		const extra =
			2 * PILL.padding + (node.findings ? PILL.mark : 0) + (count ? textWidth(count, 12) + PILL.count : 0);
		const label = fitText(node.label, width - extra, font);
		const w = Math.ceil(textWidth(label, font) + extra);
		if (x && x + w > width) {
			centre(pills, y, row);
			x = 0;
			y += row + PILL.gap;
			row = 0;
		}
		pills.push({ x, y, w, h, label, count, font });
		row = Math.max(row, h);
		x += w + PILL.gap;
	}
	centre(pills, y, row);
	return { pills, height: y + row };
}
type Flow = ReturnType<typeof flow>;
type Layout = { flows: Flow[]; places: Box[]; height: number };

/** Regions in columns that fill the width, each one in the shortest column so far. */
function columnsOf(regions: Region[], space: number, most: number, coarse: boolean): Layout {
	let best: Layout | undefined;
	for (let columns = 1; columns <= Math.min(regions.length, 12); columns++) {
		const width = Math.min(REGION.most, (space - (columns - 1) * REGION.gapX) / columns);
		if (width < REGION.least && columns > 1) break;
		const flows = regions.map((r) => flow(r.nodes, width, most, coarse));
		const bottoms = Array<number>(columns).fill(0);
		const places = flows.map((f): Box => {
			const column = bottoms.indexOf(Math.min(...bottoms));
			const place = { x: column * (width + REGION.gapX), y: bottoms[column]!, w: width, h: f.height };
			bottoms[column]! += f.height + REGION.gapY;
			return place;
		});
		const height = Math.max(...bottoms) - REGION.gapY;
		if (!best || height < best.height) best = { flows, places, height };
	}
	return best ?? { flows: [], places: [], height: 0 };
}

/** The projects first, then what they are built with: beside them, or below them on a phone. */
function layoutOf(regions: Region[], space: number, coarse: boolean): Layout {
	const most = Math.max(0, ...regions.filter((r) => r.kind === 'tools').flatMap((r) => r.nodes.map((n) => n.uses)));
	const projects = regions.filter((r) => r.kind === 'projects');
	const tools = regions.filter((r) => r.kind === 'tools');
	const beside = space >= BESIDE.from && projects.length > 0 && tools.length > 0;
	const left = beside ? space * BESIDE.share : space;
	const a = columnsOf(projects, left, most, coarse);
	const b = columnsOf(tools, beside ? space - left - BESIDE.gap : space, most, coarse);
	const [x, y] = beside ? [left + BESIDE.gap, 0] : [0, a.height ? a.height + REGION.gapY * 1.5 : 0];
	return {
		flows: [...a.flows, ...b.flows],
		places: [...a.places, ...b.places.map((p) => ({ ...p, x: p.x + x, y: p.y + y }))],
		height: beside ? Math.max(a.height, b.height) : y + b.height
	};
}

/**
 * The largest labels that still show everything at once. When that would make them unreadable, they stay
 * readable and the map is taller than the view.
 */
export function overviewScene(regions: Region[], width: number, height: number, coarse = false): Scene {
	const [wide, tall] = [Math.max(1, width - 2 * PAD), Math.max(1, height - PAD - FOOT)];
	let best = layoutOf(regions, wide, coarse);
	for (const k of [0.94, 0.88, START]) {
		if (best.height * (wide / Math.max(wide, around(best.places).w)) <= tall) break;
		best = layoutOf(regions, wide / k, coarse);
	}
	const { flows, places } = best;
	return {
		placed: regions.flatMap((region, r) =>
			region.nodes.map((node, i): Placed => {
				const pill = flows[r]!.pills[i]!;
				return {
					...pill,
					x: places[r]!.x + pill.x,
					y: places[r]!.y + pill.y,
					id: node.id,
					node,
					detail: '',
					role: region.kind === 'projects' ? 'project' : 'overview',
					region: r
				};
			})
		),
		titles: regions.map((r, i) => ({ text: r.title, x: places[i]!.x, y: places[i]!.y, w: places[i]!.w, region: i, more: 0 })),
		lines: [],
		bounds: around(places),
		regions: places
	};
}

/** The height that shows a whole scene at its largest readable size. A phone gives the map this height. */
export function naturalHeight(scene: Scene, width: number): number {
	const k = Math.min(1, (width - 2 * PAD) / scene.bounds.w);
	return Math.ceil(scene.bounds.h * k + PAD + FOOT);
}
/** Narrower than this the map stands in the page at its own height, and a node stands above its neighbours. */
export const NARROW = 652;

/** Curves from one node of the overview to the nodes it connects to. */
export function linesFrom(scene: Scene, id: string, ends: Set<string>): Line[] {
	const from = scene.placed.find((p) => p.id === id);
	if (!from) return [];
	const middle = (b: Box) => ({ x: b.x + b.w / 2, y: b.y + b.h / 2 });
	const a = middle(from);
	return scene.placed
		.filter((p) => ends.has(p.id))
		.map((to) => {
			const b = middle(to);
			const across = Math.abs(b.x - a.x) > (from.w + to.w) / 2;
			const [x1, y1] = across ? [b.x > a.x ? from.x + from.w : from.x, a.y] : [a.x, b.y > a.y ? from.y + from.h : from.y];
			const [x2, y2] = across ? [b.x > a.x ? to.x : to.x + to.w, b.y] : [b.x, b.y > a.y ? to.y : to.y + to.h];
			const [mx, my] = [(x1 + x2) / 2, (y1 + y2) / 2];
			const bend = across ? `${mx} ${y1} ${mx} ${y2}` : `${x1} ${my} ${x2} ${my}`;
			return { id: to.id, d: `M${x1} ${y1}C${bend} ${x2} ${y2}`, inferred: false };
		});
}

// --- One node and its neighbours -------------------------------------------------------------------

const NODE = { height: 48, gap: 8, title: 34, padding: 14, most: 250 };
/** The most neighbours in one column. The text beside the map has all of them. */
export const COLUMN = 9;

/** Shares the places of a column, so that a long group does not hide a short one. */
export function share(sizes: number[], places: number): number[] {
	const given = sizes.map(() => 0);
	let left = places;
	while (left > 0 && given.some((n, i) => n < sizes[i]!)) {
		for (const [i, size] of sizes.entries())
			if (left > 0 && given[i]! < size) {
				given[i]!++;
				left--;
			}
	}
	return given;
}

export function focusScene(focus: Focus, width: number): Scene {
	const inner = Math.max(240, width - 32);
	const sides = {
		left: focus.groups.filter((g) => g.side === 'left'),
		right: focus.groups.filter((g) => g.side === 'right')
	};
	const wide = width >= NARROW;
	const both = sides.left.length > 0 && sides.right.length > 0;
	const placed: Placed[] = [];
	const titles: Title[] = [];
	const ends: { box: Placed; side: 'left' | 'right'; inferred: boolean }[] = [];
	const place = (node: MapNode, box: Box, role: Placed['role'], detail: string): Placed => {
		const room = box.w - 2 * NODE.padding - (node.findings ? PILL.mark : 0);
		const item = {
			...box,
			id: node.id,
			node,
			role,
			font: FONT,
			count: '',
			region: -1,
			label: fitText(node.label, room),
			detail: detail ? fitText(detail, box.w - 2 * NODE.padding, 12) : ''
		};
		placed.push(item);
		return item;
	};
	const column = (groups: Focus['groups'], side: 'left' | 'right', x: number, w: number, top: number) => {
		const counts = share(groups.map((g) => g.nodes.length), COLUMN);
		let y = top;
		for (const [i, group] of groups.entries()) {
			titles.push({
				text: group.title,
				x,
				y,
				w,
				region: -1,
				more: group.nodes.length - counts[i]!
			});
			y += NODE.title;
			for (const node of group.nodes.slice(0, counts[i]) as Neighbour[]) {
				const detail = node.version || (node.kind === 'project' ? node.group : node.detail);
				const box = place(node, { x, y, w, h: NODE.height }, 'neighbour', detail);
				ends.push({ box, side, inferred: node.inferred });
				y += NODE.height + NODE.gap;
			}
			y += 10;
		}
		return y - 10 - NODE.gap;
	};
	const heightOf = (groups: Focus['groups']) => {
		const shown = share(groups.map((g) => g.nodes.length), COLUMN).reduce((a, b) => a + b, 0);
		return groups.length ? shown * (NODE.height + NODE.gap) + groups.length * (NODE.title + 10) - 10 - NODE.gap : 0;
	};
	const lines: Line[] = [];
	const line = (box: Placed, d: string, inferred: boolean) => lines.push({ id: box.id, d, inferred });

	if (wide) {
		const w = Math.min(NODE.most, (inner - 2 * 56) / 3);
		const gap = Math.min(110, (inner - 3 * w) / 2);
		const [left, right] = [heightOf(sides.left), heightOf(sides.right)];
		const tall = Math.max(left, right, NODE.height);
		const centre = place(
			focus.node,
			{ x: w + gap, y: (tall - 56) / 2, w, h: 56 },
			'centre',
			focus.node.detail
		);
		column(sides.left, 'left', 0, w, (tall - left) / 2);
		column(sides.right, 'right', 2 * (w + gap), w, (tall - right) / 2);
		for (const { box, side, inferred } of ends) {
			const from = side === 'left' ? centre.x : centre.x + centre.w;
			const to = side === 'left' ? box.x + box.w : box.x;
			const [y1, y2, middle] = [centre.y + centre.h / 2, box.y + box.h / 2, (from + to) / 2];
			line(box, `M${from} ${y1}C${middle} ${y1} ${middle} ${y2} ${to} ${y2}`, inferred);
		}
	} else {
		// On a phone the node stands above its neighbours. The lines run down the free space between them.
		const top = 56 + 26;
		const gap = 32;
		const w = both ? (inner - gap) / 2 : inner - gap;
		const centre = place(focus.node, { x: 0, y: 0, w: inner, h: 56 }, 'centre', focus.node.detail);
		if (both || sides.left.length) column(sides.left, both ? 'left' : 'right', both ? 0 : gap, w, top);
		if (sides.right.length) column(sides.right, 'right', both ? w + gap : gap, w, top);
		const spine = both ? w + gap / 2 : gap / 2;
		for (const { box, side, inferred } of ends) {
			const to = side === 'left' ? box.x + box.w : box.x;
			const y = box.y + box.h / 2;
			const turn = side === 'left' ? -8 : 8;
			line(
				box,
				`M${spine} ${centre.y + centre.h}V${y - 8}Q${spine} ${y} ${spine + turn} ${y}H${to}`,
				inferred
			);
		}
	}
	return { placed, titles, lines, bounds: around([...placed, ...titles.map((t) => ({ ...t, h: 20 }))]), regions: [] };
}

// --- Camera ----------------------------------------------------------------------------------------

const clamp = (value: number, least: number, most: number) => Math.min(Math.max(value, least), most);

/** Shows the whole box, but never larger than its real size. A tall box starts at the top at `least`. */
export function fit(box: Box, width: number, height: number, least = 0): Camera {
	const whole = Math.min((width - 2 * PAD) / box.w, (height - PAD - FOOT) / box.h);
	const k = clamp(whole, Math.max(least, ZOOM.least / 2), 1);
	const tall = box.h * k > height - PAD - FOOT + 1;
	const wide = box.w * k > width - 2 * PAD + 1;
	return {
		k,
		x: (wide ? PAD : (width - box.w * k) / 2) - box.x * k,
		y: (tall ? PAD : (height - FOOT + PAD - box.h * k) / 2) - box.y * k
	};
}

/** Keeps a part of the map in view, so nobody gets lost. */
export function limit(camera: Camera, bounds: Box, width: number, height: number): Camera {
	const { k } = camera;
	const axis = (at: number, start: number, size: number, view: number) => {
		const scaled = size * k;
		// What fits stays inside. What does not fit can move until its edge is at the edge of the view.
		const [a, b] = [PAD - start * k, view - PAD - (start + size) * k];
		return scaled <= view - 2 * PAD ? clamp(at, a, b) : clamp(at, b, a);
	};
	return {
		k,
		x: axis(camera.x, bounds.x, bounds.w, width),
		y: axis(camera.y, bounds.y, bounds.h, height - FOOT + PAD)
	};
}

/** Zooms and keeps the point under the finger or the pointer where it is. */
export function zoomAt(camera: Camera, factor: number, x: number, y: number): Camera {
	const k = clamp(camera.k * factor, ZOOM.least, ZOOM.most);
	const f = k / camera.k;
	return { k, x: x - (x - camera.x) * f, y: y - (y - camera.y) * f };
}

/** Moves the box into the view, and zooms in when its label cannot be read. */
export function reveal(camera: Camera, box: Box, width: number, height: number): Camera {
	const middle = { x: box.x + box.w / 2, y: box.y + box.h / 2 };
	if (camera.k < READABLE)
		return { k: 1, x: width / 2 - middle.x, y: height / 2 - middle.y };
	const move = (at: number, start: number, size: number, view: number) =>
		at + start * camera.k < PAD
			? PAD - start * camera.k
			: at + (start + size) * camera.k > view - PAD
				? view - PAD - (start + size) * camera.k
				: at;
	return {
		k: camera.k,
		x: move(camera.x, box.x, box.w, width),
		y: move(camera.y, box.y, box.h, height - FOOT + PAD)
	};
}

export type Direction = 'up' | 'down' | 'left' | 'right';
/** The nearest node in this direction. A node that is mostly to the side costs more. */
export function next(placed: Box[], from: Box, direction: Direction): number {
	const middle = (b: Box) => ({ x: b.x + b.w / 2, y: b.y + b.h / 2 });
	const a = middle(from);
	let best = -1;
	let least = Infinity;
	for (const [i, box] of placed.entries()) {
		const b = middle(box);
		const [dx, dy] = [b.x - a.x, b.y - a.y];
		const across = direction === 'left' || direction === 'right';
		const ahead = direction === 'left' ? -dx : direction === 'right' ? dx : direction === 'up' ? -dy : dy;
		if (ahead < 1) continue;
		// Boxes in the same row or column overlap on the other axis, whatever their size.
		const aside = across
			? Math.max(0, Math.abs(dy) - (from.h + box.h) / 4)
			: Math.max(0, Math.abs(dx) - (from.w + box.w) / 2);
		const cost = ahead + 3 * aside;
		if (cost < least) [least, best] = [cost, i];
	}
	return best;
}
