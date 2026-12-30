import { located, type Point } from '../geo.js';
import type { ExploreLink, ExploreNode } from '../types.js';

/**
 * Every layer of the map is one entry in `LAYERS`. The panel, the drawing, the counts and the address of the page read it from there.
 */
export type Group = { id: string; question: string };
export const GROUPS = [
	{ id: 'been', question: 'Where was I?' },
	{ id: 'go', question: 'Where could I go?' },
	{ id: 'sleep', question: 'Where can I sleep?' },
	{ id: 'home', question: 'What is at home?' }
] as const satisfies Group[];

/** What the layers read. `links` holds the links of a record in both directions. */
export type World = { nodes: ExploreNode[]; byId: Map<string, ExploreNode>; links: Map<string, ExploreLink[]>; today: string };
export function worldOf(nodes: ExploreNode[], links: ExploreLink[], today: string): World {
	const around = new Map<string, ExploreLink[]>();
	for (const link of links)
		for (const id of [link.from, link.to]) {
			const list = around.get(id);
			if (list) list.push(link);
			else around.set(id, [link]);
		}
	return { nodes, byId: new Map(nodes.map((node) => [node.id, node])), links: around, today };
}

/** One place of a record on the map. A tap opens the record `opens`. */
export type Mark = { point: Point; opens: string; label: string };
/** `filled` is certain, `dashed` is open or approximate, `faint` is out. */
export type Look = 'filled' | 'dashed' | 'faint';
export type Layer = {
	id: string;
	group: (typeof GROUPS)[number]['id'];
	label: string;
	/** A path in a box of 24. */
	icon: string;
	/** For the light and the dark map. */
	colour: [light: string, dark: string];
	look: Look;
	/** Also draws the way between the stops. */
	route?: boolean;
	/** From this zoom on. */
	minzoom: number;
	/** `records` is live in this app, `films` is an index with an age, and `people` loads only after a tap. */
	source: 'records' | 'films' | 'people';
	on: boolean;
	/** The records of the layer, also those without a position. */
	records: (world: World) => ExploreNode[];
	/** Where a record stands. Without it, at its own position. */
	marks?: (record: ExploreNode, world: World) => Mark[];
	/** The days of a record. The years filter only layers that have this. */
	days?: (record: ExploreNode, world: World) => [start: string, end: string][];
	/** Says more than the number of records. */
	tally?: (world: World) => string;
	/** What to do when the layer has no record. */
	none?: string;
};

const ICONS = {
	trip: 'M9 7.500V5h6v2.500M4.500 7.500h15v11.500h-15ZM9 7.500v11.500M15 7.500v11.500',
	check: 'M5 12.800l4.600 4.700L19 7',
	play: 'M8.500 5.500v13L18.500 12Z',
	place: 'M7 4.500h10V20l-5-3.800L7 20Z',
	event: 'M4 7.500h16v3a2 2 0 0 0 0 4v3H4v-3a2 2 0 0 0 0-4ZM14 7.500v2m0 2.500v1.500m0 2.500v1.500',
	bed: 'M3.500 19V6M3.500 15.500h17V19M20.500 15.500v-2.500a3 3 0 0 0-3-3H11v5.500M7.300 12.700a1.500 1.500 0 1 0 0-3 1.500 1.500 0 0 0 0 3Z',
	person: 'M12 11.500a3.750 3.750 0 1 0 0-7.500 3.750 3.750 0 0 0 0 7.500ZM5 20a7 7 0 0 1 14 0',
	home: 'M4 11.500 12 4.500l8 7M6.500 10v9.500h11V10M10.300 19.500v-5h3.400v5'
};
/** The same hues as in Space, so a kind keeps its colour in every view. */
const HUES = {
	trip: ['#0b666d', '#74dbd8'],
	place: ['#3c7d56', '#97d6a6'],
	stay: ['#3a6fa3', '#97c1ea'],
	person: ['#b0547a', '#f2abc0'],
	film: ['#6a5cba', '#b9aef5'],
	event: ['#9c4f94', '#e2a8dc'],
	home: ['#94682f', '#e0be8a']
} satisfies Record<string, [string, string]>;

export const many = (count: number, one: string) => `${count} ${one}${count === 1 ? '' : 's'}`;
const kind = (world: World, name: string) => world.nodes.filter((node) => node.kind === name);
const linksOf = (world: World, id: string) => world.links.get(id) ?? [];
const targets = (world: World, id: string, ...relations: string[]) =>
	linksOf(world, id).filter((link) => link.from === id && relations.includes(link.relation)).map((link) => world.byId.get(link.to)!).filter(Boolean);
const span = (record: ExploreNode): [string, string][] => (record.start ? [[record.start, record.end ?? record.start]] : []);
const isPast = (record: ExploreNode, world: World) => (record.end ?? record.start ?? '9') < world.today;
const isOver = (trip: ExploreNode) => trip.status === 'cancelled';

/** The stops with a position. A trip without one stands at the places that its title names. */
function tripMarks(trip: ExploreNode, world: World): Mark[] {
	const own = (points: ExploreNode[]) => points.filter(located);
	const stops = own(targets(world, trip.id, 'stop', 'visit'));
	if (stops.length) return stops.map((point) => ({ point, opens: point.id, label: point.label }));
	return own(targets(world, trip.id, 'destination', 'mentions')).map((point) => ({ point, opens: trip.id, label: trip.label }));
}
const filmMarks = (film: ExploreNode, world: World): Mark[] => {
	const areas = targets(world, film.id, 'footage', 'mapArea', 'film').filter(located);
	return (areas.length ? areas : targets(world, film.id, 'destination').filter(located)).map((point) => ({ point, opens: film.id, label: film.label }));
};
const events = (world: World, ...verdicts: string[]) => kind(world, 'event').filter((event) => !isPast(event, world) && verdicts.includes(event.status ?? ''));
const started = (trip: ExploreNode, world: World) => Boolean(trip.start) && trip.start! <= world.today;

/** In the order of the panel. A place in several layers shows once, in the layer that comes first in `BEFORE`. */
export const LAYERS = [
	{
		id: 'trips', group: 'been', label: 'Trips', icon: ICONS.trip, colour: HUES.trip, look: 'filled', route: true, minzoom: 0, source: 'records', on: true,
		records: (world) => kind(world, 'trip').filter((trip) => started(trip, world) && !isOver(trip)), marks: tripMarks, days: span
	},
	{
		id: 'visits', group: 'been', label: 'Confirmed visits', icon: ICONS.check, colour: HUES.trip, look: 'filled', minzoom: 0, source: 'records', on: true,
		records: (world) => kind(world, 'place').filter((place) => linksOf(world, place.id).some((link) => link.relation === 'visit' && link.to === place.id)),
		days: (place, world) => linksOf(world, place.id).filter((link) => link.relation === 'visit').flatMap((link) => span(world.byId.get(link.from)!))
	},
	{
		id: 'films', group: 'been', label: 'Films', icon: ICONS.play, colour: HUES.film, look: 'filled', minzoom: 0, source: 'films', on: true,
		records: (world) => kind(world, 'film'), marks: filmMarks, days: span
	},
	{
		id: 'attended', group: 'been', label: 'Past events', icon: ICONS.event, colour: HUES.event, look: 'faint', minzoom: 0, source: 'records', on: false,
		records: (world) => kind(world, 'event').filter((event) => isPast(event, world)), days: span
	},
	{
		id: 'plans', group: 'go', label: 'Planned trips', icon: ICONS.trip, colour: HUES.trip, look: 'dashed', route: true, minzoom: 0, source: 'records', on: true,
		records: (world) => kind(world, 'trip').filter((trip) => !started(trip, world) && !isOver(trip)), marks: tripMarks, days: span
	},
	{
		id: 'places', group: 'go', label: 'Saved places', icon: ICONS.place, colour: HUES.place, look: 'filled', minzoom: 0, source: 'records', on: true,
		records: (world) => kind(world, 'place').filter((place) => !place.use)
	},
	{
		id: 'go', group: 'go', label: 'Events I go to', icon: ICONS.event, colour: HUES.event, look: 'filled', minzoom: 0, source: 'records', on: true,
		records: (world) => events(world, 'go'), days: span
	},
	{
		id: 'maybe', group: 'go', label: 'Events to decide', icon: ICONS.event, colour: HUES.event, look: 'dashed', minzoom: 0, source: 'records', on: true,
		records: (world) => events(world, 'maybe', ''), days: span
	},
	{
		id: 'not', group: 'go', label: 'Events I skip', icon: ICONS.event, colour: HUES.event, look: 'faint', minzoom: 5, source: 'records', on: false,
		records: (world) => events(world, 'not'), days: span
	},
	{
		id: 'stays', group: 'sleep', label: 'Hotels, huts and camps', icon: ICONS.bed, colour: HUES.stay, look: 'filled', minzoom: 0, source: 'records', on: true,
		records: (world) => kind(world, 'place').filter((place) => place.use === 'stay')
	},
	{
		id: 'hosts', group: 'sleep', label: 'People who host me', icon: ICONS.person, colour: HUES.person, look: 'filled', minzoom: 0, source: 'people', on: false,
		records: (world) => kind(world, 'person').filter((person) => person.status === 'yes')
	},
	{
		id: 'ask', group: 'sleep', label: 'People I could ask', icon: ICONS.person, colour: HUES.person, look: 'dashed', minzoom: 0, source: 'people', on: false,
		records: (world) => kind(world, 'person').filter((person) => person.status === 'ask')
	},
	{
		id: 'home', group: 'home', label: 'Home', icon: ICONS.home, colour: HUES.home, look: 'filled', minzoom: 0, source: 'records', on: true,
		records: (world) => kind(world, 'place').filter((place) => place.use === 'home'),
		tally: (world) => `${many(kind(world, 'room').length, 'room')}, ${many(kind(world, 'gear').filter((item) => item.status !== 'wishlist').length, 'thing')}`,
		none: 'No position. Save a place of the kind “home” to see a pin.'
	}
] as const satisfies Layer[];
export type LayerId = (typeof LAYERS)[number]['id'];
/** The narrow type of the list is only for the names. */
export const layers: readonly (Layer & { id: LayerId })[] = LAYERS;
export const layerOf = (id: LayerId) => layers.find((layer) => layer.id === id)!;
export const usual = () => new Set(layers.filter((layer) => layer.on).map((layer) => layer.id));

/** A hotel that I slept in is a stay first, then a visit, then a stop. */
const BEFORE: LayerId[] = ['home', 'hosts', 'ask', 'go', 'maybe', 'stays', 'visits', 'trips', 'plans', 'films', 'attended', 'not', 'places'];

/** A centre of a city or a rounded area. It is near the real spot, not on it. */
export const isApproximate = (node: ExploreNode) =>
	node.kind === 'footage' || node.kind === 'destination' || (node.kind === 'person' && node.detail.endsWith('Lives near here'));

const inYear = (layer: Layer, record: ExploreNode, world: World, year: string) =>
	!year || !layer.days || layer.days(record, world).some(([start, end]) => start.slice(0, 4) <= year && end.slice(0, 4) >= year);

export type Content = { layer: Layer & { id: LayerId }; records: ExploreNode[]; marks: Mark[]; missing: ExploreNode[] };
/** The records of a layer in this year, where they stand, and which have no position. */
export function contentOf(layer: Layer & { id: LayerId }, world: World, year = ''): Content {
	const records = layer.records(world).filter((record) => inYear(layer, record, world, year));
	const marks: Mark[] = [];
	const missing: ExploreNode[] = [];
	for (const record of records) {
		const own = layer.marks?.(record, world) ?? (located(record) ? [{ point: record, opens: record.id, label: record.label }] : []);
		if (own.length) marks.push(...own);
		else missing.push(record);
	}
	return { layer, records, marks, missing };
}

export type Drawn = Mark & { layer: Layer & { id: LayerId }; look: Look };
/** Each position once, in the first layer that shows it. */
export function drawn(contents: Content[]): Drawn[] {
	const found = new Map<string, Drawn>();
	for (const { layer, marks } of [...contents].sort((a, b) => BEFORE.indexOf(a.layer.id) - BEFORE.indexOf(b.layer.id)))
		for (const mark of marks) {
			if (found.has(mark.point.id)) continue;
			const look = layer.look === 'filled' && isApproximate(mark.point) ? 'dashed' : layer.look;
			found.set(mark.point.id, { ...mark, layer, look });
		}
	return [...found.values()];
}

/** The years with a trip, a film or an event, newest first. */
export function yearsOf(world: World): string[] {
	const found = new Set<string>();
	for (const layer of layers)
		if (layer.days && layer.source !== 'people')
			for (const record of layer.records(world)) for (const [start, end] of layer.days(record, world)) found.add(start.slice(0, 4)).add(end.slice(0, 4));
	return [...found].sort().reverse();
}
