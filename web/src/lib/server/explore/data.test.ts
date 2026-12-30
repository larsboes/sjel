import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import type { Database } from 'bun:sqlite';
import { bundle } from '../../../../test/fixtures.js';
import { migrate, openDatabase } from '../database.js';
import { importBundle, parseBundle } from '../records/import.js';
import { records } from '../records/migrations.js';
import { trips } from '../trips/migrations.js';
import { rooms } from '../rooms/migrations.js';
import { SnapshotStore } from '../overview/snapshots.js';
import { life } from './data.js';
import { changeLink } from './changes.js';

let db: Database, folder: string, store: SnapshotStore;
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'explore-'));
	store = new SnapshotStore(folder);
	db = openDatabase(':memory:');
	migrate(db, [records, trips, rooms]);
	const input = bundle();
	input.people.push({ ...input.people[0]!, id: 'p-second', source: 'Second.md', name: 'Second' });
	for (const person of input.people) Object.assign(person.fields, { company: 'Shared circle' });
	input.trips[0]!.links.push({ in: 'people', id: 'person-1', text: '[[Name]]' });
	importBundle(db, parseBundle(input), () => {});
});
afterEach(() => {
	db.close();
	rmSync(folder, { recursive: true });
});

test('people disappear from both ends of a connection and from edit history', () => {
	const all = life(db, store, true);
	const person = all.nodes.find((n) => n.kind === 'person')!;
	const place = all.nodes.find((n) => n.kind === 'place')!;
	const trip = all.nodes.find((n) => n.kind === 'trip')!;
	expect(all.links.some((e) => e.from === person.id)).toBe(true);
	expect(all.links.some((e) => e.to === person.id)).toBe(true);
	const first = { from: person.id, to: place.id, relation: 'meeting', revision: 0, active: true };
	expect(() => changeLink(db, life(db, store), 'demo', first)).toThrow('Choose');
	const result = changeLink(db, all, 'demo', first);
	changeLink(db, all, 'demo', { ...first, from: trip.id, to: person.id, relation: 'companion' });
	expect(() => changeLink(db, all, 'demo', first)).toThrow('changed');
	expect(all.nodes.some((n) => n.kind === 'circle')).toBe(true);
	expect(JSON.stringify(life(db, store))).not.toContain('Shared circle');
	expect(JSON.stringify(life(db, store))).not.toContain('person:');
	expect(life(db, store, true).links.some((e) => e.relation === 'meeting')).toBe(true);
	changeLink(db, all, 'demo', { ...first, active: false, ...result });
	expect(life(db, store, true).links.some((e) => e.relation === 'meeting')).toBe(false);
});

test('films sharing a point keep independent links, with no automatic trip assignment', () => {
	db.query("update places set fields = json_set(fields, '$.coordinates', '15.51 24.62')").run();
	const films = ['a', 'b'].map((id) => ({
		id,
		title: id,
		month: '2030-01',
		status: 'Project',
		points: [{ lat: 15.5, lon: 24.6 }]
	}));
	store.put('films', Buffer.from(JSON.stringify({ schema_version: 1, generated: '2030-01-01', films })));
	const data = life(db, store);
	expect(data.links.some((e) => e.relation === 'near' && e.from.startsWith('footage:') && e.to.startsWith('place:'))).toBe(true);
	expect(data.links.filter((e) => e.relation === 'footage')).toHaveLength(2);
	expect(data.links.filter((e) => e.relation === 'film')).toHaveLength(0);
	const place = data.nodes.find((n) => n.kind === 'place')!;
	changeLink(db, data, 'demo', { from: 'film:a', to: place.id, relation: 'film', active: true, revision: 0 });
	expect(life(db, store).links.find((e) => e.relation === 'film')?.label).toBe('Filmed here');
});

test('a saved place can be undone without changing the itinerary', () => {
	const data = life(db, store);
	const from = data.nodes.find(n => n.kind === 'trip')!.id;
	const to = data.nodes.find(n => n.kind === 'place')!.id;
	const edit = { from, to, relation: 'savedPlace', revision: 0, active: true };
	const result = changeLink(db, data, 'demo', edit);
	expect(life(db, store).links.some(e => e.relation === 'savedPlace')).toBe(true);
	expect(() => changeLink(db, data, 'demo', edit)).toThrow('changed');
	changeLink(db, data, 'demo', { ...edit, ...result, active: false });
	expect(life(db, store).links).toEqual(data.links);
});
