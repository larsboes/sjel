import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { around } from '#lib/atlas/data.js';
import { answers } from '../answers/migrations.js';
import { projects } from '../projects/migrations.js';
import { migrate, openDatabase } from '../database.js';
import { gear } from '../gear/migrations.js';
import { finance } from '../finance/migrations.js';
import { SnapshotStore } from '../overview/snapshots.js';
import { records } from '../records/migrations.js';
import { rooms } from '../rooms/migrations.js';
import { settings } from '../settings/migrations.js';
import { trips } from '../trips/migrations.js';
import { ABOUT, dataModel, ontologyHealth } from './data.js';

let folder: string;
const bytes = (value: unknown) => new TextEncoder().encode(JSON.stringify(value));
beforeEach(() => (folder = mkdtempSync(join(tmpdir(), 'sjel-atlas-'))));
afterEach(() => rmSync(folder, { recursive: true }));

test('an atlas with a mistake never replaces the last one', () => {
	const store = new SnapshotStore(folder);
	const put = (...contents: string[]) =>
		store.put('atlas', bytes({ schema_version: 1, generated: '2030-01-01T00:00:00', files: contents.map((content, i) => ({ name: `${i}.yaml`, content })) }));
	put('things: [{ id: project:den, name: Den, summary: Old }]', 'things: [{ id: project:den, summary: New }]');
	expect(() => put('things: [{ id: project:den, colour: Den }]')).toThrow('0.yaml: project:den: unknown field "colour"');
	expect(() => put('things: [{ id: project:den, name: Den }]')).toThrow('project:den: no summary');
	expect(() => put('things: [')).toThrow('The atlas has a mistake.');
	expect(store.get('atlas')).toMatchObject({ state: 'ok', data: { files: { entities: [{ id: 'project:den', name: 'Den', summary: 'New' }] } } });
});

test('the data view describes every table of the app and invents none', () => {
	const db = openDatabase(join(folder, 'sjel.sqlite'));
	migrate(db, [records, trips, gear, rooms, settings, answers, projects, finance]);
	const real = db.query<{ name: string }, []>("select name from sqlite_schema where type = 'table' and name <> 'migrations'").all();
	expect(Object.values(ABOUT).flatMap((t) => Object.keys(t)).sort()).toEqual(real.map((r) => r.name).sort());

	const model = dataModel(db);
	const names = new Set(model.tables.map((t) => t.id));
	for (const link of model.links) {
		const from = model.tables.find((t) => t.id === link.from)!;
		const fields = new Set([...from.fields, ...from.inside].map((f) => f.name));
		expect([link, names.has(link.to), link.via.split(', ').every((f) => fields.has(f))]).toEqual([link, true, true]);
	}
	expect(model.links).toContainEqual({ from: 'trip_stops', to: 'trip_days', via: 'trip_id, day_position', enforced: true });
	expect(model.links).toContainEqual({ from: 'finance_scenario_events', to: 'finance_scenarios', via: 'scenario', enforced: true });
	expect([...around(model, 'places').near].sort()).toEqual(['record_changes', 'trip_stops']);
	expect(model.tables.find((t) => t.id === 'items')).toMatchObject({ owner: 'vault', rows: 0, latestChange: null });
	db.query(`insert into tasks (id, source, name, fields, text, links, extra, hash, imported_at) values ('t1', 't1', 'Task 1', '{"goal":"missing-goal"}', '', '[]', '{}', 'h1', '')`).run();
	db.query(`insert into items (id, source, name, fields, text, links, extra, hash, imported_at) values ('i1', 'i1', 'Item 1', '{"status":"owned"}', '', '[]', '{}', 'h2', '')`).run();
	expect(ontologyHealth(db)).toEqual({
		brokenLinks: 1,
		itemsWithoutRoom: 1,
		brokenByKind: { task: 1 },
		brokenRefs: [{ kind: 'task', id: 't1', name: 'Task 1', field: 'goal', missingId: 'missing-goal', href: '/tasks/t1' }],
		itemsMissingRoom: [{ id: 'i1', name: 'Item 1', href: '/gear/i1' }]
	});
	db.close();
});
