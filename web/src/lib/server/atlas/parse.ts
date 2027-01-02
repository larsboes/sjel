import { YAML } from 'bun';
import { PROBES } from '#lib/atlas/live.js';
import { KINDS, RELATIONS, type Entity, type Kind, type Relation, type RelationKind, type Source } from '#lib/atlas/types.js';

const GITHUB = 'https://github.com/larsboes';

/** "sjel:web/README.md" is a file in one of my public repositories. A full address stays as it is. */
export function address(source: string): string {
	const file = /^([a-z0-9._-]+):(?!\/\/)(.*)$/i.exec(source);
	if (!file) return source;
	return file[2] ? `${GITHUB}/${file[1]}/blob/main/${file[2]}` : `${GITHUB}/${file[1]}`;
}

/** The kind of an id, or undefined when the word before the colon is not one. */
export function kindOf(id: string): Kind | undefined {
	const word = id.split(':')[0]!;
	return Object.hasOwn(KINDS, word) && id.length > word.length + 1 ? (word as Kind) : undefined;
}

const TEXTS = ['name', 'summary', 'detail', 'source', 'page'] as const;
const FIELDS = new Set<string>(['id', 'in', 'has', 'repos', 'past', 'live', ...TEXTS, ...Object.keys(RELATIONS)]);

/**
 * Reads one file of the atlas. Its format, with an example: web/README.md, section "Atlas".
 *
 * - `has` nests the things inside a thing, so an entity needs `in` only when its parent is in another file.
 * - A relation is an id, a list of ids, or a map from id to a label.
 *
 * Throws with the file name and the id, so that a typing mistake says where it is.
 */
export function read(text: string, file: string): Source {
	const out: Source = { entities: [], relations: [], flows: [] };
	const fail = (id: unknown, problem: string): never => {
		throw new Error(`${file}: ${typeof id === 'string' ? id : 'an entry without an id'}: ${problem}`);
	};
	const list = (value: unknown, id: unknown, field: string): unknown[] => {
		if (value === undefined || value === null) return [];
		return Array.isArray(value) ? value : fail(id, `"${field}" must be a list`);
	};

	const visit = (raw: any, parent?: string) => {
		const kind = typeof raw?.id === 'string' ? kindOf(raw.id) : undefined;
		if (!kind) return fail(raw?.id, `an id is "<kind>:<name>", with one of ${Object.keys(KINDS).join(', ')}`);
		const id: string = raw.id;
		for (const key of Object.keys(raw)) if (!FIELDS.has(key)) fail(id, `unknown field "${key}"`);

		const entity: Source['entities'][number] = { id, kind, layer: KINDS[kind].layer };
		for (const key of TEXTS) {
			if (raw[key] === undefined) continue;
			if (typeof raw[key] !== 'string') fail(id, `"${key}" must be text`);
			entity[key] = key === 'source' ? address(raw[key]) : raw[key].trim();
		}
		const up = raw.in ?? parent;
		if (up) entity.parent = up;
		if (raw.repos) entity.repos = list(raw.repos, id, 'repos') as string[];
		if (raw.past) entity.past = true;
		if (raw.live) {
			entity.live = typeof raw.live === 'string' ? [raw.live] : (list(raw.live, id, 'live') as string[]);
			for (const probe of entity.live) if (!/^(here|[a-z]+:.+)$/.test(probe) || !Object.hasOwn(PROBES, probe.split(':')[0]!)) fail(id, `"live" is one of ${Object.keys(PROBES).join(', ')}, with a name after a colon`);
		}
		out.entities.push(entity);

		for (const relation of Object.keys(RELATIONS) as RelationKind[]) {
			const value = raw[relation];
			if (!value) continue;
			const ends: [string, string?][] =
				typeof value === 'string'
					? [[value]]
					: Array.isArray(value)
						? value.map((to) => [to])
						: Object.entries(value as Record<string, string>);
			for (const [to, label] of ends) out.relations.push({ from: id, to, kind: relation, ...(label ? { label } : {}) });
		}
		for (const inner of list(raw.has, id, 'has')) visit(inner, id);
	};

	const data = (YAML.parse(text) ?? {}) as Record<string, any>;
	for (const key of Object.keys(data)) if (!['things', 'flows'].includes(key)) fail(key, 'use "things" and "flows"');
	for (const thing of list(data.things, file, 'things')) visit(thing);
	for (const flow of list(data.flows, file, 'flows') as Source['flows']) {
		if (!flow.id || !flow.title || !flow.question) fail(flow.id, 'a flow needs an id, a title and a question');
		out.flows.push({ ...flow, steps: list(flow.steps, flow.id, 'steps') as Source['flows'][number]['steps'] });
	}
	return out;
}

/** Puts files together. A later file adds to an earlier one, and its texts win. */
export function combine(...sources: Source[]): Source {
	const things = new Map<string, Source['entities'][number]>();
	const relations = new Map<string, Relation>();
	const flows = new Map<string, Source['flows'][number]>();
	for (const source of sources) {
		for (const e of source.entities) things.set(e.id, { ...things.get(e.id), ...e });
		for (const r of source.relations) relations.set(`${r.from} ${r.kind} ${r.to}`, r);
		for (const f of source.flows) flows.set(f.id, f);
	}
	return { entities: [...things.values()] as Entity[], relations: [...relations.values()], flows: [...flows.values()] };
}
