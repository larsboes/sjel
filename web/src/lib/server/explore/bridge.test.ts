import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join as path } from 'node:path';
import { pathBetween } from '#lib/explore/graph.js';
import { join } from '#lib/explore/ontology.js';
import { stack, stars } from '../../../../test/fixtures.js';
import { migrate, openDatabase } from '../database.js';
import { SnapshotStore } from '../overview/snapshots.js';
import { createRecord } from '../records/edit.js';
import { projects } from '../projects/migrations.js';
import { records } from '../records/migrations.js';
import { rooms } from '../rooms/migrations.js';
import { trips } from '../trips/migrations.js';
import { bridge } from './bridge.js';
import { life, technology } from './data.js';

let folder: string, store: SnapshotStore, db: ReturnType<typeof openDatabase>;
const GOAL = '55555555-0000-4000-8000-000000000001';
beforeEach(() => {
	folder = mkdtempSync(path(tmpdir(), 'bridge-'));
	store = new SnapshotStore(folder);
	db = openDatabase(':memory:');
	migrate(db, [records, trips, rooms, projects]);
	const put = (name: 'stack' | 'stars' | 'tasks' | 'notes', data: object) => store.put(name, Buffer.from(JSON.stringify(data)));
	put('stack', stack);
	put('stars', stars);
	put('tasks', { schema_version: 1, generated: '2026-01-02T12:00:00+01:00', tasks: [
		{ path: 'Projects/Auto/Tasks/Update alpha.md', priority: 1, due: null, doing: false },
		{ path: 'Projects/Garden/Tasks/Sow.md', priority: 2, due: null, doing: false }
	] });
	const note = (id: string) => ({ id, vault: 'Demo', status: 'active', priority: null, next: '', summary: '', body: '' });
	put('notes', { schema_version: 1, generated: '2026-01-02T12:00:00+01:00', notes: [note('Projects/Garden/Garden')] });
	createRecord(db, 'goals', 'demo', { id: GOAL, name: 'Ship it', values: { area: 'work', links: ['/projects/plan/Projects/Garden/Garden'] }, text: '' });
	createRecord(db, 'tasks', 'demo', { id: '66666666-0000-4000-8000-000000000001', name: 'Release', values: { goal: GOAL, project: 'AUTO' }, text: '' });
});
afterEach(() => {
	db.close();
	rmSync(folder, { recursive: true });
});
const graph = (scope: 'Life' | 'Technology' | 'All') => {
	const [mine, tools] = [life(db, store), technology(store)];
	return join(mine, tools, bridge(mine, tools, store), scope);
};

test('a path leads from a finding over its package, the project and a task to the goal', () => {
	const { nodes, links } = graph('All');
	expect(pathBetween(links, 'finding:GHSA-alpha', 'goal:' + GOAL)).toEqual(['finding:GHSA-alpha', 'project:own/auto', 'task:66666666-0000-4000-8000-000000000001', 'goal:' + GOAL]);
	const ends = (id: string) => links.filter((l) => l.from === id).map((l) => l.to);
	expect(ends('finding:GHSA-alpha').sort()).toEqual(['package:npm:alpha', 'project:own/auto']);
	expect(ends('task:note:Projects/Auto/Tasks/Update alpha.md')).toEqual(['project:own/auto']);
	// The names of one project are one record, with what the inventory knows about it.
	expect(nodes.filter((n) => n.kind === 'project').map((n) => n.id).sort()).toEqual(['project:Projects/Garden/Garden', 'project:own/auto']);
	expect(nodes.find((n) => n.id === 'project:own/auto')).toMatchObject({ findings: 1, urgent: true });
	expect(ends('task:note:Projects/Garden/Tasks/Sow.md')).toEqual(['project:Projects/Garden/Garden']);
	expect(new Set(nodes.map((n) => n.id)).size).toBe(nodes.length);
});

test('each scope has only its own records, and a project of both is in both', () => {
	const kinds = (scope: 'Life' | 'Technology') => [...new Set(graph(scope).nodes.map((n) => n.kind))].sort();
	expect(kinds('Life')).toEqual(['goal', 'project', 'task']);
	expect(kinds('Technology')).toEqual(['finding', 'mac', 'package', 'project', 'technology']);
	expect(graph('Life').nodes.some((n) => n.id === 'project:own/auto')).toBe(true);
	for (const scope of ['Life', 'Technology', 'All'] as const) {
		const { nodes, links } = graph(scope);
		const ids = new Set(nodes.map((n) => n.id));
		expect(links.every((l) => ids.has(l.from) && ids.has(l.to))).toBe(true);
	}
});

test('packages without a finding come only when somebody asks for them', () => {
	const packages = (options?: Parameters<typeof technology>[1]) => technology(store, options).nodes.filter((n) => n.kind === 'package').map((n) => n.id);
	expect(packages()).toEqual(['package:npm:alpha']);
	expect(packages({ keep: 'package:brew:delta' })).toHaveLength(2);
	expect(packages({ every: true })).toHaveLength(2);
});

test('two repositories with one name are not mixed', () => {
	const tools = technology(store);
	const twin = { ...tools, nodes: [...tools.nodes, { id: 'project:clients/auto', kind: 'project', label: 'auto', detail: '' }] };
	expect(bridge(life(db, store), twin, store, db).same['project:AUTO']).toBeUndefined();
});

test('a note joins no repository that its own page leaves out', () => {
	const note = (id: string) => ({ id, vault: 'Demo', status: 'active', priority: null, next: '', summary: '', body: '' });
	const put = (name: 'notes' | 'activity', data: object) => store.put(name, Buffer.from(JSON.stringify({ schema_version: 1, generated: '2026-01-02T12:00:00+01:00', ...data })));
	put('notes', { notes: [note('Projects/Bakery/Auto/Auto')] });
	const joined = () => {
		const mine = life(db, store);
		const node = { id: 'project:Projects/Bakery/Auto/Auto', kind: 'project' as const, label: 'Auto', detail: '' };
		return bridge({ ...mine, nodes: [...mine.nodes, node] }, technology(store), store, db).same[node.id];
	};
	expect(joined()).toBe('project:own/auto');
	// Now the folder around the note is a client, and a client never leads to a repository of somebody else.
	put('activity', { problems: [], jobs: [], nodes: [], repos: [{ path: 'clients/bakery', branch: 'main', commit: null, changed: 0, ahead: 0, agents: [], checks: null, release: null }] });
	expect(joined()).toBeUndefined();
});

test('explicit project repository link wins and unlinked project records do not join by name', () => {
	createRecord(db, 'projects', 'demo', {
		id: '77777777-0000-4000-8000-000000000001',
		name: 'Renamed tool',
		values: { status: 'open', repository: 'own/auto' },
		text: ''
	});
	createRecord(db, 'projects', 'demo', {
		id: '77777777-0000-4000-8000-000000000002',
		name: 'Auto',
		values: { status: 'open' },
		text: ''
	});
	const [mine, tools] = [life(db, store), technology(store)];
	const result = bridge(mine, tools, store, db);
	expect(result.same['project:Renamed tool']).toBe('project:own/auto');
	expect(result.same['project:Auto']).toBeUndefined();
});
