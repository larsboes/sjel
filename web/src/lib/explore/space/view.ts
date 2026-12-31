/** What the graph shows and lights up, without the drawing. */
import { next, type Direction } from '../../../routes/map/scene.js';
import { categoryOf } from '../graph.js';
import { SOURCES, sourceOf } from '../relations.js';
import type { Region } from '../arrange.js';
import type { ExploreLink, ExploreNode } from '../types.js';
import type { Body, Pairs } from './layout.js';

/** The records by their place in the list, with one line for each pair that is linked. */
export type Web = {
	nodes: ExploreNode[];
	index: Map<string, number>;
	/** The kind of each record, which gives it its colour. */
	areas: string[];
	/** Where each record stands: the kind, unless the page arranges the records in another way. */
	regions: Region[];
	/** Fewer records than this do not get the name of their area. */
	least: number;
	pairs: Pairs;
	/** A line of links that are only a guess, or that say what something replaces. */
	loose: Uint8Array;
	/** What each line stands for, such as two stops of a trip at one place. */
	links: ExploreLink[][];
	/** How each line is known: one bit for each of the `SOURCES`. */
	sources: Uint8Array;
	/** The neighbours of each record, and the line that leads there. */
	around: { node: number; line: number }[][];
};
export function weave(nodes: ExploreNode[], links: ExploreLink[], regions?: ReadonlyMap<string, Region>): Web {
	const index = new Map(nodes.map((n, i) => [n.id, i]));
	const lines = new Map<number, { a: number; b: number; loose: boolean; links: ExploreLink[] }>();
	for (const link of links) {
		const [a, b] = [index.get(link.from), index.get(link.to)];
		if (a === undefined || b === undefined || a === b) continue;
		const key = Math.min(a, b) * nodes.length + Math.max(a, b);
		const loose = Boolean(link.inferred) || link.relation === 'instead';
		const known = lines.get(key);
		// One link that somebody stated is enough.
		if (known) {
			known.loose &&= loose;
			known.links.push(link);
		} else lines.set(key, { a, b, loose, links: [link] });
	}
	const around: Web['around'] = nodes.map(() => []);
	const pairs = new Uint32Array(lines.size * 2);
	[...lines.values()].forEach(({ a, b }, line) => {
		pairs.set([a, b], line * 2);
		around[a]!.push({ node: b, line });
		around[b]!.push({ node: a, line });
	});
	const all = [...lines.values()];
	return {
		nodes, index, areas: nodes.map((n) => categoryOf(n.kind)), pairs, around,
		regions: nodes.map((n) => regions?.get(n.id) ?? { title: categoryOf(n.kind), part: n.group ?? '' }),
		// The name of a chosen area says where a record belongs, so a small one has it too.
		least: regions ? 1 : 4,
		loose: Uint8Array.from(all, (l) => Number(l.loose)),
		links: all.map((l) => l.links),
		sources: Uint8Array.from(all, (l) => l.links.reduce((bits, link) => bits | (1 << SOURCES.indexOf(sourceOf(link))), 0))
	};
}
export const bodiesOf = ({ nodes, regions }: Web): Body[] => nodes.map((n, i) => ({ id: n.id, area: regions[i]!.title, group: regions[i]!.part }));

/** `AWAY` recedes, `LIT` leads. The line under the mouse is `HELD`. */
export const [AWAY, PLAIN, LIT, HELD] = [0, 1, 2, 3];
export type Look = {
	selected: string;
	path: string[];
	/** The ways from the selected tool to each project that it reaches. They lead instead of its neighbours. */
	ways?: string[][];
	/** The records that the filters let through. All of them without a set. */
	shown?: ReadonlySet<string>;
	/** The bits of the `SOURCES` whose links count. */
	sources: number;
	/** What the search or a drawn area found. The rest recedes in its place. */
	found?: ReadonlySet<string>;
};
export type Light = { shown: Uint8Array; nodes: Uint8Array; lines: Uint8Array; focus: number[] };

/** What a selection, a path, a search and the filters do to each record and each line. */
export function light(web: Web, { selected, path, ways = [], shown: allowed, sources, found }: Look): Light {
	const count = web.nodes.length;
	const at = web.index.get(selected) ?? -1;
	const way = path.length > 1 ? path.map((id) => web.index.get(id) ?? -1) : [];
	const traced = way.length > 1 && !way.includes(-1);
	const counts = (line: number) => (web.sources[line]! & sources) !== 0;
	const shown = Uint8Array.from(web.nodes, (n) => Number(!allowed || allowed.has(n.id)));
	// What leads stays, whatever the filter says.
	for (const i of traced ? way : at < 0 ? [] : [at]) shown[i] = 1;

	/** A record that is not drawn, such as a package without a finding, is left out of its way. */
	const reached = traced || at < 0 ? [] : ways.map((ids) => ids.map((id) => web.index.get(id) ?? -1)).filter((ids) => ids.every((i) => i < 0 || shown[i]));
	const lineTo = (from: number, to: number) => web.around[from]?.find(({ node, line }) => node === to && counts(line))?.line ?? -1;
	const near = reached.length
		? reached.flatMap((ids) => ids.slice(1).map((node, i) => ({ node, line: lineTo(ids[i]!, node) }))).filter(({ node }) => node >= 0)
		: at < 0 ? [] : web.around[at]!.filter(({ node, line }) => shown[node] && counts(line));
	const focus = found ? [] : traced ? way : at < 0 ? [] : [...new Set([at, ...near.map((n) => n.node)])];
	const nodes = new Uint8Array(count).fill(focus.length || found ? AWAY : PLAIN);
	const lines = Uint8Array.from(web.loose, (_, line) => (focus.length || found || !counts(line) ? AWAY : PLAIN));
	for (const i of focus) nodes[i] = LIT;
	if (found) web.nodes.forEach((n, i) => found.has(n.id) && (nodes[i] = PLAIN));
	else if (traced) for (const [i, from] of way.slice(0, -1).entries()) lines[web.around[from]!.find((n) => n.node === way[i + 1])?.line ?? 0] = LIT;
	else for (const { line } of near) if (line >= 0) lines[line] = LIT;
	return { shown, nodes, lines, focus };
}

/** A record on the screen. `x` and `y` are pixels, `far` grows with the distance. */
export type Spot = { x: number; y: number; r: number; far: number };
const REACH = 22;
/** The next record in a direction: first along the links of the current one, then any other. */
export function step(web: Web, light: Light, spots: (Spot | null)[], from: number, direction: Direction): number {
	const box = (s: Spot) => ({ x: s.x - REACH, y: s.y - REACH, w: REACH * 2, h: REACH * 2 });
	const start = spots[from];
	if (!start) return -1;
	const pick = (nodes: number[]) => {
		const open = nodes.filter((n) => n !== from && light.shown[n] && spots[n]);
		const found = next(open.map((n) => box(spots[n]!)), box(start), direction);
		return found < 0 ? -1 : open[found]!;
	};
	const linked = pick(web.around[from]!.map((n) => n.node));
	return linked < 0 ? pick(web.nodes.map((_, i) => i)) : linked;
}

/** The record under a point. A record that recedes answers only where nothing else is. */
export function hit(light: Light, spots: (Spot | null)[], x: number, y: number, slack: number): number {
	let [best, least] = [-1, Infinity];
	for (const [i, spot] of spots.entries()) {
		if (!spot || !light.shown[i]) continue;
		const outside = Math.hypot(spot.x - x, spot.y - y) - spot.r;
		if (outside > slack) continue;
		// Inside of several, the one in front wins.
		const cost = Math.max(0, outside) * 100 + spot.far / 1e4 + (light.nodes[i] === AWAY ? 1e4 : 0);
		if (cost < least) [best, least] = [i, cost];
	}
	return best;
}

/** The lit line under a point, or -1. */
export function lineAt(web: Web, light: Light, spots: (Spot | null)[], x: number, y: number, slack: number): number {
	let [best, least] = [-1, slack];
	for (let line = 0; line < light.lines.length; line++) {
		if (light.lines[line] !== LIT) continue;
		const [a, b] = [spots[web.pairs[line * 2]!], spots[web.pairs[line * 2 + 1]!]];
		if (!a || !b) continue;
		const [dx, dy] = [b.x - a.x, b.y - a.y];
		const along = Math.min(1, Math.max(0, ((x - a.x) * dx + (y - a.y) * dy) / (dx * dx + dy * dy || 1)));
		const far = Math.hypot(a.x + dx * along - x, a.y + dy * along - y);
		if (far < least) [best, least] = [line, far];
	}
	return best;
}

export type Point = { x: number; y: number };
/** True inside of a drawn shape, which may cross itself. */
export function inside(shape: Point[], { x, y }: Point): boolean {
	let within = false;
	for (let i = 0, j = shape.length - 1; i < shape.length; j = i++) {
		const [a, b] = [shape[i]!, shape[j]!];
		if (a.y > y !== b.y > y && x < ((b.x - a.x) * (y - a.y)) / (b.y - a.y) + a.x) within = !within;
	}
	return within;
}

export type Label = {
	key: string;
	x: number;
	y: number;
	w: number;
	h: number;
	/** It may cover what is taken, such as the name of the selection. */
	leads?: boolean;
};
/** Keeps the labels that have room beside each other and beside what is `taken`. The first ones are the most important.
 *  A label can come with more than one place. It gets the first one with room. */
export function fit<T extends Label>(labels: T[], most: number, space: { left: number; right: number; bottom: number }, taken: Label[] = []): T[] {
	const apart = (a: Label, b: Label) => Math.abs(a.x - b.x) * 2 >= a.w + b.w + 6 || a.y >= b.y + b.h + 1 || b.y >= a.y + a.h + 1;
	const kept: T[] = [];
	for (const label of labels) {
		if (kept.length >= most) break;
		if (label.x - label.w / 2 < space.left + 4 || label.x + label.w / 2 > space.right - 4 || label.y < 4 || label.y + label.h > space.bottom) continue;
		if (kept.every((k) => k.key !== label.key && apart(k, label)) && (label.leads || taken.every((t) => t.key === label.key || apart(t, label)))) kept.push(label);
	}
	return kept;
}

/** A value that follows its goal without a jump in its speed. It can get a new goal at any time. */
export class Follow {
	speed = 0;
	constructor(
		public now: number,
		public goal = now
	) {}
	set(value: number): void {
		this.now = this.goal = value;
		this.speed = 0;
	}
	/** Moves for some seconds. `time` is about how long the way takes. */
	step(seconds: number, time: number): void {
		const omega = 2 / time;
		const x = omega * seconds;
		const fade = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x);
		const change = this.now - this.goal;
		const push = (this.speed + omega * change) * seconds;
		this.speed = (this.speed - omega * push) * fade;
		this.now = this.goal + (change + push) * fade;
	}
	/** True when nobody could see the rest of the way. */
	rests(least: number): boolean {
		if (Math.abs(this.now - this.goal) > least || Math.abs(this.speed) > least * 8) return false;
		this.set(this.goal);
		return true;
	}
}
