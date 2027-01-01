import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import type { Database } from 'bun:sqlite';
import { bundle, stack, stars } from '../../../../test/fixtures.js';
import { migrate, openDatabase } from '../database.js';
import { importBundle, parseBundle } from '../records/import.js';
import { records } from '../records/migrations.js';
import { trips } from '../trips/migrations.js';
import { rooms } from '../rooms/migrations.js';
import { SnapshotStore } from '../overview/snapshots.js';
import { journey } from '#lib/explore/journey.js';
import { createRecord, undoChange } from '../records/edit.js';
import { life, technology } from './data.js';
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

test('Reading links require confirmation and retain rejection and removal revisions on the Technology map', () => {
	store.put('stack', Buffer.from(JSON.stringify(stack)));
	store.put('stars', Buffer.from(JSON.stringify(stars)));
	const id = crypto.randomUUID();
	const created = createRecord(db, 'reading', 'demo', { id, name: 'Intro', text: '', values: { url: 'https://example.org/post' } });
	const graph = () => technology(store, { db });
	const edit = { from: 'reading:' + id, to: 'technology:Alpha/UI', relation: 'about', active: false, revision: 0 };
	const links = () => graph().links.filter((e) => e.from === edit.from);
	const hidden = changeLink(db, graph(), 'demo', edit);
	expect(links()).toHaveLength(0);
	const saved = changeLink(db, graph(), 'demo', { ...edit, ...hidden, active: true });
	expect(undoChange(db, 'demo', created.batch).kept).toBe(1);
	expect(links()).toHaveLength(1);
	expect(graph().edits).toContainEqual({ ...edit, ...saved, active: true });
	expect(() => changeLink(db, graph(), 'demo', edit)).toThrow('changed');
	changeLink(db, graph(), 'demo', { ...edit, ...saved });
	expect(links()).toHaveLength(0);
	expect(undoChange(db, 'demo', created.batch).undone).toBe(1);
});

test('Explore connects only open targets and never copies amounts', () => {
	for (const [index, status] of ['open', 'done', 'dropped'].entries()) {
		const id = '77777777-0000-4000-8000-00000000002' + index;
		createRecord(db, 'goals', 'demo', { id, name: status, text: '', values: { target_eur: '7654321.68', status } });
	}
	const graph = life(db, store);
	expect(graph.links.filter((link) => link.relation === 'funding')).toHaveLength(1);
	expect(graph.nodes.find((n) => n.kind === 'funding')?.href).toBe('/finance/investments#funding');
	expect(JSON.stringify(graph)).not.toContain('7654321');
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

test('film locations share areas without creating camera points, confirmed visits or trip links', () => {
	const bay = { id: 'a'.repeat(32), name: 'Glass Bay', lat: 3.14, lon: 12.99, source: 'event' };
	const hill = { id: 'b'.repeat(32), name: 'Stone Hill', lat: 3.16, lon: 13, source: 'landmark' };
	const films = ['a', 'b'].map((id) => ({
		id, title: id, month: '2030-01', status: 'Project', points: [],
		locations: id === 'a' ? [bay, hill] : [{ ...bay, source: 'notes' }]
	}));
	const save = () => store.put('films', Buffer.from(JSON.stringify({ schema_version: 1, generated: '2030-01-01', films })));
	save();
	const data = life(db, store);
	const area = 'destination:film-area-' + bay.id;
	expect(data.nodes.filter((n) => n.kind === 'destination')).toHaveLength(2);
	expect(data.nodes.find((n) => n.id === area)).toMatchObject({
		label: bay.name, lat: bay.lat, lon: bay.lon, detail: 'Approximate film location'
	});
	expect(data.links.filter((e) => e.from.startsWith('film:'))).toMatchObject([
		{ from: 'film:a', to: area, relation: 'destination', source: 'Film event' },
		{ from: 'film:a', relation: 'destination', source: 'Landmark' },
		{ from: 'film:b', to: area, relation: 'destination', source: 'Film notes' }
	]);
	for (const bad of [{ source: 'free text' }, { lat: 3.14159 }, { lon: 181 }]) {
		films[0]!.locations[0] = { ...bay, ...bad };
		expect(save).toThrow();
		expect(life(db, store).links).toEqual(data.links);
	}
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

test('events and people who can host me are on the map, and people only when they are asked for', () => {
	createRecord(db, 'events', 'demo', { id: '77777777-0000-4000-8000-000000000001', name: 'Concert', values: { verdict: 'go', day: '2030-01-02', coordinates: '3.1, 12.9' }, text: '' });
	db.query("update people set fields = json_set(fields, '$.can_host', 'yes', '$.home_base', '[[Glass Bay]]') where id = 'person-1'").run();
	const place = (id: string, name: string) => ({ id, name, lat: 3.14, lon: 12.99, level: 'city', country: 'XX', terms: [name.toLowerCase()] });
	const save = (destinations: object[]) => store.put('films', Buffer.from(JSON.stringify({ schema_version: 1, generated: '2030-01-01', films: [], destinations })));
	save([place('one', 'Glass Bay')]);
	const all = life(db, store, true);
	expect(all.nodes.find((n) => n.kind === 'event')).toMatchObject({ status: 'go', start: '2030-01-02', lat: 3.1, lon: 12.9, href: '/events/77777777-0000-4000-8000-000000000001' });
	expect(all.nodes.find((n) => n.id === 'person:person-1')).toMatchObject({ status: 'yes', lat: 3.14, lon: 12.99 });
	expect(JSON.stringify(life(db, store))).not.toContain('I can stay there');
	const hosts = journey(all.nodes, all.links, '', '', 'hosts', '').places.map((n) => n.id);
	expect(hosts).toEqual(['person:person-1']);
	// Two cities with the name would be a guess.
	save([place('one', 'Glass Bay'), place('two', 'Glass Bay')]);
	expect(life(db, store, true).nodes.find((n) => n.id === 'person:person-1')?.lat).toBeUndefined();
});
