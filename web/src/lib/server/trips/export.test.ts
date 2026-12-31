import type { Database } from 'bun:sqlite';
import { expect, test } from 'bun:test';
import { join } from 'node:path';
import { blankItem } from '#lib/trips/model.js';
import { migrate, openDatabase } from '../database.js';
import { importBundle, parseBundle } from '../records/import.js';
import { records } from '../records/migrations.js';
import { exportTotals, exportTrips, rebuildTrips, type TripsExport } from './export.js';
import { trips } from './migrations.js';
import { exportFiles } from './readable.js';
import { changePacking, changeTrip, createTrip, deleteTrip, readTrip } from './service.js';

const sample = await Bun.file(join(import.meta.dir, '../../../../../records-export/sample.json')).json();
const TRIP = sample.trips[0].id as string;
const LAMP = sample.items[0].id as string;
const [MUSEUM, LIGHTHOUSE] = sample.trips[0].days[0].stops as [string, string];

const empty = () => {
	const db = openDatabase(':memory:');
	migrate(db, [records, trips]);
	return db;
};
/** An imported trip with changes and packing, a trip of the app, a deleted one and one from a newer release. */
function filled() {
	const db = empty();
	const more = structuredClone(sample);
	more.places.push({ ...more.places[0], id: 'unused', name: 'Unused', source: 'Unused.md', links: [] });
	importBundle(db, parseBundle(more), () => {});
	db.run("update record_owners set owner = 'app' where kind = 'trips'");
	changeTrip(db, TRIP, {
		base_revision: 0,
		summary: 'Test',
		operations: [
			{ type: 'add_field', field: { id: 'f', name: 'Dog friendly', type: 'checkbox', choices: [], on: 'trip', removed: false } },
			{ type: 'set_field', field_id: 'f', value: false },
			{ type: 'add_item', day_id: 'note-0', item: blankItem('dinner', { currency: 'EUR' }, { title: 'Dinner', cost_minor: 4550, notes: '# Not a heading\n\nTwo lines' }) }
		]
	});
	changePacking(db, TRIP, {
		type: 'add',
		entries: [
			{ id: 'a', item_id: LAMP, name: '', count: 2, packed: true },
			{ id: 'b', item_id: null, name: 'Snacks', count: 1, packed: false }
		]
	});
	const fresh = (title: string) => createTrip(db, { title, start: null, end: null, timezone: 'Europe/Berlin', currency: 'EUR' });
	fresh('Same name');
	deleteTrip(db, fresh('Same / name'));
	const newer = fresh('Newer');
	const plan = { format: 2, title: 'Newer', start: '2031-01-01', later: { rooms: [{ name: 'Attic', beds: 3, near: LIGHTHOUSE }] } };
	db.query('update trip_plans set plan = ? where trip_id = ?').run(JSON.stringify(plan), newer);
	return db;
}
/** Every table of the trips, also one that a later migration adds. */
const tripTables = (db: Database) =>
	Object.fromEntries(
		db
			.query<{ name: string }, []>("select name from sqlite_schema where type = 'table' and name like 'trip%' order by name")
			.all()
			.map(({ name }) => [name, db.query(`select * from ${name}`).all().map((row) => JSON.stringify(row)).sort()])
	);

test('a candidate saved for an app trip survives export without a scheduled stop', () => {
	const db = filled();
	const id = createTrip(db, { title: 'Port', start: null, end: null, timezone: 'Europe/Berlin', currency: 'EUR' });
	db.query("update places set links = ? where id = 'unused'").run(JSON.stringify([{ in: 'trips', id, text: id }]));
	const copy = empty();
	rebuildTrips(copy, exportTrips(db));
	expect(readTrip(copy, id).loose).toEqual(['unused']);
});

test('an empty database gets every trip back from the JSON', () => {
	const db = filled();
	const all = exportTrips(db);
	expect(exportTotals(all)).toEqual({ trips: 4, deleted: 1, from_vault: 1, note_days: 2, stops: 2, revisions: 4, packing: 2, places: 3, items: 1 });
	const copy = empty();
	rebuildTrips(copy, JSON.parse(JSON.stringify(all)) as TripsExport);
	const tables = tripTables(db);
	expect(Object.keys(tables)).toEqual(['trip_arrivals', 'trip_days', 'trip_deleted', 'trip_packing', 'trip_plans', 'trip_stops', 'trips']);
	expect(tripTables(copy)).toEqual(tables);
	expect(readTrip(copy, TRIP)).toMatchObject({ plan: readTrip(db, TRIP).plan, places: readTrip(db, TRIP).places, loose: readTrip(db, TRIP).loose });
	expect({ ...exportTrips(copy), exported: all.exported }).toEqual(all);
	expect(() => rebuildTrips(copy, all)).toThrow('has trips already');
	// The vault completes the places again.
	expect(importBundle(copy, parseBundle(sample), () => {})).toMatchObject({ places: { changed: 3 }, items: { changed: 1 }, trips: { refused: 1 } });
});

test('a rebuild never drops a column that it does not know', () => {
	const all = exportTrips(filled());
	all.trips[0]!.revisions[0]!.colour = 'blue';
	const copy = empty();
	expect(() => rebuildTrips(copy, all)).toThrow('a column that trip_plans does not have');
	expect(tripTables(copy).trips).toEqual([]);
});

test('the export has the places that a trip uses and no other', () => {
	const all = exportTrips(filled());
	expect(all.places.map((p) => p.name).sort()).toEqual(['Harbour Museum', 'Old Lighthouse', 'Pier Hotel']);
	expect(all.places.find((p) => p.id === MUSEUM)).toEqual({ id: MUSEUM, name: 'Harbour Museum', kind: 'museum', coordinates: ['10.5', '-20.25'], trips: [TRIP] });
	expect(JSON.stringify(all.places)).not.toContain('Closed on Monday');
});

test('each trip has a Markdown file, also with fields of a newer release', () => {
	const db = filled();
	const files = exportFiles(db, exportTrips(db));
	const names = files.map((file) => file.name);
	expect(names[0]).toBe('trips.json');
	expect(names.slice(1).sort()).toEqual(['2030-05-01 Lumen Bay in May.md', '2031-01-01 Newer.md', 'No date Same name 2.md', 'No date Same name.md']);
	const bay = files.find((file) => file.name.includes('Lumen'))!.text;
	for (const line of ['# Lumen Bay in May', '### 2030-05-01 · Harbour', '##### Harbour Museum (10.5, -20.25)', '##### Dinner', '- **Cost:** €45.50', '> # Not a heading', '- **Dog friendly:** No', '- [x] 2 × Prüflampe', '- [ ] 1 × Snacks', '## Original notes from the vault'])
		expect(bay.split('\n')).toContain(line);
	const newer = files.find((file) => file.name.includes('Newer'))!.text;
	for (const line of ['#### Attic', '- **Beds:** 3', '- **Near:** Old Lighthouse']) expect(newer.split('\n')).toContain(line);
	expect(files.filter((file) => file.text.includes('**Deleted in the app:**'))).toHaveLength(1);
	// While the vault owns the trips, the file shows the note and the JSON keeps the changes.
	db.run("update record_owners set owner = 'vault' where kind = 'trips'");
	const [json, ...rest] = exportFiles(db, exportTrips(db));
	expect(rest.find((file) => file.name.includes('Lumen'))!.text).not.toContain('Dinner');
	expect(json!.text).toContain('Dinner');
});
