import type { Database } from 'bun:sqlite';
import { beforeEach, expect, test } from 'bun:test';
import { join } from 'node:path';
import { RequestError } from '../body.js';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { backupDatabase, migrate, openDatabase } from '../database.js';
import { importBundle, parseBundle } from '../records/import.js';
import { records } from '../records/migrations.js';
import { decodeCopy } from '#lib/trips/offline.js';
import { blankItem, blankOption, type Operation } from '#lib/trips/model.js';
import { trips } from './migrations.js';
import { bookingTrips, changePacking, changeTrip, createTrip, currentTrip, deletedTrips, deleteTrip, listRevisions, listTrips, offlineCopy, ownParts, previewChange, readOriginal, readTrip, refuseAppTrips, restoreTrip, undeleteTrip } from './service.js';
import { parseChange, parseCreate, parsePackingChange, parseRestore } from './shapes.js';
import { gearChoices } from './gear.js';
import { searchPlaces } from './vault.js';
import { createRecord } from '../records/edit.js';
import { outfitPreview, storedAt } from './preparation.js';

const sample = await Bun.file(join(import.meta.dir, '../../../../../records-export/sample.json')).json();
const TRIP = '0071db6a-a331-5ad9-883a-e0a37b4c34ae';
const MUSEUM = 'bdedfdd8-2357-5768-a499-291b7d081e47';
const LAMP = '00000000-0000-4000-8000-000000000001';

let db: Database;
beforeEach(() => {
	db = openDatabase(':memory:');
	migrate(db, [records, trips]);
	importBundle(db, parseBundle(sample), () => {});
});
const takeOver = () => db.run("update record_owners set owner = 'app' where kind = 'trips'");
const rename = (title: string): Operation[] => [{ type: 'update_trip', changes: { title } }];
const change = (base_revision: number, operations: Operation[] = rename('Other')) => ({ base_revision, summary: 'Test', operations });
const everything = () => db.query('select * from trip_plans').all();

test('an imported trip opens with every field of its notes', () => {
	const view = readTrip(db, TRIP);
	const record = sample.trips[0];
	expect([view.revision, view.plan.title, view.plan.status, view.plan.start, view.plan.end]).toEqual([0, 'Lumen Bay in May', 'planned', '2030-05-01', '2030-05-03']);
	expect(view.plan.notes).toBe(record.text);
	// The third day has no note, so the dates of the trip add it.
	expect(view.plan.days.map((d) => [d.date, d.title, d.notes])).toEqual([
		['2030-05-01', 'Harbour', record.days[0].text], ['2030-05-02', '', record.days[1].text], ['2030-05-03', '', '']
	]);
	expect(view.plan.days[0]!.items.map((i) => i.place_id)).toEqual(record.days[0].stops);
	expect(view.places[MUSEUM]).toEqual({ id: MUSEUM, name: 'Harbour Museum', kind: 'museum', lat: 10.5, lon: -20.25 });
	expect(view.loose.map((id) => view.places[id]!.name)).toEqual(['Pier Hotel']);
	const original = readOriginal(db, TRIP)!;
	for (const [i, part] of [record, ...record.days].entries()) {
		const shown = original.parts[i]!;
		expect(shown.text).toBe(part.text);
		for (const name of Object.keys(part.fields)) expect(shown.fields.map((f) => f.name)).toContain(name);
	}
	expect(original.parts[0]!.fields).toContainEqual({ name: 'people', value: '[[Mira Example]]' });
});

test('fields that the app does not know, broken dates and unresolved links stay visible', () => {
	const odd = structuredClone(sample);
	odd.trips[0].fields = { date_start: 'spring', mood: { calm: true }, title: null };
	odd.trips[0].added_later = 'kept';
	odd.trips[0].links.push({ in: 'text', text: '[[Lost]]', id: null, problem: 'unresolved' });
	odd.trips[0].days[0].date = 'someday';
	importBundle(db, parseBundle(odd), () => {});
	const view = readTrip(db, TRIP);
	expect([view.plan.start, view.plan.days.map((d) => d.date)]).toEqual([null, [null, '2030-05-02']]);
	const { fields } = readOriginal(db, TRIP)!.parts[0]!;
	expect(fields).toContainEqual({ name: 'date_start', value: 'spring' });
	expect(fields).toContainEqual({ name: 'mood', value: '{"calm":true}' });
	expect(fields).toContainEqual({ name: 'added_later', value: 'kept' });
	expect(fields).toContainEqual({ name: 'Link without a target', value: '[[Lost]] (unresolved)' });
	expect(readOriginal(db, TRIP)!.parts[1]!.fields).toContainEqual({ name: 'Date', value: 'someday' });
});

const FRESH = { title: 'Quiet Coast', start: null, end: null, timezone: 'Europe/Lisbon', currency: 'EUR' };
const OWN = '11111111-1111-4111-8111-111111111111';

test('a trip with a vault record is read-only until the owner moves', () => {
	expect(readTrip(db, TRIP).locked).toContain('lives in the vault');
	const add = { type: 'add', entries: [{ id: 'x', item_id: LAMP, name: '', count: 1, packed: false }] } as const;
	for (const write of [
		() => changeTrip(db, TRIP, change(0)),
		() => previewChange(db, TRIP, change(0)),
		() => restoreTrip(db, TRIP, 0, 0),
		() => changePacking(db, TRIP, { ...add, entries: [...add.entries] })
	])
		expect(write).toThrow('lives in the vault');
	expect([everything(), db.query('select * from trip_packing').all()]).toEqual([[], []]);
});

test('a trip that was made here can be changed, packed and undone while the vault owns the others', () => {
	const id = createTrip(db, FRESH);
	const view = readTrip(db, id);
	expect([view.revision, view.home, view.locked, view.deletable]).toEqual([1, 'app', null, true]);
	expect(readTrip(db, TRIP)).toMatchObject({ home: 'vault', deletable: false });
	expect(changeTrip(db, id, change(1)).plan.title).toBe('Other');
	expect(restoreTrip(db, id, 2, 1).plan.title).toBe('Quiet Coast');
	const line = { id: 'l', item_id: null, name: 'Snacks', count: 1, packed: false };
	expect(changePacking(db, id, { type: 'add', entries: [line] }).packing).toEqual([line]);
	expect(listTrips(db).map((t) => [t.title, t.home]).sort()).toEqual([['Lumen Bay in May', 'vault'], ['Quiet Coast', 'app']]);
	expect(db.query("select owner from record_owners where kind = 'trips'").get()).toEqual({ owner: 'vault' });
});

test('an import does not touch a trip that was made here', () => {
	const id = createTrip(db, FRESH);
	const before = everything();
	importBundle(db, parseBundle(sample), () => {});
	expect(everything()).toEqual(before);
	expect(readTrip(db, id).locked).toBeNull();
	expect(() => refuseAppTrips(db, [TRIP])).not.toThrow();
	expect(() => refuseAppTrips(db, [TRIP, id])).toThrow('made in the app');
	deleteTrip(db, id);
	expect(() => refuseAppTrips(db, [id])).toThrow('made in the app');
});

test('a trip is created with its content in one step, and the same ID never twice', () => {
	const operations: Operation[] = [
		{ type: 'add_window', window: { id: 'w', from: '2031-04', to: '2031-05', note: 'Mild' } },
		{ type: 'add_day', day: { id: 'd1', title: 'Pier' } },
		{ type: 'add_item', day_id: 'd1', item: blankItem('i', { currency: 'EUR' }, { title: 'Boat' }) }
	];
	expect(createTrip(db, { ...FRESH, id: OWN, operations })).toBe(OWN);
	const { revision, plan } = readTrip(db, OWN);
	expect([revision, plan.days.map((d) => [d.date, d.title, d.items.length]), plan.windows.length]).toEqual([1, [[null, 'Pier', 1]], 1]);
	for (const id of [OWN, TRIP]) expect(() => createTrip(db, { ...FRESH, id })).toThrow('exists already');
	deleteTrip(db, OWN);
	expect(() => createTrip(db, { ...FRESH, id: OWN })).toThrow('exists already');
	const stored = everything();
	expect(() => createTrip(db, { ...FRESH, operations: [...operations, { type: 'remove_item', item_id: 'gone' }] })).toThrow('not in the trip');
	expect(everything()).toEqual(stored);
});

test('a deleted trip is hidden and comes back whole', () => {
	const id = createTrip(db, FRESH);
	changeTrip(db, id, change(1));
	const before = readTrip(db, id);
	deleteTrip(db, id);
	expect([listTrips(db).map((t) => t.id), deletedTrips(db).map((t) => t.title)]).toEqual([[TRIP], ['Other']]);
	expect(() => readTrip(db, id)).toThrow('is deleted');
	expect(() => changeTrip(db, id, change(2))).toThrow('is deleted');
	expect(() => changePacking(db, id, { type: 'remove', ids: [] })).toThrow('is deleted');
	undeleteTrip(db, id);
	expect(readTrip(db, id)).toEqual(before);
	expect(() => undeleteTrip(db, id)).toThrow('not deleted');
	expect(() => deleteTrip(db, 'nothing')).toThrow('no such trip');
	for (const move of [() => {}, takeOver]) {
		move();
		expect(() => deleteTrip(db, TRIP)).toThrow('came from the vault');
	}
});

test('a trip of a newer release does not stop Home, the list or the offline copy', () => {
	const now = Date.parse('2030-04-20T12:00:00Z');
	const id = createTrip(db, { ...FRESH, start: '2030-04-19', end: '2030-04-22' });
	expect(currentTrip(db, now)!.trip.id).toBe(id);
	db.run("update trip_plans set plan = json_set(json_remove(plan, '$.days'), '$.format', 2)");
	expect(currentTrip(db, now)!.trip.id).toBe(TRIP);
	expect(offlineCopy(db, now).trip!.id).toBe(TRIP);
	expect(listTrips(db).find((t) => t.id === id)).toMatchObject({ title: 'Quiet Coast', newer: true });
	expect(() => readTrip(db, id)).toThrow('newer release');
});

test('Home gets the next item, the stay, the conflicts and the packing of the day that runs', () => {
	const id = createTrip(db, { ...FRESH, start: '2030-07-01', end: '2030-07-03', timezone: 'UTC' });
	const { plan } = readTrip(db, id);
	const add = (day: number, item: string, changes: object) => ({ type: 'add_item', day_id: plan.days[day]!.id, item: blankItem(item, plan, { title: item, ...changes }) });
	// The same check as for a request, so the test uses only what the app can store.
	const write = (base: number, operations: object[]) => changeTrip(db, id, parseChange({ base_revision: base, summary: 'Test', operations }));
	write(1, [
		add(0, 'Pier House', { kind: 'stay', time: '15:00', end_time: '11:00', end_days: 1 }),
		add(1, 'Boat', { time: '10:00', end_time: '12:00' }),
		add(1, 'Lunch', { time: '11:30' }),
		add(2, 'Cliffs', { time: '09:00' })
	]);
	changePacking(db, id, parsePackingChange({ type: 'add', entries: [{ id: 'a', item_id: null, name: 'Boots', count: 1, packed: true }, { id: 'b', item_id: null, name: 'Hat', count: 1, packed: false }] }));
	const at = (time: string) => currentTrip(db, Date.parse(time))!.today;
	expect(at('2030-07-01T18:00:00Z')).toMatchObject({ next: { name: 'Boat', date: '2030-07-02', time: '10:00', running: false }, stay: { name: 'Pier House', text: 'Night 1 of 1' }, bare: false, conflicts: [], packing: { packed: 1, total: 2 } });
	expect(at('2030-07-02T10:30:00Z')).toMatchObject({ next: { name: 'Boat', date: null, until: '12:00', running: true }, stay: { text: 'Check-out 11:00' }, bare: true, conflicts: ['Lunch'], stops: [{ name: 'Boat', start: Date.parse('2030-07-02T10:00:00Z') }, { name: 'Lunch', end: null }] });
	expect(at('2030-07-03T20:00:00Z')).toMatchObject({ next: null, stay: null, bare: false });
	expect(at('2030-06-20T12:00:00Z')).toBeNull();
	write(2, [
		add(1, 'Tower Inn', { kind: 'stay', end_days: 1 }),
		{ type: 'arrange_sections', order: [], hidden: ['packing', 'ideas'] }
	]);
	expect(listTrips(db).find((t) => t.id === id)?.ideasHidden).toBe(true);
	// On a day with two stays, the one of the coming night counts.
	expect(at('2030-07-02T10:30:00Z')).toMatchObject({ stay: { name: 'Tower Inn', text: 'Night 1 of 1' }, bare: false, packing: null });
});

test('a plan of the release before gets the new fields', () => {
	const id = createTrip(db, { ...FRESH, operations: [{ type: 'add_day', day: { id: 'd', title: '' } }, { type: 'add_item', day_id: 'd', item: blankItem('i', { currency: 'EUR' }, { title: 'Boat' }) }] });
	const full = readTrip(db, id).plan;
	db.run("update trip_plans set plan = json_remove(plan, '$.windows', '$.length', '$.shortlist', '$.questions', '$.sample', '$.picture', '$.days[0].items[0].minutes')");
	expect(readTrip(db, id).plan).toEqual(full);
	expect(listTrips(db).find((t) => t.id === id)).toMatchObject({ windows: [], length: null, sample: false, picture: '' });
});

test('a trip keeps the ID of its picture, and nothing else', () => {
	const id = createTrip(db, FRESH);
	const picture = 'a'.repeat(64);
	const set = (value: unknown) => parseChange(change(readTrip(db, id).revision, [{ type: 'update_trip', changes: { picture: value } } as never]));
	changeTrip(db, id, set(picture));
	expect(listTrips(db).find((t) => t.id === id)?.picture).toBe(picture);
	for (const wrong of ['../sjel.sqlite', 'A'.repeat(64), 'https://example.org/a.jpg', null]) expect(() => set(wrong)).toThrow(RequestError);
	changeTrip(db, id, set(''));
	expect(readTrip(db, id).plan.picture).toBe('');
});

test('a shortlist entry needs four values, and the rest is checked', () => {
	const send = (option: object) => parseChange(change(0, [{ type: 'add_option', option } as never])).operations[0];
	const least = { id: 'o', kind: 'stay', title: 'Pier Hotel', currency: 'EUR' };
	expect(send(least)).toEqual({ type: 'add_option', option: { ...blankOption('o', { currency: 'EUR' }), kind: 'stay', title: 'Pier Hotel' } });
	expect(send({ ...least, url: 'https://example.org/a', price_minor: 9500, price_note: 'per night', noted_on: '2030-01-02', state: 'quoted' })).toMatchObject({ option: { price_minor: 9500 } });
	for (const wrong of [{ url: 'javascript:alert(1)' }, { price_minor: 1.5 }, { state: 'confirmed' }, { status: 'maybe' }, { kind: 'car' }, { title: '' }, { currency: 'euro' }, { fetched: true }, { id: undefined }, { stops: [{ name: 'A', nights: -1 }] }])
		expect(() => send({ ...least, ...wrong })).toThrow('operations[0].option');
	const id = createTrip(db, FRESH);
	expect(() => changeTrip(db, id, change(1, [{ type: 'add_option', option: blankOption('o', { currency: 'EUR' }, { title: 'A', state: 'quoted' }) }]))).toThrow('needs the link');
	expect(() => parseCreate({ ...FRESH, id: 'compare' })).toThrow('id is not a UUID');
	expect(() => parseChange(change(0, [{ type: 'add_window', window: { id: 'w', from: '2030-13', to: '2030', note: '' } }]))).toThrow('operations[0].window.from');
});

test('a change adds a revision, and a stale one changes nothing', () => {
	takeOver();
	const before = db.query('select * from trips').all();
	const view = changeTrip(db, TRIP, change(0));
	expect([view.revision, view.plan.title, view.locked]).toEqual([1, 'Other', null]);
	const stored = everything();
	expect(() => changeTrip(db, TRIP, change(0, rename('Stale')))).toThrow('changed somewhere else');
	expect(() => changeTrip(db, TRIP, change(2, rename('Ahead')))).toThrow('changed somewhere else');
	expect(everything()).toEqual(stored);
	// One bad operation refuses the whole change.
	expect(() => changeTrip(db, TRIP, change(1, [...rename('Half'), { type: 'remove_item', item_id: 'gone' }]))).toThrow('not in the trip');
	expect(everything()).toEqual(stored);
	expect(db.query('select * from trips').all()).toEqual(before);
});

test('undo brings back an earlier revision and keeps the undone one', () => {
	takeOver();
	changeTrip(db, TRIP, change(0));
	const back = restoreTrip(db, TRIP, 1, 0);
	expect([back.revision, back.plan.title]).toEqual([2, 'Lumen Bay in May']);
	expect(restoreTrip(db, TRIP, 2, 1).plan.title).toBe('Other');
	expect(() => restoreTrip(db, TRIP, 1, 0)).toThrow('changed somewhere else');
	expect(() => restoreTrip(db, TRIP, 3, 9)).toThrow('no such revision');
});

test('a new trip works with and without dates, and an unknown place is refused', () => {
	takeOver();
	const base = { title: 'Quiet Coast', timezone: 'Europe/Lisbon', currency: 'EUR' };
	const dated = createTrip(db, { ...base, start: '2031-01-01', end: '2031-01-04' });
	const open = createTrip(db, { ...base, start: null, end: null });
	expect([readTrip(db, dated).plan.days.length, readTrip(db, open).plan.days.length]).toEqual([4, 1]);
	expect(listTrips(db).map((t) => t.id).sort()).toEqual([TRIP, dated, open].sort());
	const day_id = readTrip(db, open).plan.days[0]!.id;
	const at = (place_id: string) => change(1, [{ type: 'add_item', day_id, item: blankItem('a', { currency: 'EUR' }, { place_id }) }]);
	expect(() => changeTrip(db, open, at('nowhere'))).toThrow('place that is not stored');
	expect(changeTrip(db, open, at(MUSEUM)).places[MUSEUM]!.name).toBe('Harbour Museum');
	expect(() => createTrip(db, { ...base, start: '2031-01-04', end: '2031-01-01' })).toThrow('before the first day');
	expect(() => readTrip(db, 'nothing')).toThrow('no such trip');
});

test('a plan of a newer release is not touched', () => {
	takeOver();
	changeTrip(db, TRIP, change(0));
	db.run("update trip_plans set plan = json_set(plan, '$.format', 2)");
	expect(() => changeTrip(db, TRIP, change(1))).toThrow('newer release');
	expect(everything()).toHaveLength(1);
});

test('packing keeps IDs and ticks, never the fields of an item', () => {
	takeOver();
	const items = db.query('select * from items').all();
	const line = { id: 'l1', item_id: LAMP, name: '', count: 2, packed: false };
	changePacking(db, TRIP, { type: 'add', entries: [line, { id: 'l2', item_id: null, name: 'Snacks', count: 1, packed: false }] });
	// Adding it again keeps the first line.
	changePacking(db, TRIP, { type: 'add', entries: [{ ...line, id: 'l3' }] });
	const { packing, gear } = changePacking(db, TRIP, { type: 'set', id: 'l1', packed: true });
	expect(packing.map((p) => [p.id, p.packed, p.count])).toEqual([['l1', true, 2], ['l2', false, 1]]);
	// This item is not packable. It keeps its name on the list.
	expect(gear[LAMP]).toMatchObject({ name: 'Prüflampe', weight: null, quantity: 1 });
	expect(db.query('select * from items').all()).toEqual(items);
	db.run(`delete from items where id = '${LAMP}'`);
	const view = readTrip(db, TRIP);
	expect([view.packing.length, view.gear]).toEqual([2, {}]);
	for (const [item_id, name] of [[null, ''], ['gone', ''], [null, ' ']] as const)
		expect(() => changePacking(db, TRIP, { type: 'add', entries: [{ id: 'x', item_id, name, count: 1, packed: false }] })).toThrow();
	expect(() => changePacking(db, TRIP, { type: 'set', id: 'gone', packed: true })).toThrow('not in the list');
});

test('the offline contract matches the shared fixture and refreshes packing independently of the plan', async () => {
	db.run("update record_owners set owner = 'app'");
	const now = Date.parse('2030-04-01T12:00:00Z');
	const fixture = await Bun.file(join(import.meta.dir, '../../../../test/offline-trip-v1.json')).json();
	changePacking(db, TRIP, { type: 'add', entries: [{ id: 'l1', item_id: LAMP, name: '', count: 2, packed: false }] });
	const first = offlineCopy(db, now);
	expect(first).toEqual(fixture);
	expect(decodeCopy(fixture)).toEqual(first);
	for (const bad of [null, {}, { ...fixture, schema: 2 }, { ...fixture, saved_at: 'today' },
		{ ...fixture, trip: { ...fixture.trip, plan: { ...fixture.trip.plan, format: 2 } } },
		{ ...fixture, trip: { ...fixture.trip, packing: null } }])
		expect(decodeCopy(bad)).toBeNull();
	changePacking(db, TRIP, { type: 'set', id: 'l1', packed: true });
	const fresh = decodeCopy(offlineCopy(db, now + 1000));
	expect(fresh?.trip?.revision).toBe(first.trip!.revision);
	expect(fresh?.trip?.packing[0]?.packed).toBe(true);
	expect(first.trip!.packing[0]!.packed).toBe(false);
	expect(decodeCopy({ ...fixture, trip: null })?.trip).toBeNull();
});

test('a restored database serves the same offline trip, places and packing', () => {
	const folder = mkdtempSync(join(tmpdir(), 'sjel-restore-'));
	const file = join(folder, 'copy.sqlite');
	const now = Date.parse('2030-05-02T12:00:00Z');
	try {
		takeOver();
		changeTrip(db, TRIP, change(0, rename('Before backup')));
		changePacking(db, TRIP, { type: 'add', entries: [{ id: 'a', item_id: LAMP, name: '', count: 1, packed: true }] });
		const expected = offlineCopy(db, now);
		backupDatabase(db, file);
		changeTrip(db, TRIP, change(1, rename('After backup')));
		const restored = openDatabase(file);
		try {
			expect(offlineCopy(restored, now)).toEqual(expected);
			expect(readTrip(restored, TRIP).plan.title).toBe('Before backup');
			expect(readTrip(db, TRIP).plan.title).toBe('After backup');
		} finally {
			restored.close();
		}
	} finally {
		rmSync(folder, { recursive: true });
	}
});

test('the offline copy holds the trip that comes next and nothing else', () => {
	const copy = offlineCopy(db, Date.parse('2030-04-01T12:00:00Z'));
	expect(copy.trip!.id).toBe(TRIP);
	expect(JSON.stringify(copy)).not.toContain('Mira Example.md');
	expect(offlineCopy(db, Date.parse('2030-06-01T12:00:00Z')).trip).toBeNull();
});

test('search finds places without accents, and the choice of gear holds owned items', () => {
	expect(searchPlaces(db, 'músé harb').map((p) => p.name)).toEqual(['Harbour Museum']);
	expect(searchPlaces(db, ' ')).toEqual([]);
	expect(gearChoices(db)).toEqual([]);
	const set = (fields: object) => db.run(`update items set fields = ? where id = '${LAMP}'`, [JSON.stringify(fields)]);
	const lamp = { category: 'Electronics', packable: true, pack_location: 'carry-on', weight_g: '90', trip_types: ['All'], quantity: 2 };
	set(lamp);
	expect(gearChoices(db)).toEqual([{ id: LAMP, name: 'Prüflampe', category: 'electronics', weight: 90, bag: 'carry-on', tripTypes: ['all'], quantity: 2 }]);
	set({ ...lamp, status: 'retired' });
	expect(gearChoices(db)).toEqual([]);
});

test('the trip page knows where the listed gear is stored, and a hidden list says nothing', () => {
	takeOver();
	db.run('update items set fields = ? where id = ?', [JSON.stringify({ location: 'Hall', container: 'Rack' }), LAMP]);
	expect(storedAt(db, readTrip(db, TRIP))).toEqual({});
	changePacking(db, TRIP, { type: 'add', entries: [{ id: 'a', item_id: LAMP, count: 1, packed: false, name: '' }, { id: 'b', item_id: null, count: 1, packed: false, name: 'Snacks' }] });
	const view = readTrip(db, TRIP);
	expect(storedAt(db, view)).toEqual({ [LAMP]: 'Hall · Rack' });
	expect(storedAt(db, { ...view, plan: { ...view.plan, custom: { ...view.plan.custom, hidden: ['packing'] } } })).toEqual({});
	// The copy on a device has the list without the places at home.
	expect(JSON.stringify(offlineCopy(db, Date.parse('2030-04-01T12:00:00Z')))).not.toContain('Rack');
});

test('outfit additions require current eligible pieces and undo never removes a ticked line', () => {
	takeOver();
	db.run('update items set fields = ? where id = ?', [JSON.stringify({ packable: true, location: 'Shelf' }), LAMP]);
	createRecord(db, 'outfits', 'demo', { id: crypto.randomUUID(), name: 'Evening', text: '',
		values: { planned: '2030-05-01', pieces: [LAMP] } });
	const plan = readTrip(db, TRIP).plan;
	const preview = outfitPreview(db, plan);
	expect(preview.sets[0]!.pieces[0]).toMatchObject({ available: true, location: 'Shelf' });
	expect(outfitPreview(db, { ...plan, sample: true }).sets).toEqual([]);
	expect(outfitPreview(db, { ...plan, custom: { ...plan.custom, hidden: ['packing'] } }).sets).toEqual([]);
	const entries = [{ id: 'added', item_id: LAMP, count: 1, packed: false, name: '' }];
	const apply = (revision: string) => changePacking(db, TRIP, parsePackingChange({ type: 'outfit', revision, entries }));
	const undo = () => changePacking(db, TRIP, parsePackingChange({ type: 'undo-outfit', entries }));
	expect(() => apply('old')).toThrow('preview changed');
	apply(preview.revision);
	expect(undo().packing).toEqual([]);
	apply(preview.revision);
	changePacking(db, TRIP, { type: 'set', id: 'added', packed: true });
	expect(() => undo()).toThrow('Nothing was removed');
	expect(readTrip(db, TRIP).packing[0]!.packed).toBe(true);
});

test('a write is checked before the service sees it, and errors hold no content', () => {
	const item = { id: 'a', currency: 'EUR', title: 'Secret plan' };
	expect(parseChange(change(0, [{ type: 'add_item', day_id: 'd', item: item as never }])).operations[0]).toMatchObject({ item: { kind: 'activity', cost_minor: null } });
	const bad: unknown[] = [
		{ ...item, time: '25:00' }, { ...item, cost_minor: 1.5 }, { ...item, cost_minor: -1 }, { ...item, kind: 'Secret' },
		{ ...item, links: [{ title: 'x', url: 'javascript:alert(1)' }] }, { ...item, colour: 'Secret' }, { title: 'Secret plan' }
	];
	for (const wrong of bad) {
		let message = '';
		try { parseChange(change(0, [{ type: 'add_item', day_id: 'd', item: wrong as never }])); } catch (error) { message = (error as Error).message; }
		expect(message).toStartWith('operations[0].item');
		expect(message).not.toContain('Secret');
	}
	expect(() => parseChange(change(0, [{ type: 'drop' } as never]))).toThrow('operations[0].type is not known');
	expect(() => parseCreate({ title: ' ', start: null, end: null, timezone: 'x', currency: 'EUR' })).toThrow('title is not a filled text');
	expect(() => parsePackingChange({ type: 'add', entries: [{ id: 'x', item_id: null, name: 'a', count: 0, packed: false }] })).toThrow('entries[0].count');
});

test('the other fields of a note become own fields once the app owns the trip', () => {
	const odd = structuredClone(sample);
	Object.assign(odd.trips[0].fields, { rating: 4, visited: false, website: 'https://example.org/bay', empty: [], none: null });
	importBundle(db, parseBundle(odd), () => {});
	expect(readTrip(db, TRIP).plan.custom.fields).toEqual([]);
	takeOver();
	const { custom } = readTrip(db, TRIP).plan;
	const of = (name: string) => custom.fields.find((f) => f.name === name)!;
	expect(['rating', 'visited', 'website', 'people'].map((name) => [of(name).type, custom.values[of(name).id]])).toEqual([
		['number', 4], ['checkbox', false], ['link', 'https://example.org/bay'], ['text', '[[Mira Example]]']
	]);
	expect(custom.fields.map((f) => f.name)).not.toContain('empty');
	const view = changeTrip(db, TRIP, parseChange(change(0, [{ type: 'set_field', field_id: of('rating').id, value: 5 }])));
	expect(view.plan.custom.values[of('rating').id]).toBe(5);
	expect(readOriginal(db, TRIP)!.parts[0]!.fields).toContainEqual({ name: 'rating', value: '4' });
});

test('own parts are checked, undone and offered to the other trips', () => {
	const id = createTrip(db, parseCreate(FRESH));
	const kind = { id: 'k', name: 'Hut', icon: 'tent', like: 'stay' };
	const field = { id: 'f', name: 'Beds', type: 'number', on: 'k' };
	const send = (base: number, operations: unknown[]) => changeTrip(db, id, parseChange({ base_revision: base, summary: 'Test', operations }));
	const { revision, plan } = send(1, [{ type: 'add_kind', kind }, { type: 'add_field', field }, { type: 'add_option', option: { id: 'o', kind: 'activity', custom_kind: 'k', title: 'Lake hut', currency: 'EUR' } }, { type: 'set_field', field_id: 'f', option_id: 'o', value: 4 }]);
	expect(plan.shortlist[0]).toMatchObject({ kind: 'stay', custom_kind: 'k', fields: { f: 4 } });
	const other = createTrip(db, parseCreate({ ...FRESH, title: 'Other' }));
	expect(ownParts(db, other)).toEqual({ kinds: [{ ...kind, removed: false }], fields: [{ ...field, choices: [], removed: false }] } as never);
	expect(ownParts(db, id)).toEqual({ kinds: [], fields: [] });
	expect(restoreTrip(db, id, revision, 1).plan.custom.kinds).toEqual([]);
	for (const operation of [
		{ type: 'add_kind', kind: { ...kind, icon: 'rocket' } },
		{ type: 'add_field', field: { ...field, type: 'secret' } },
		{ type: 'set_field', field_id: 'f', value: { a: 1 } },
		{ type: 'set_field', field_id: 'f', item_id: 'a', option_id: 'b', value: 1 },
		{ type: 'update_field', field_id: 'f', changes: { type: 'text' } }
	]) expect(() => parseChange({ base_revision: 1, summary: 'Test', operations: [operation] })).toThrow();
});

test('change_id makes changes and restores idempotent, and listRevisions returns metadata newest first', () => {
	const id = createTrip(db, parseCreate(FRESH));
	const payload = parseChange({ base_revision: 1, summary: 'Rename trip', change_id: 'cid-1', operations: [{ type: 'update_trip', changes: { title: 'Renamed' } }] });
	const first = changeTrip(db, id, payload);
	const retry = changeTrip(db, id, payload);
	expect(first.revision).toBe(2);
	expect(retry.revision).toBe(2);
	expect(retry.plan.title).toBe('Renamed');

	const restored = restoreTrip(db, id, 2, 1, 'Undo rename', 'cid-undo-1');
	const restoredRetry = restoreTrip(db, id, 2, 1, 'Undo rename', 'cid-undo-1');
	expect(restored.revision).toBe(3);
	expect(restoredRetry.revision).toBe(3);

	const revisions = listRevisions(db, id);
	expect(revisions.map((r) => [r.revision, r.change_id])).toEqual([
		[3, 'cid-undo-1'],
		[2, 'cid-1'],
		[1, null]
	]);
});

const MAIL = 'https://mail.google.com/mail/#all/t4';
const leg = (id: string, changes: object = {}) => ({ id, kind: 'transport', title: 'Ferry', location: 'Lumen Bay', destination: 'Salt Coast', time: '09:05', currency: 'EUR', cost_minor: 5800, state: 'confirmed', ...changes });
const book = (base: number, item: object, date = '2031-03-02', source: object = {}) =>
	parseChange({ base_revision: base, summary: 'Add Ferry', operations: [{ type: 'add_booking', date, item, source: { id: `s-${base}`, title: 'Mail', url: MAIL, notes: '', ...source } }] });
const WEEK = { ...FRESH, title: 'Test week', start: '2031-03-01', end: '2031-03-04' };

test('a booking goes to its day with the mail as its source, counts once and can be undone', () => {
	const id = createTrip(db, WEEK);
	const { plan, revision } = changeTrip(db, id, book(1, leg('a')));
	expect(plan.days.map((d) => d.items.length)).toEqual([0, 1, 0, 0]);
	expect(plan.days[1]!.items[0]).toMatchObject({ id: 'a', state: 'confirmed', source_ids: ['s-1'], alternative_to: null });
	expect(plan.sources).toEqual([{ id: 's-1', title: 'Mail', url: MAIL, notes: '' }]);
	expect(bookingTrips(db).map((t) => [t.title, t.revision, t.booked])).toEqual([['Test week', 2, [{ url: MAIL, item_id: 'a' }]]]);

	// The same mail again, also when its time was not read, and also for another trip.
	const stored = everything();
	for (const same of [leg('b'), leg('b', { time: null })]) expect(() => changeTrip(db, id, book(2, same))).toThrow('already in the trip');
	const other = createTrip(db, { ...WEEK, title: 'Other week' });
	expect(() => changeTrip(db, other, book(1, leg('b')))).toThrow('already in another trip');
	expect(() => changeTrip(db, id, book(1, leg('b'), '2031-03-04'))).toThrow('changed somewhere else');
	expect(everything().slice(0, stored.length)).toEqual(stored);

	// The way back and the hotel of the same mail are other bookings with the same source.
	changeTrip(db, id, book(2, leg('back', { location: 'Salt Coast', destination: 'Lumen Bay' }), '2031-03-04'));
	const full = changeTrip(db, id, book(3, leg('hotel', { kind: 'stay', title: 'Pier House', destination: '', time: null, end_days: 2 })));
	expect([full.plan.sources.length, full.plan.days[1]!.items.map((i) => [i.id, i.source_ids[0], i.end_days])]).toEqual([1, [['a', 's-1', 0], ['hotel', 's-1', 2]]]);

	const back = restoreTrip(db, id, full.revision, revision - 1);
	expect([back.plan.sources, back.plan.days.flatMap((d) => d.items)]).toEqual([[], []]);
	expect(changeTrip(db, other, book(1, leg('b'))).plan.days[1]!.items).toHaveLength(1);
});

test('a booking needs a day of the trip, a link and a kind that is a leg or a stay', () => {
	const id = createTrip(db, WEEK);
	expect(() => changeTrip(db, id, book(1, leg('a'), '2031-03-09'))).toThrow('no day on the date');
	expect(() => changeTrip(db, id, book(1, leg('a', { end_time: '08:00' })))).toThrow('end is before the start');
	for (const wrong of [{ kind: 'activity' }, { kind: undefined }, { currency: undefined }, { time: '9' }, { source_ids: ['x'] }, { alternative_to: 'x' }, { seat: '1' }])
		expect(() => book(1, leg('a', wrong))).toThrow('operations[0].item');
	expect(() => book(1, leg('a'), '2031-03-02', { url: '' })).toThrow('operations[0].source.url');
	expect(() => book(1, leg('a'), 'soon')).toThrow('operations[0].date is not a date');
	expect(everything()).toHaveLength(1);
});

test('only a trip with dates that the app can change takes a booking', () => {
	createTrip(db, FRESH);
	const cancelled = createTrip(db, WEEK), example = createTrip(db, WEEK), deleted = createTrip(db, WEEK);
	changeTrip(db, cancelled, change(1, [{ type: 'update_trip', changes: { status: 'cancelled' } }]));
	changeTrip(db, example, change(1, [{ type: 'update_trip', changes: { sample: true } }]));
	deleteTrip(db, deleted);
	expect(bookingTrips(db)).toEqual([]);
	takeOver();
	expect(bookingTrips(db)).toEqual([{ id: TRIP, title: 'Lumen Bay in May', start: '2030-05-01', end: '2030-05-03', timezone: readTrip(db, TRIP).plan.timezone, currency: readTrip(db, TRIP).plan.currency, revision: 0, booked: [] }]);
});

test('the change and the undo that the Swift apps send are accepted', async () => {
	const { change, restore, booking } = await Bun.file(join(import.meta.dir, '../../../../test/trip-change-v1.json')).json();
	expect(parseChange(change)).toEqual(change);
	expect(parseRestore(restore)).toEqual(restore);
	expect(parseChange(booking)).toMatchObject(booking);
	takeOver();
	expect(readTrip(db, TRIP).plan.days.map((d) => d.id)).toContain(change.operations[0].day_id);
	const saved = changeTrip(db, TRIP, { ...parseChange(change), base_revision: 0 });
	expect(saved.plan.days[1]!.items.at(-1)!.id).toBe('stop-0-0');
	// Another device goes on. The repeated change answers with the later trip, and its own revision is in the list.
	changeTrip(db, TRIP, { base_revision: 1, summary: 'Test', operations: rename('Other') });
	expect(changeTrip(db, TRIP, { ...parseChange(change), base_revision: 0 }).revision).toBe(2);
	expect(listRevisions(db, TRIP).find((r) => r.change_id === change.change_id)!.revision).toBe(1);
});
