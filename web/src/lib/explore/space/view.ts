/** What the 3D graph shows and lights up, without the drawing. */
import { next, type Direction } from '../../../routes/map/scene.js';
import { categoryOf } from '../graph.js';
import type { ExploreLink, ExploreNode } from '../types.js';
import type { Body, Pairs } from './layout.js';

/** The records by their place in the list, with one line for each pair that is linked. */
export type Web = {
	nodes: ExploreNode[];
	index: Map<string, number>;
	areas: string[];
	pairs: Pairs;
	/** A line of links that are only a guess, or that say what something replaces. */
	loose: Uint8Array;
	/** The neighbours of each record, and the line that leads there. */
	around: { node: number; line: number }[][];
};
export function weave(nodes: ExploreNode[], links: ExploreLink[]): Web {
	const index = new Map(nodes.map((n, i) => [n.id, i]));
	const lines = new Map<number, { a: number; b: number; loose: boolean }>();
	for (const link of links) {
		const [a, b] = [index.get(link.from), index.get(link.to)];
		if (a === undefined || b === undefined || a === b) continue;
		const key = Math.min(a, b) * nodes.length + Math.max(a, b);
		const loose = Boolean(link.inferred) || link.relation === 'instead';
		const known = lines.get(key);
		// One link that somebody stated is enough.
		if (known) known.loose &&= loose;
		else lines.set(key, { a, b, loose });
	}
	const around: Web['around'] = nodes.map(() => []);
	const pairs = new Uint32Array(lines.size * 2);
	[...lines.values()].forEach(({ a, b }, line) => {
		pairs.set([a, b], line * 2);
		around[a]!.push({ node: b, line });
		around[b]!.push({ node: a, line });
	});
	return { nodes, index, areas: nodes.map((n) => categoryOf(n.kind)), pairs, loose: Uint8Array.from([...lines.values()], (l) => Number(l.loose)), around };
}
export const bodiesOf = ({ nodes, areas }: Web): Body[] => nodes.map((n, i) => ({ id: n.id, area: areas[i]!, group: n.group ?? '' }));

/** `AWAY` recedes, `LIT` leads. */
export const [AWAY, PLAIN, LIT] = [0, 1, 2];
export type Look = { selected: string; path: string[]; hidden: ReadonlySet<string>; linkedOnly: boolean };
export type Light = { shown: Uint8Array; nodes: Uint8Array; lines: Uint8Array; focus: number[] };

/** What a selection, a path and the filters do to each record and each line. */
export function light(web: Web, { selected, path, hidden, linkedOnly }: Look): Light {
	const count = web.nodes.length;
	const at = web.index.get(selected) ?? -1;
	const way = path.length > 1 ? path.map((id) => web.index.get(id) ?? -1) : [];
	const traced = way.length > 1 && !way.includes(-1);
	const allowed = web.areas.map((area) => !hidden.has(area));
	const shown = Uint8Array.from(web.nodes, (_, i) => Number(allowed[i]! && (!linkedOnly || web.around[i]!.some(({ node }) => allowed[node]))));
	// What leads stays, whatever the filter says.
	for (const i of traced ? way : at < 0 ? [] : [at]) shown[i] = 1;

	const focus = traced ? way : at < 0 ? [] : [at, ...web.around[at]!.map((n) => n.node).filter((n) => shown[n])];
	const nodes = new Uint8Array(count).fill(focus.length ? AWAY : PLAIN);
	const lines = new Uint8Array(web.loose.length).fill(focus.length ? AWAY : PLAIN);
	for (const i of focus) nodes[i] = LIT;
	if (traced) for (const [i, from] of way.slice(0, -1).entries()) lines[web.around[from]!.find((n) => n.node === way[i + 1])?.line ?? 0] = LIT;
	else if (at >= 0) for (const { line } of web.around[at]!) lines[line] = LIT;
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

export type Label = {
	key: string;
	x: number;
	y: number;
	w: number;
	h: number;
	/** It may cover what is taken, such as the name of the selection. */
	leads?: boolean;
};
/** Keeps the labels that have room beside each other and beside what is `taken`. The first ones are the most important. */
export function fit<T extends Label>(labels: T[], most: number, space: { left: number; right: number; bottom: number }, taken: Label[] = []): T[] {
	const apart = (a: Label, b: Label) => Math.abs(a.x - b.x) * 2 >= a.w + b.w + 6 || a.y >= b.y + b.h + 1 || b.y >= a.y + a.h + 1;
	const kept: T[] = [];
	for (const label of labels) {
		if (kept.length >= most) break;
		if (label.x - label.w / 2 < space.left + 4 || label.x + label.w / 2 > space.right - 4 || label.y < 4 || label.y + label.h > space.bottom) continue;
		if (kept.every((k) => apart(k, label)) && (label.leads || taken.every((t) => t.key === label.key || apart(t, label)))) kept.push(label);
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
