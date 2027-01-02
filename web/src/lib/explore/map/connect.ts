import { located, north, wrap, type Point } from '../geo.js';
import { connections, relations } from '../relations.js';
import type { ExploreLink, ExploreNode, Suggestion } from '../types.js';
import type { World } from './layers.js';

/** `sure`: a record, a plan or the owner says it. Otherwise the app worked it out, or something between is unknown. */
export type Line = { from: Point; to: Point; sure: boolean };
const confirmed: ReadonlySet<string> = new Set(connections.map((one) => one.relation));
export const isSure = (link: ExploreLink) =>
	!link.inferred && link.source !== 'Imported link' && (confirmed.has(link.relation) || relations[link.relation as keyof typeof relations]?.source !== 'found');

/** The stops of a trip in the order of the plan. */
export const stopsOf = (world: World, trip: string) =>
	(world.links.get(trip) ?? []).filter((link) => link.from === trip && link.relation === 'stop').sort((a, b) => a.order! - b.order!);

export type TripDay = { day: string; count: number };
/** Unique dated days of a trip's scheduled stops, in chronological order. */
export function tripDaysOf(world: World, trip: string): TripDay[] {
	const counts = new Map<string, number>();
	for (const link of stopsOf(world, trip)) {
		if (!link.day) continue;
		counts.set(link.day, (counts.get(link.day) ?? 0) + 1);
	}
	return [...counts.entries()]
		.sort(([a], [b]) => a.localeCompare(b))
		.map(([day, count]) => ({ day, count }));
}

export type OrderedStop = { id: string; label: string; order: number; day?: string; located: boolean };
/** Numbered stops of a trip for the in-map itinerary strip (optionally filtered to one day). */
export function orderedStopsOf(world: World, trip: string, day = ''): OrderedStop[] {
	return stopsOf(world, trip)
		.filter((link) => !day || link.day === day)
		.flatMap((link) => {
			const node = world.byId.get(link.to);
			if (!node) return [];
			return [{ id: node.id, label: node.label, order: link.order ?? 0, day: link.day, located: located(node) }];
		});
}

/** The way from stop to stop. Across a stop without a position the line is not sure. */
export function routeOf(world: World, trip: string, day = ''): Line[] {
	const lines: Line[] = [];
	let last: Point | undefined;
	let order = 0;
	for (const link of stopsOf(world, trip)) {
		if (day && link.day !== day) continue;
		const point = world.byId.get(link.to);
		if (!point || !located(point)) continue;
		if (last && last.id !== point.id) lines.push({ from: last, to: point, sure: order + 1 === link.order });
		last = point;
		order = link.order!;
	}
	return lines;
}

/** Kinds that only gather records, such as a city. A line to one of them would say something false. */
const DRAWN = new Set(['place', 'trip', 'film', 'footage', 'destination', 'event', 'person']);
/** The positions that stand for a record: its own, or the ones of its stops and areas. */
function standsAt(world: World, id: string): Point[] {
	const node = world.byId.get(id);
	if (!node) return [];
	if (located(node)) return [node];
	const links = world.links.get(id) ?? [];
	const to = (...names: string[]) => links.filter((link) => link.from === id && names.includes(link.relation)).map((link) => world.byId.get(link.to)!).filter((one) => one && located(one)) as Point[];
	if (node.kind === 'trip') return [to('stop', 'visit'), to('destination')].find((list) => list.length) ?? [];
	if (node.kind === 'film') return [to('footage', 'mapArea'), to('destination')].find((list) => list.length) ?? [];
	if (node.kind !== 'city' && node.kind !== 'country') return [];
	const members = links.filter((link) => link.to === id).map((link) => link.from);
	return members.flatMap((member) => standsAt(world, member));
}
const apart = (a: Point, b: Point) => Math.hypot(wrap(a.lon - b.lon), north(a.lat) - north(b.lat));

export type Focus = { points: Map<string, Point>; lines: Line[]; routes: Line[]; order: Map<string, number[]>; own: Set<string>; missing: ExploreNode[] };
/** What belongs to a record: its places, the lines to linked places, and the linked records without a position. */
export function focusOn(world: World, id: string, suggestions: Suggestion[] = [], day = ''): Focus {
	const focus: Focus = { points: new Map(), lines: [], routes: [], order: new Map(), own: new Set(), missing: [] };
	const node = world.byId.get(id);
	if (!node) return focus;
	const add = (points: Point[]) => points.forEach((point) => focus.points.set(point.id, point));
	const own = node.kind === 'trip' && day ? [] : standsAt(world, id);
	add(own);
	own.forEach((point) => focus.own.add(point.id));
	const trips = new Set(node.kind === 'trip' ? [id] : []);
	const seen = new Set<string>();
	const maybe = suggestions.filter((one) => one.from === id || one.to === id).map((one) => ({ ...one, label: one.reason, inferred: true }));
	for (const link of [...(world.links.get(id) ?? []), ...maybe] as ExploreLink[]) {
		const other = world.byId.get(link.from === id ? link.to : link.from);
		if (!other || !DRAWN.has(other.kind)) continue;
		// The plan of a trip is a way, not a star of lines.
		if (link.relation === 'stop') {
			trips.add(link.from);
			if (link.from === id && (!day || link.day === day) && !located(other)) focus.missing.push(other);
			continue;
		}
		if (day && node.kind === 'trip') continue;
		const there = standsAt(world, other.id);
		if (!there.length) {
			focus.missing.push(other);
			continue;
		}
		add(there);
		let best: Line | undefined;
		let nearest = Infinity;
		for (const from of own)
			for (const to of there) {
				const far = apart(from, to);
				if (far < nearest) [nearest, best] = [far, { from, to, sure: isSure(link) }];
			}
		// The areas of a film are the film, so a line inside them says nothing.
		if (!best || nearest === 0 || (focus.own.has(best.to.id) && focus.own.has(best.from.id))) continue;
		const key = [best.from.id, best.to.id].sort().join('|');
		if (seen.has(key)) continue;
		seen.add(key);
		focus.lines.push(best);
	}
	for (const trip of trips) {
		const activeDay = node.kind === 'trip' ? day : '';
		focus.routes.push(...routeOf(world, trip, activeDay));
		for (const link of stopsOf(world, trip)) {
			if (activeDay && link.day !== activeDay) continue;
			const point = world.byId.get(link.to);
			if (!point || !located(point)) continue;
			focus.points.set(point.id, point);
			if (trips.size === 1) focus.order.set(point.id, [...(focus.order.get(point.id) ?? []), link.order!]);
		}
	}
	focus.missing = [...new Map(focus.missing.map((one) => [one.id, one])).values()];
	return focus;
}

const STEPS = 24;
const BULGE = 0.14;
export const south = (y: number) => (Math.atan(Math.sinh((-y * Math.PI) / 180)) * 180) / Math.PI;
/** A soft bow from place to place. The way back bows to the other side, so both stay visible. The date line does not cut it. */
export function bow({ from, to }: Line): [number, number][] {
	const [x, y] = [from.lon, north(from.lat)];
	const [dx, dy] = [wrap(to.lon - from.lon), north(to.lat) - y];
	const [cx, cy] = [x + dx / 2 + dy * BULGE, y + dy / 2 - dx * BULGE];
	return Array.from({ length: STEPS + 1 }, (_, i) => {
		const t = i / STEPS;
		const [a, b, c] = [(1 - t) ** 2, 2 * t * (1 - t), t ** 2];
		return [a * x + b * cx + c * (x + dx), south(a * y + b * cy + c * (y + dy))];
	});
}
