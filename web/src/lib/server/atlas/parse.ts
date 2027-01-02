import { YAML } from 'bun';
import { PROBES } from '#lib/atlas/live.js';
import { KINDS, RELATIONS, type Entity, type Kind, type Overview, type Relation, type RelationKind, type Source } from '#lib/atlas/types.js';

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

type Fail = (id: unknown, problem: string) => never;
const slug = (name: string) => name.toLowerCase().replace(/[^a-z0-9]+/g, '-');

/** The columns of boxes and the kinds of data. */
function readOverview(raw: any, fail: Fail): Overview {
	const where = 'overview';
	const known = (value: any, fields: string[], name: string) => {
		if (!value || typeof value !== 'object' || Array.isArray(value)) return fail(where, `${name} must have fields`);
		for (const key of Object.keys(value)) if (!fields.includes(key)) fail(where, `unknown field "${key}" in ${name}`);
	};
	const texts = (value: unknown, name: string): string[] =>
		Array.isArray(value) && value.every((one) => typeof one === 'string') ? value : fail(where, `${name} must be a list of names`);
	known(raw, ['columns', 'data'], 'the overview');
	if (!Array.isArray(raw.columns) || !Array.isArray(raw.data)) fail(where, 'it needs the lists "columns" and "data"');
	return {
		columns: raw.columns.map((column: any) => {
			known(column, ['title', 'at', 'things'], 'a column');
			if (!column.title && !column.at) fail(where, 'a column needs "title" or "at"');
			if (!Array.isArray(column.things)) fail(where, 'a column needs the list "things"');
			return {
				...(column.title ? { title: String(column.title) } : {}),
				...(column.at ? { at: String(column.at) } : {}),
				boxes: column.things.map((box: any) => {
					if (typeof box === 'string') return { id: box, of: [box] };
					known(box, ['name', 'summary', 'of'], 'a box');
					if (!box.name || !box.summary) fail(where, 'a box for several things needs "name" and "summary"');
					return { id: `group:${slug(String(box.name))}`, name: String(box.name), summary: String(box.summary).trim(), of: texts(box.of, `"of" of ${box.name}`) };
				})
			};
		}),
		data: raw.data.map((kind: any) => {
			known(kind, ['name', 'home', 'from', 'next', 'page', 'tables'], 'a kind of data');
			if (!kind.name || !kind.home) fail(where, 'a kind of data needs "name" and "home"');
			if (Boolean(kind.from) !== Boolean(kind.next)) fail(where, `${kind.name}: "from" and "next" belong together`);
			const { name, home, from, next, page } = kind as Record<string, string>;
			return { name: name!, home: home!, ...(from ? { from, next: next! } : {}), ...(page ? { page } : {}), tables: kind.tables ? texts(kind.tables, `"tables" of ${name}`) : [] };
		})
	};
}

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
	const fail: Fail = (id, problem) => {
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
	for (const key of Object.keys(data)) if (!['things', 'flows', 'overview'].includes(key)) fail(key, 'use "things", "flows" and "overview"');
	for (const thing of list(data.things, file, 'things')) visit(thing);
	for (const flow of list(data.flows, file, 'flows') as Source['flows']) {
		if (!flow.id || !flow.title || !flow.question) fail(flow.id, 'a flow needs an id, a title and a question');
		out.flows.push({ ...flow, steps: list(flow.steps, flow.id, 'steps') as Source['flows'][number]['steps'] });
	}
	if (data.overview) out.overview = readOverview(data.overview, fail);
	return out;
}

/** Puts files together. A later file adds to an earlier one, and its texts win. The last overview replaces the others. */
export function combine(...sources: Source[]): Source {
	const things = new Map<string, Source['entities'][number]>();
	const relations = new Map<string, Relation>();
	const flows = new Map<string, Source['flows'][number]>();
	for (const source of sources) {
		for (const e of source.entities) things.set(e.id, { ...things.get(e.id), ...e });
		for (const r of source.relations) relations.set(`${r.from} ${r.kind} ${r.to}`, r);
		for (const f of source.flows) flows.set(f.id, f);
	}
	const overview = sources.findLast((source) => source.overview)?.overview;
	return { entities: [...things.values()] as Entity[], relations: [...relations.values()], flows: [...flows.values()], ...(overview ? { overview } : {}) };
}
