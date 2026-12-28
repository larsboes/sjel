/** What the page shows for one address. Pure, so that every state can be tested without a browser. */
import type { AtlasIndex, Impact, RelationGroup } from './model.js';
import { KINDS, type Entity, type Flow } from './types.js';

/** What the address says. A story excludes the other two. */
export interface Place {
	/** The thing that is selected. */
	at?: string;
	/** The thing that is imagined to be off. */
	off?: string;
	story?: string;
	/** Counts from 1. */
	step?: number;
}

export function readPlace(params: Pick<URLSearchParams, 'get'>): Place {
	const story = params.get('story');
	if (story) return { story, step: Math.max(1, Math.trunc(Number(params.get('step'))) || 1) };
	const [at, off] = [params.get('at'), params.get('off')];
	return { ...(off ? { off } : {}), ...(at ? { at } : {}) };
}

/** The address of a place. Ids hold only characters that need no escape, so it stays readable. */
export function href({ at, off, story, step }: Place): string {
	const query = story
		? [`story=${story}`, `step=${step ?? 1}`]
		: [off && `off=${off}`, at && at !== off && `at=${at}`].filter(Boolean);
	return query.length ? `/atlas?${query.join('&')}` : '/atlas';
}

/** One level up: out of a story, out of a what-if, or to what contains the thing. Null at the top. */
export function up(place: Place, index: AtlasIndex): Place | null {
	if (place.story) return {};
	if (place.off) return place.at && place.at !== place.off ? { off: place.off } : { at: place.off };
	if (!place.at) return null;
	const parent = index.get(place.at)?.parent;
	return parent ? { at: parent } : {};
}

/** `off`: imagined to be off. `around`: contains something that stops or loses something. */
export type Mark = 'off' | 'stops' | 'loses' | 'around';

/** Names in one of the two inner layers, in one row for the thing that they belong to. */
export interface Strip {
	id: string;
	title: string;
	items: Entity[];
}

export interface View {
	mode: 'rest' | 'thing' | 'off' | 'story';
	at: Entity | null;
	off: { entity: Entity; impact: Impact } | null;
	story: { flow: Flow; step: number } | null;
	/** The one thing that everything else is shown for. */
	strong: Entity | null;
	/** Everything that has to do with it. Null when everything looks the same. */
	lit: ReadonlySet<string> | null;
	/** The lit things that are only connected to it and not a part of it, above it or below it. */
	near: ReadonlySet<string>;
	marks: ReadonlyMap<string, Mark>;
	/** Steps of the story at each thing. */
	numbers: ReadonlyMap<string, number[]>;
	/** The inner layers. Null at rest: then they hold shapes without names. */
	parts: Strip[] | null;
	running: Strip[] | null;
	/** The address names something that does not exist. */
	lost: boolean;
}

const isPart = (e: Entity) => e.kind === 'part';

/** Each level from the project down to the thing, so that the way in stays visible. */
function levels(index: AtlasIndex, id: string): Strip[] {
	return index
		.path(id)
		.filter((e) => e.kind === 'project' || isPart(e))
		.map((e) => ({ id: e.id, title: e.name, items: index.children(e.id).filter(isPart) }))
		.filter((row) => row.items.length);
}

/** The deepest parts among these things, by project, in the order of the files. */
function partsOf(index: AtlasIndex, ids: ReadonlySet<string>): Strip[] {
	const rows = new Map<string, Strip>();
	for (const e of index.atlas.entities) {
		if (!isPart(e) || !ids.has(e.id)) continue;
		if (index.children(e.id).some((c) => isPart(c) && ids.has(c.id))) continue;
		const owner = index.project(e.id);
		if (!owner) continue;
		const row = rows.get(owner.id) ?? { id: owner.id, title: owner.name, items: [] };
		row.items.push(e);
		rows.set(owner.id, row);
	}
	return [...rows.values()];
}

/** What runs, by machine. One that runs in several places is only named where the cut goes through. */
function runningOf(index: AtlasIndex, ids: ReadonlySet<string>): Strip[] {
	const rows: Strip[] = [];
	for (const place of index.atlas.entities) {
		if (place.layer !== 'machine') continue;
		const items = index
			.runsHere(place.id)
			.filter((e) => e.layer === 'run' && ids.has(e.id) && (ids.has(place.id) || !index.places(e.id).some((p) => ids.has(p.id))));
		if (items.length) rows.push({ id: place.id, title: place.name, items });
	}
	return rows;
}

const REST: View = {
	mode: 'rest',
	...{ at: null, off: null, story: null, strong: null, lit: null, parts: null, running: null },
	near: new Set(),
	marks: new Map(),
	numbers: new Map(),
	lost: false
};

export function view(index: AtlasIndex, place: Place): View {
	if (place.story) {
		const flow = index.atlas.flows.find((f) => f.id === place.story);
		if (!flow) return { ...REST, lost: true };
		const numbers = new Map<string, number[]>();
		flow.steps.forEach((s, i) => numbers.set(s.at, [...(numbers.get(s.at) ?? []), i + 1]));
		const lit = new Set(flow.steps.flatMap((s) => index.path(s.at).map((e) => e.id)));
		const step = Math.min(place.step ?? 1, flow.steps.length);
		return {
			...REST,
			mode: 'story',
			story: { flow, step },
			strong: index.get(flow.steps[step - 1]!.at)!,
			...{ lit, numbers, parts: partsOf(index, lit), running: runningOf(index, lit) }
		};
	}

	const at = index.get(place.at) ?? null;
	if (place.off) {
		const entity = index.get(place.off);
		if (!entity) return { ...REST, lost: true };
		const impact = index.impact(entity.id);
		const marks = new Map<string, Mark>();
		for (const e of impact.around) marks.set(e.id, 'around');
		for (const e of impact.loses) marks.set(e.id, 'loses');
		for (const e of impact.stops) marks.set(e.id, 'stops');
		for (const i of index.inside(entity.id)) marks.set(i, 'off');
		const lit = new Set(marks.keys());
		return {
			...REST,
			mode: 'off',
			...{ at, off: { entity, impact }, strong: at ?? entity, lit, marks },
			...{ parts: partsOf(index, lit), running: runningOf(index, lit), lost: Boolean(place.at) && !at }
		};
	}

	if (!place.at) return REST;
	if (!at) return { ...REST, lost: true };
	const lit = index.slice(at.id);
	const parts =
		at.kind === 'project' || isPart(at)
			? levels(index, at.id)
			: at.kind === 'area'
				? index.children(at.id).flatMap((p) => levels(index, p.id))
				: partsOf(index, lit);
	const inside = [...index.inside(at.id)];
	const own = new Set([...index.path(at.id).map((e) => e.id), ...inside]);
	for (const i of inside) for (const p of index.places(i)) own.add(p.id);
	for (const e of index.runsHere(at.id)) for (const o of index.path(e.id)) own.add(o.id);
	const near = new Set([...lit].filter((i) => !own.has(i)));
	return { ...REST, mode: 'thing', at, strong: at, lit, near, parts, running: runningOf(index, lit) };
}

/** These things by the project that they belong to. The ones without a project come last, by their kind. */
export function byOwner(index: AtlasIndex, things: Entity[]): Strip[] {
	const rows = new Map<string, Strip>();
	const owned = things.map((e) => ({ e, owner: index.project(e.id) }));
	for (const { e, owner } of owned.sort((a, b) => Number(!a.owner) - Number(!b.owner))) {
		const id = owner?.id ?? e.kind;
		const row = rows.get(id) ?? { id, title: owner?.name ?? KINDS[e.kind].label, items: [] };
		row.items.push(e);
		rows.set(id, row);
	}
	return [...rows.values()];
}

/** The upper half of the map: one column per area, and a last one (null) for projects without an area. */
export function areaColumns(index: AtlasIndex): { area: Entity | null; projects: Entity[] }[] {
	const { entities } = index.atlas;
	const projects = entities.filter((e) => e.kind === 'project');
	const columns = entities
		.filter((e) => e.kind === 'area')
		.map((area) => ({ area: area as Entity | null, projects: projects.filter((p) => p.parent === area.id) }));
	const loose = projects.filter((p) => !p.parent);
	return loose.length ? [...columns, { area: null, projects: loose }] : columns;
}

/** The lower half: one column per machine that runs something. Everything else in the last layer is elsewhere. */
export function machineColumns(index: AtlasIndex): { machines: Entity[]; elsewhere: Entity[] } {
	const places = index.atlas.entities.filter((e) => e.layer === 'machine');
	const own = (e: Entity) => e.kind === 'machine' && index.runsHere(e.id).length > 0;
	return { machines: places.filter(own), elsewhere: places.filter((e) => !own(e)) };
}

/** The relations of a thing. When there are many kinds, the rare ones share one group. */
export function connections(index: AtlasIndex, id: string): RelationGroup[] {
	const all = index.relations(id);
	const usual = all.filter((g) => ['Runs on', 'Runs here', 'Uses', 'Used by'].includes(g.title));
	const rare = all.filter((g) => !usual.includes(g));
	if (all.length <= 5 || rare.length < 2) return all;
	return [...usual, { title: 'Other connections', items: rare.flatMap((g) => g.items.map((i) => ({ ...i, verb: g.title }))) }];
}

/** "1 thing", "3 things". */
export const count = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;

/** What the what-if means, in one line. */
export function offSentence(entity: Entity, { stops, loses }: Impact): string {
	if (!stops.length && !loses.length) return `${entity.name} is off: everything else goes on.`;
	const parts = [
		stops.length ? `${count(stops.length, 'thing')} ${stops.length === 1 ? 'stops' : 'stop'}` : 'nothing stops',
		loses.length ? `${count(loses.length, 'thing')} ${loses.length === 1 ? 'loses' : 'lose'} something` : ''
	];
	return `${entity.name} is off: ${parts.filter(Boolean).join(', ')}.`;
}

/** What a thing consists of, in one line. Empty for one without parts that runs nothing. */
export function countsText(index: AtlasIndex, e: Entity): string {
	if (e.layer === 'machine') {
		const n = index.runsHere(e.id).length;
		return n ? `${count(n, 'thing')} ${n === 1 ? 'runs' : 'run'} here` : '';
	}
	const { parts, running, places } = index.counts(e.id);
	const where = places ? ` in ${count(places, 'place')}` : '';
	return [parts && count(parts, 'part'), running && `${count(running, 'thing')} running${where}`].filter(Boolean).join(', ');
}
