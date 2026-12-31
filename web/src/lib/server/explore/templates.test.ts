import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { stack, stars } from '../../../../test/fixtures.js';
import { reach, survey, templatesOf, toolsOf } from '#lib/explore/reach.js';
import { SnapshotStore } from '../overview/snapshots.js';
import { technology } from './data.js';

let folder: string, store: SnapshotStore;
const put = (name: 'stack' | 'stars' | 'templates', data: object) => store.put(name, Buffer.from(JSON.stringify(data)));
const templates = (...rows: object[]) => put('templates', { schema_version: 1, generated: '2030-01-01T12:00:00', templates: rows });
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'templates-'));
	store = new SnapshotStore(folder);
	put('stack', stack);
	put('stars', stars);
});
afterEach(() => rmSync(folder, { recursive: true }));
const read = (every = true) => {
	const data = technology(store, { every });
	return { ...data, s: survey(data.nodes, data.links) };
};

test('without a list there are no templates and no problem', () => {
	const { nodes, ages } = read();
	expect(nodes.some((n) => n.kind === 'template')).toBe(false);
	expect(ages.some((a) => a.label === 'Templates')).toBe(false);
	templates();
	expect(read().nodes.some((n) => n.kind === 'template')).toBe(false);
});

test('a template has the tools of its source and its own list, and names what nobody knows', () => {
	templates({ name: 'Site starter', summary: 'A small site', source: 'own/auto', uses: ['Beta', 'brew:delta', 'Btea'], projects: ['clients/bakery'] });
	for (const every of [true, false]) {
		const { nodes, links, s } = read(every);
		// The page without every package still knows that delta exists.
		expect(nodes.find((n) => n.kind === 'template')).toMatchObject({ id: 'template:Site starter', detail: 'A small site', unknown: ['Btea'] });
		expect(toolsOf(s, 'template:Site starter').map((t) => t.node.label)).toEqual(every ? ['Alpha/UI', 'Beta', 'delta'] : ['Alpha/UI', 'Beta']);
		expect(links).toContainEqual(expect.objectContaining({ from: 'template:Site starter', to: 'project:own/auto', relation: 'keptIn' }));
		const ids = new Set(nodes.map((n) => n.id));
		expect(links.every((l) => ids.has(l.from) && ids.has(l.to))).toBe(true);
	}
});

test('a project that only the list names is a project of its folder, and the template speaks for its tools', () => {
	templates({ name: 'Site starter', uses: ['Beta'], projects: ['clients/bakery', 'own/auto'] });
	const { nodes, s } = read();
	expect(nodes.find((n) => n.id === 'project:clients/bakery')).toMatchObject({ label: 'bakery', group: 'Client work', detail: 'Not in the inventory' });
	const found = reach(s, 'technology:Beta', 1);
	expect(found.groups.map((g) => [g.title, ...g.entries.map((e) => [e.node.label, ...e.through.map((t) => t.label)])])).toEqual([['Client work', ['bakery', 'Site starter']], ['Templates', ['Site starter']], ['Devices', ['This Mac']]]);
	const [auto] = templatesOf(s, 'project:own/auto');
	expect([auto!.same, auto!.added.map((t) => t.node.label), auto!.missing.map((t) => t.node.label)]).toEqual([0, ['Alpha/UI'], ['Beta']]);
});

test('a mistake in the list is refused with its place, and the last list stays', () => {
	templates({ name: 'Site starter' });
	expect(() => templates({ name: 'A', project: ['own/auto'] })).toThrow('templates[0] has the unknown field "project"');
	expect(() => templates({ name: 'A' }, { name: 'A' })).toThrow('names the template "A" twice');
	expect(() => templates({ name: ' ' })).toThrow('templates[0].name is not a filled text');
	expect(read().nodes.filter((n) => n.kind === 'template')).toHaveLength(1);
});

test('a link names every version of a package in one project', () => {
	const copy = structuredClone(stars);
	copy.packages[0]!.uses.push({ by: 'own/auto', version: '2' }, { by: 'own/auto', version: '1.0.0' });
	put('stars', copy);
	expect(read().links.find((l) => l.from === 'project:own/auto' && l.to === 'package:npm:alpha')).toMatchObject({ version: '1.0.0, 2', label: 'Uses · 1.0.0, 2' });
});

test('the group that the Mac gives a project comes before its folder', () => {
	put('stars', { ...stars, groups: { 'own/auto': 'Collaboration', 'bakery/': 'Client work', mill: 'Personal & Home' } });
	templates({ name: 'Site starter', projects: ['bakery', 'bakery/shop', 'mill', 'pond'] });
	const group = (id: string) => read().nodes.find((n) => n.id === 'project:' + id)?.group;
	expect(['own/auto', 'bakery', 'bakery/shop', 'mill', 'pond'].map(group)).toEqual(['With others', 'Client work', 'Client work', 'My projects', 'Other projects']);
});
