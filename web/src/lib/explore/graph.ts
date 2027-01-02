import type { Relation } from './relations.js';
import type { ExploreLink, ExploreNode } from './types.js';

/** Connections can be traced in either direction. A path is not a dependency claim. */
export function pathBetween(links: ExploreLink[], from: string, to: string): string[] {
	if (!from || !to) return [];
	if (from === to) return [from];
	const adjacent = new Map<string, string[]>();
	function add(a: string, b: string) {
		const neighbours = adjacent.get(a);
		if (neighbours) neighbours.push(b);
		else adjacent.set(a, [b]);
	}
	for (const link of links) {
		add(link.from, link.to);
		add(link.to, link.from);
	}
	const seen = new Set([from]);
	const queue = [[from]];
	for (const path of queue) {
		if (path.length > 4) break;
		for (const next of adjacent.get(path.at(-1)!) ?? []) {
			if (seen.has(next)) continue;
			if (next === to) return [...path, next];
			seen.add(next);
			queue.push([...path, next]);
		}
	}
	return [];
}

const priority = (e: Line) => ['film', 'companion', 'meeting'].includes(e.relation) ? 0 : e.order ?? Infinity;

/** The kinds as the graphs group them. */
const categories: Record<string, string> = {
	funding: 'Finance',
	outfit: 'Outfits',
	trip: 'Trips', place: 'Places', person: 'People', circle: 'People', destination: 'Geography', city: 'Geography', country: 'Geography', film: 'Films', footage: 'Film locations',
	room: 'Rooms', flat: 'Rooms', scan: 'Rooms', gear: 'Gear', goal: 'Goals', pin: 'Goals', task: 'Tasks', event: 'Events', application: 'Applications', book: 'Books',
	project: 'Projects', template: 'Templates', mac: 'Devices', technology: 'Technologies', package: 'Packages', finding: 'Findings', reading: 'Reading'
};
export const categoryOf = (kind: string) => categories[kind] ?? kind;

export type Mark = ExploreNode & { count?: number };
/** A spoke of an open group is no link of a record. */
type Line = Omit<ExploreLink, 'relation'> & { relation: Relation | 'group'; count: number };
export const PER_PAGE = 8;

/** Keep the drawing small even on an installation with thousands of packages.
 * Group links show actual connections between groups. Inside a group each spoke
 * means membership. Selecting a record then shows its real neighbours. */
export function graphScene(nodes: ExploreNode[], links: ExploreLink[], selected: string, path: string[], group: string, offset: number) {
	const index = new Map(nodes.map((n) => [n.id, n]));
	const selectedNode = index.get(selected);
	const tracing = path.length > 1 && path.every((id) => index.has(id));
	const clustered = !selectedNode && !tracing && nodes.length > PER_PAGE + 1;
	const groups = new Map<string, Mark>();
	const category = (node: ExploreNode) => '@' + categoryOf(node.kind);
	if (clustered) {
		for (const node of nodes) {
			const id = category(node);
			const mark = groups.get(id) ?? { id, kind: node.kind, label: id.slice(1), detail: '', count: 0 };
			mark.count = (mark.count ?? 0) + 1;
			groups.set(id, mark);
		}
	}

	const cluster = groups.get(group);
	const focus = cluster ?? selectedNode;
	let candidates: Mark[];
	let lines: Line[] = [];
	if (tracing) {
		candidates = path.map((id) => index.get(id)!);
		for (const [i, id] of path.slice(1).entries()) {
			const previous = path[i];
			const link = links.find((l) => (l.from === previous && l.to === id) || (l.from === id && l.to === previous));
			if (link) lines.push({ ...link, count: 1 });
		}
	} else if (cluster) {
		candidates = nodes.filter((n) => category(n) === group);
	} else {
		const degree = new Map<string, number>();
		const around = new Map<string, Map<string, Line>>();
		for (const link of links) {
			if (selectedNode && link.from !== selected && link.to !== selected) continue;
			const a = index.get(link.from);
			const b = index.get(link.to);
			if (!a || !b) continue;
			const from = clustered ? category(a) : a.id;
			const to = clustered ? category(b) : b.id;
			if (from === to) continue;
			const found = around.get(from)?.get(to) ?? around.get(to)?.get(from);
			if (found) {
				found.count++;
				continue;
			}
			const line = { ...link, from, to, count: 1 };
			lines.push(line);
			if (!around.has(from)) around.set(from, new Map());
			around.get(from)!.set(to, line);
			for (const id of [from, to]) degree.set(id, (degree.get(id) ?? 0) + 1);
		}
		if (selectedNode) {
			// Use the trip's itinerary order, keeping repeated stops together.
			candidates = lines.sort((a, b) => priority(a) - priority(b))
				.map((l) => index.get(l.from === selected ? l.to : l.from)!);
		} else {
			candidates = clustered ? [...groups.values()] : [...nodes];
			candidates.sort((a, b) => (degree.get(b.id) ?? 0) - (degree.get(a.id) ?? 0) || a.label.localeCompare(b.label));
		}
	}

	const center = tracing ? undefined : focus ?? candidates.shift();
	const total = candidates.length;
	const first = offset < total ? offset : 0;
	const slice = candidates.slice(first, first + PER_PAGE);
	const marks: Mark[] = center ? [center, ...slice] : slice;
	const visible = new Set(marks.map((n) => n.id));
	if (cluster) {
		lines = slice.map((n) => ({ from: group, to: n.id, relation: 'group', label: '', count: 1 }));
	}
	const edges = lines.filter((l) => visible.has(l.from) && visible.has(l.to)).map((l) => ({
		...l,
		label: clustered ? (cluster ? '' : String(l.count)) : l.label + (l.count > 1 ? ' +' + (l.count - 1) : '')
	}));
	return { marks, edges, clustered, tracing, total, first };
}

export type Spot = Mark & { x: number; y: number; w: number; h: number };

/** Icons are anchors. Their captions extend down in a neighbourhood and to
 * the right on a narrow path. Reserve the bottom of the view for the controls. */
export function positions(marks: Mark[], tracing: boolean, width: number, height: number) {
	const space = height - 60;
	const rail = tracing && width < Math.max(520, marks.length * 142);
	const labelWidth = Math.min(196, width / 3 - 10);
	const corners = [[-1, -.8], [1, -.8], [1, .8], [-1, .8]];
	const ring = [
		[], [[1, 0]], [[-1, 0], [1, 0]], [[0, -1], [1, .55], [-1, .55]], corners,
		[[-1, -.9], [0, -1], [1, -.9], [1, .9], [-1, .9]],
		[[-1, -.9], [0, -1], [1, -.9], [1, .9], [0, 1], [-1, .9]],
		[[-1, -.9], [0, -1], [1, -.9], [1, .9], [0, 1], [-1, .9], [-1, 0]],
		[[-1, -.9], [0, -1], [1, -.9], [1, 0], [1, .9], [0, 1], [-1, .9], [-1, 0]]
	];
	const spots = marks.map((mark, i): Spot => {
		let x = width / 2, y = space / 2 - 12;
		if (tracing) {
			const fraction = (i + 0.5) / marks.length;
			x = rail ? Math.max(40, width / 2 - 150) : width * fraction;
			y = rail ? space * fraction : y;
		} else if (marks.length === 2) {
			x += (i ? 1 : -1) * (width - labelWidth - 16) / 2;
		} else if (i > 0) {
			const count = marks.length - 1;
			// Space out the corners so labels never compete with the centre.
			const at = ring[count]![i - 1]!;
			x += at[0]! * (width - labelWidth - 16) / 2;
			y += at[1]! * (space - 98) / 2;
		}
		return { ...mark, x, y, w: tracing ? (rail ? width - x - 50 : width / marks.length - 10) : labelWidth, h: 44 };
	});
	return { spots, rail };
}
