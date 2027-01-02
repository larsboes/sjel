import { KINDS, LAYERS, RELATIONS, type Atlas, type Entity, type Layer, type Relation, type RelationKind, type Source } from './types.js';

const LAYER_ORDER = new Map<Layer, number>(LAYERS.map((l, i) => [l.id, i]));

/** Names of these kinds are column titles on the map, so they must fit. */
const SHORT = new Set(['area', 'project', 'machine', 'platform']);
const LONGEST_NAME = 26;
const LONGEST_SUMMARY = 140;

/** Problems that make the atlas wrong or unreadable. An empty list means it is fine. */
export function problems(atlas: Source): string[] {
	const out: string[] = [];
	const byId = new Map(atlas.entities.map((e) => [e.id, e]));
	const placed = new Set(atlas.relations.filter((r) => r.kind === 'runs-on').map((r) => r.from));
	for (const e of atlas.entities) {
		const say = (problem: string) => out.push(`${e.id}: ${problem}`);
		if (!/^[a-z]+:[a-z0-9][a-z0-9./-]*$/.test(e.id)) say('use lowercase letters, digits, ".", "/" and "-" in an id');
		if (!e.name) {
			say('no name, so no file defines it');
			continue;
		}
		if (SHORT.has(e.kind) && e.name.length > LONGEST_NAME) say(`name has ${e.name.length} characters, at most ${LONGEST_NAME}`);
		if (!e.summary) say('no summary');
		else if (e.summary.length > LONGEST_SUMMARY) say(`summary has ${e.summary.length} characters, at most ${LONGEST_SUMMARY}`);
		if (e.parent !== undefined && !byId.has(e.parent)) say(`unknown parent "${e.parent}"`);
		if (e.layer === 'run' && !placed.has(e.id)) say('say where it runs, with "runs-on"');
		const seen = new Set([e.id]);
		for (let p = e.parent; p; p = byId.get(p)?.parent) {
			if (seen.has(p)) {
				say('contains itself');
				break;
			}
			seen.add(p);
		}
	}
	for (const r of atlas.relations) {
		const name = `${r.from} ${r.kind} ${r.to}`;
		for (const end of [r.from, r.to]) if (!byId.has(end)) out.push(`${name}: unknown entity "${end}"`);
		if (r.from === r.to) out.push(`${name}: points to itself`);
		const base = byId.get(r.to)?.layer;
		if (r.kind === 'runs-on' && base && base !== 'machine') out.push(`${name}: only a machine or an outside service can run something`);
	}
	for (const f of atlas.flows) {
		if (f.steps.length < 2) out.push(`${f.id}: a story needs two steps`);
		for (const s of f.steps) if (!byId.has(s.at)) out.push(`${f.id}: unknown entity "${s.at}"`);
	}
	const boxes = atlas.overview?.columns.flatMap((c) => c.boxes) ?? [];
	const named = [...(atlas.overview?.columns.flatMap((c) => c.at ?? []) ?? []), ...boxes.flatMap((b) => b.of), ...(atlas.overview?.data.flatMap((d) => [d.home, d.from ?? []].flat()) ?? [])];
	for (const id of new Set(named)) if (!byId.get(id)?.name) out.push(`overview: unknown entity "${id}"`);
	const shown = boxes.flatMap((b) => b.of);
	for (const id of new Set(shown.filter((one, i) => shown.indexOf(one) !== i))) out.push(`overview: "${id}" is in two boxes`);
	for (const d of atlas.overview?.data ?? [])
		for (const id of [d.home, d.from ?? []].flat()) if (!shown.includes(id)) out.push(`overview: ${d.name} lives in "${id}", which has no box`);
	return out;
}

/** What can be shown: named entities, and relations and stories whose ends all exist. */
export function complete(source: Source): Atlas {
	const entities = source.entities.filter((e): e is Entity => Boolean(e.name));
	const ids = new Set(entities.map((e) => e.id));
	return {
		entities: entities.map((e) => (e.parent && !ids.has(e.parent) ? { ...e, parent: undefined } : e)),
		relations: source.relations.filter((r) => ids.has(r.from) && ids.has(r.to)),
		flows: source.flows.filter((f) => f.steps.every((s) => ids.has(s.at))),
		// `problems` has refused an overview that names something unknown.
		...(source.overview ? { overview: source.overview } : {})
	};
}

export interface RelationGroup {
	/** "Runs on", "Used by", … */
	title: string;
	items: {
		entity: Entity;
		label?: string;
		/** How the relation reads, in a group that mixes several kinds. */
		verb?: string;
	}[];
}

export interface Impact {
	/** Has no other place to run. */
	stops: Entity[];
	/** Goes on, but without something it needs. */
	loses: Entity[];
	/** Parts and projects that contain one of these. */
	around: Entity[];
}

/** Which end of a relation notices when the other end is gone. */
const NOTICES: Record<Exclude<RelationKind, 'runs-on'>, 'from' | 'to' | 'both'> = {
	uses: 'from',
	reads: 'from',
	writes: 'from',
	'sends-to': 'both',
	guards: 'to',
	'backs-up': 'to'
};

/** Lookups over one atlas. Build it once per atlas, not per click. */
export class AtlasIndex {
	readonly atlas: Atlas;
	readonly byId: ReadonlyMap<string, Entity>;
	readonly #children = new Map<string, Entity[]>();
	readonly #out = new Map<string, Relation[]>();
	readonly #in = new Map<string, Relation[]>();

	constructor(atlas: Atlas) {
		this.atlas = atlas;
		this.byId = new Map(atlas.entities.map((e) => [e.id, e]));
		const add = <T>(map: Map<string, T[]>, key: string, value: T) => {
			const list = map.get(key);
			if (list) list.push(value);
			else map.set(key, [value]);
		};
		for (const e of atlas.entities) if (e.parent) add(this.#children, e.parent, e);
		for (const r of atlas.relations) {
			add(this.#out, r.from, r);
			add(this.#in, r.to, r);
		}
	}

	get(id: string | null | undefined): Entity | undefined {
		return id ? this.byId.get(id) : undefined;
	}

	children(id: string): Entity[] {
		return this.#children.get(id) ?? [];
	}

	/** From the top of the hierarchy down to the entity itself. */
	path(id: string): Entity[] {
		const out: Entity[] = [];
		for (let e = this.get(id); e && !out.includes(e); e = this.get(e.parent)) out.unshift(e);
		return out;
	}

	/** The project that an entity belongs to, or the entity itself when it is one. */
	project(id: string): Entity | undefined {
		return this.path(id).find((e) => e.kind === 'project');
	}

	/** The entity and everything inside it, at any depth. */
	inside(id: string): Set<string> {
		const out = new Set<string>();
		const visit = (at: string) => {
			if (out.has(at)) return;
			out.add(at);
			for (const c of this.children(at)) visit(c.id);
		};
		if (this.byId.has(id)) visit(id);
		return out;
	}

	/** Machines and outside services that an entity runs on. */
	places(id: string): Entity[] {
		return this.#ends(this.#out.get(id), 'runs-on', 'to');
	}

	/** What runs on a machine or an outside service, in the order of the files. */
	runsHere(id: string): Entity[] {
		return this.#ends(this.#in.get(id), 'runs-on', 'from');
	}

	#ends(relations: Relation[] | undefined, kind: RelationKind, end: 'from' | 'to'): Entity[] {
		return (relations ?? []).filter((r) => r.kind === kind).flatMap((r) => this.byId.get(r[end]) ?? []);
	}

	/**
	 * What an entity has to do with others, by how it reads. For one with something inside, this is everything that
	 * crosses its border: a project uses what its parts use. The most used comes first. Containment is left out,
	 * because the map and the trail show it.
	 */
	relations(id: string): RelationGroup[] {
		const inside = this.inside(id);
		const out: RelationGroup[] = [];
		const add = (title: string, map: Map<string, Relation[]>, kind: RelationKind, mine: 'from' | 'to', other: 'from' | 'to') => {
			const found = new Map<string, Relation[]>();
			for (const at of inside) {
				for (const r of map.get(at) ?? []) {
					if (r.kind === kind && !inside.has(r[other])) found.set(r[other], [...(found.get(r[other]) ?? []), r]);
				}
			}
			const items = [...found]
				.sort((a, b) => b[1].length - a[1].length)
				.map(([to, all]) => ({ to, first: all[0]!, more: all.slice(1) }))
				.map(({ to, first, more }) => ({
					entity: this.byId.get(to)!,
					label: more.length ? `${more.length + 1} of its parts` : (first.label ?? (first[mine] === id ? undefined : this.byId.get(first[mine])!.name))
				}));
			if (items.length) out.push({ title, items });
		};
		for (const kind of Object.keys(RELATIONS) as RelationKind[]) {
			add(RELATIONS[kind].out, this.#out, kind, 'from', 'to');
			add(RELATIONS[kind].in, this.#in, kind, 'to', 'from');
		}
		return out;
	}

	/**
	 * The cut through all layers at one entity: what it is for (its parents), what is inside it, and what
	 * those things touch directly, each with the project it belongs to. It does not follow a neighbour's
	 * neighbours, because after two hops nearly everything is connected and the cut says nothing. For the
	 * same reason an area does not light up what other areas do with it.
	 */
	slice(id: string): Set<string> {
		const out = new Set(this.path(id).map((e) => e.id));
		const wide = this.get(id)?.kind === 'area';
		for (const at of this.inside(id)) {
			out.add(at);
			for (const r of this.#out.get(at) ?? []) for (const e of this.path(r.to)) out.add(e.id);
			if (!wide) for (const r of this.#in.get(at) ?? []) for (const e of this.path(r.from)) out.add(e.id);
		}
		return out;
	}

	/** What an entity consists of: parts and running things inside it, and the places where it all runs. */
	counts(id: string): { parts: number; running: number; places: number } {
		const inside = [...this.inside(id)].filter((i) => i !== id).map((i) => this.byId.get(i)!);
		const places = new Set([id, ...inside.map((e) => e.id)].flatMap((i) => this.places(i).map((p) => p.id)));
		return {
			// A group of parts is no part of its own.
			parts: inside.filter((e) => e.kind === 'part' && !this.children(e.id).some((c) => c.kind === 'part')).length,
			running: inside.filter((e) => e.layer === 'run').length,
			places: places.size
		};
	}

	/** What stops or loses something when this entity is gone. */
	impact(id: string): Impact {
		const gone = this.inside(id);
		const start = new Set(gone);
		// A set keeps its order and visits what is added on the way.
		for (const at of gone) {
			for (const thing of this.runsHere(at)) {
				// With a second place to run, it goes on there.
				if (this.places(thing.id).every((p) => gone.has(p.id))) for (const inner of this.inside(thing.id)) gone.add(inner);
			}
		}
		const loses = new Set<string>();
		for (const at of gone) {
			for (const thing of this.runsHere(at)) loses.add(thing.id);
			for (const r of this.#in.get(at) ?? []) if (r.kind !== 'runs-on' && NOTICES[r.kind] !== 'to') loses.add(r.from);
			for (const r of this.#out.get(at) ?? []) if (r.kind !== 'runs-on' && NOTICES[r.kind] !== 'from') loses.add(r.to);
		}
		const around = new Set<string>();
		for (const at of [...gone, ...loses]) {
			if (start.has(at)) continue;
			for (const e of this.path(at)) if (e.layer === 'project' || e.layer === 'part') around.add(e.id);
		}
		const list = (ids: Set<string>, ...without: Set<string>[]) =>
			[...ids].filter((i) => !without.some((w) => w.has(i))).map((i) => this.byId.get(i)!).sort(byLayer);
		// "GitHub loses something" says nothing about my things, so machines are never in the second list.
		for (const i of loses) if (this.byId.get(i)!.layer === 'machine') loses.delete(i);
		return { stops: list(gone, start), loses: list(loses, gone), around: list(around, gone, loses) };
	}
}

/** Layer from top to bottom, then name. */
export function byLayer(a: Entity, b: Entity): number {
	return LAYER_ORDER.get(a.layer)! - LAYER_ORDER.get(b.layer)! || a.name.localeCompare(b.name);
}

/** Lowercase, without accents and signs, so that "obsidian config" finds "obsidian-config". */
const plain = (s: string) =>
	s
		.normalize('NFD')
		.replace(/\p{M}/gu, '')
		.toLowerCase()
		.replace(/[^a-z0-9]+/g, ' ')
		.trim();

/** Entities that contain every word, the best name match first. */
export function find(atlas: Atlas, query: string, limit = 30): Entity[] {
	const q = plain(query);
	if (!q) return [];
	const words = q.split(' ');
	return atlas.entities
		.map((e) => {
			const name = plain(e.name);
			const text = [name, plain(e.summary), plain(KINDS[e.kind].label), ...(e.repos ?? []).map(plain)].join(' ');
			if (!words.every((w) => text.includes(w))) return null;
			const score = name === q ? 0 : name.startsWith(q) ? 1 : words.every((w) => name.includes(w)) ? 2 : 3;
			return { e, score };
		})
		.filter((x) => x !== null)
		.sort((a, b) => a.score - b.score || byLayer(a.e, b.e))
		.slice(0, limit)
		.map((x) => x.e);
}
