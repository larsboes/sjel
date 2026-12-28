/**
 * Fills a data folder with invented records, overview files, a scan and trips that were made in the app, to try the
 * pages. web/smoke opens every page with it. The imported trip still belongs to the vault, so it is read-only:
 *
 *   bun test/demo.ts <new data folder> && bun test/serve.ts <data folder>
 *
 * It refuses a folder that has a database, so it never changes real records.
 */
import { existsSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { migrate, openDatabase } from '../src/lib/server/database.js';
import { SnapshotStore } from '../src/lib/server/overview/snapshots.js';
import type { SnapshotName } from '../src/lib/server/overview/schemas.js';
import { importBundle, parseBundle } from '../src/lib/server/records/import.js';
import { createRecord } from '../src/lib/server/records/edit.js';
import { records } from '../src/lib/server/records/migrations.js';
import { rooms } from '../src/lib/server/rooms/migrations.js';
import { storeScan } from '../src/lib/server/rooms/store.js';
import { trips } from '../src/lib/server/trips/migrations.js';
import { changePacking, changeTrip, createTrip, readTrip } from '../src/lib/server/trips/service.js';
import { blankItem, type ItemChanges, type Operation } from '../src/lib/trips/model.js';
import { addDays, localTime } from '../src/lib/trips/time.js';
import { decisions, scan, stack, stars } from './fixtures.js';

const folder = process.argv[2];
if (!folder) throw new Error('Usage: bun test/demo.ts <new data folder>');
const file = join(folder, 'sjel.sqlite');
if (existsSync(file)) throw new Error('This folder has a database already.');
mkdirSync(folder, { recursive: true });
const db = openDatabase(file);
migrate(db, [records, trips, rooms]);

mkdirSync(join(folder, 'snapshots'));
const snapshots = new SnapshotStore(join(folder, 'snapshots'));
const tasks = {
	schema_version: 1,
	generated: new Date().toISOString(),
	tasks: [{ path: 'Projects/Demo/Tasks/Check the station map.md', priority: 1, due: null, doing: true }]
};
const project = (id: string, more: object = {}) => ({ id, vault: 'Demo', status: 'active', priority: null, next: '', summary: '', body: '', ...more });
const notes = {
	schema_version: 1,
	generated: new Date().toISOString(),
	notes: [
		project('Projects/Demo/Demo', {
			priority: 1,
			summary: 'An invented project with every part of a note.',
			next: 'Check the [[Check the station map|station map]], then buy the tickets.',
			body: '# Demo\n\n**One plan for the summer.** See [[Garden]] and `bun test`.\n\n## Order\n\n1. [x] Choose a date\n2. [ ] Book the hut\n   before the end of the month\n\n## Costs\n\n| Part | Price |\n|---|---|\n| Hut | 120 |\n'
		}),
		project('Projects/Demo/Garden/Garden', { next: 'Order the seeds.' }),
		project('Projects/Demo/Someday', { status: 'idea', summary: 'Only an idea.' }),
		project('Workshop/Bench', { next: 'Sand the top.' })
	]
};
const atlas = {
	schema_version: 1,
	generated: new Date().toISOString(),
	files: [{ name: 'atlas.yaml', content: await Bun.file(join(import.meta.dir, '../samples/atlas.yaml')).text() }]
};
for (const [name, content] of Object.entries({ decisions, stack, stars, tasks, notes, atlas }) as [SnapshotName, object][])
	snapshots.put(name, Buffer.from(JSON.stringify(content)));
storeScan(db, 'demo', scan());

const sample = await Bun.file(join(import.meta.dir, '../../records-export/sample.json')).json();
const record = (kind: string, id: string, name: string, fields: object) => ({ id, source: `Demo/${kind}/${name}.md`, name, fields, text: '', links: [] });
const place = (id: string, name: string, kind: string, coordinates?: string[]) => record('Places', id, name, { kind, coordinates });
const gear = (id: string, name: string, category: string, pack_location: string, weight_g: number | null, more: object = {}) =>
	record('Items', id, name, { category, pack_location, weight_g, status: 'owned', packable: 'yes', trip_types: ['all'], ...more });
sample.places.push(
	place('p-hotel', 'Salt House', 'hotel', ['38.7', '-9.4']),
	place('p-market', 'Tide Market', 'food', ['38.71', '-9.41']),
	place('p-cliff', 'Cliff Path', 'walk', ['38.74', '-9.47']),
	place('p-cafe', 'Café Lantern', 'food'),
	place('p-tower', 'Signal Tower', 'sight', ['38.69', '-9.42'])
);
sample.items.push(
	gear('g-shirt', 'Merino T-shirt', 'clothing', 'main', 150, { quantity: 6 }),
	gear('g-jacket', 'Rain Jacket', 'clothing', 'wearing', 320, { trip_types: ['hiking', 'city'] }),
	gear('g-boots', 'Hiking Boots', 'clothing', 'wearing', 980, { trip_types: ['hiking'] }),
	gear('g-swim', 'Swim Shorts', 'clothing', 'main', 180, { trip_types: ['beach'] }),
	gear('g-charger', 'USB-C Charger', 'electronics', 'carry-on', 110),
	gear('g-headphones', 'Headphones', 'electronics', 'carry-on', 254),
	gear('g-wash', 'Wash Bag', 'care', 'main', null),
	gear('g-bottle', 'Water Bottle', 'kitchen', 'carry-on', 210, { trip_types: ['hiking'] }),
	gear('g-shelf', 'Oak Shelf', 'furniture', '', null, { status: 'wishlist', packable: 'no', trip_types: [], width_cm: 80, depth_cm: 30, height_cm: 180, priority: 1, price_eur: 149 })
);
sample.people.push(
	record('People', 'h-ada', 'Ada Example', { relation: 'Friend', role: 'Engineer', company: 'Example Works', last_contact: '2026-05-01', interests: ['Maps', 'Boats'], linkedin: 'https://people.example/ada', summary: 'Invented person.' }),
	record('People', 'h-ben', 'Ben Sample', { role: 'Baker' })
);
importBundle(db, parseBundle(sample), () => {});
// The trip of the vault stays read-only. The other kinds belong to the app.
db.run("update record_owners set owner = 'app' where kind <> 'trips'");

const today = localTime(Date.now(), 'Europe/Lisbon').date;
const start = addDays(today, -1);
const id = createTrip(db, { title: 'Six days on the Salt Coast', start, end: addDays(start, 5), timezone: 'Europe/Lisbon', currency: 'EUR' });
const { plan } = readTrip(db, id);
const mail = { id: 'mail', title: 'Booking email', url: '', notes: '' };
const sure: ItemChanges = { state: 'confirmed', source_ids: ['mail'] };
const add = (day: number, key: string, changes: ItemChanges): Operation => ({ type: 'add_item', day_id: plan.days[day]!.id, item: blankItem(key, plan, changes) });
changeTrip(db, id, {
	base_revision: 1,
	summary: 'Demo',
	operations: [
		{ type: 'add_source', source: mail },
		{ type: 'update_trip', changes: { status: 'booked', budget_minor: 120000, types: ['hiking'], notes: 'Slow days. One plan before noon, one after.\n\n- Ask about the **ferry** in bad weather' } },
		{ type: 'update_day', day_id: plan.days[0]!.id, changes: { title: 'Arrival' } },
		{ type: 'update_day', day_id: plan.days[1]!.id, changes: { title: 'Old town' } },
		{ type: 'update_day', day_id: plan.days[2]!.id, changes: { title: 'Cliffs' } },
		add(0, 'flight', { kind: 'transport', title: 'Flight ZZ 101', location: 'Example City', destination: 'Salt Coast', time: '10:35', end_time: '12:50', timezone: 'Europe/Berlin', end_timezone: 'Europe/Lisbon', cost_minor: 18900, booking: 'DEMO42', ...sure }),
		add(0, 'hotel', { kind: 'stay', place_id: 'p-hotel', time: '15:00', end_time: '11:00', end_days: 3, cost_minor: 38700, ...sure }),
		add(1, 'market', { place_id: 'p-market', time: '09:30', end_time: '10:45', cost_minor: 1500, state: 'estimated' }),
		add(1, 'tower', { place_id: 'p-tower', time: '11:30', end_time: '13:00', cost_minor: 1200, state: 'estimated' }),
		add(1, 'lunch', { place_id: 'p-cafe', time: '12:45' }),
		add(1, 'boat', { title: 'Boat along the coast', time: '16:00', end_time: '18:30', location: 'North Pier', cost_minor: 4500, notes: 'Cancelled in strong wind.' }),
		add(1, 'tram', { kind: 'transport', title: 'Coast tram', time: '16:10', end_time: '17:00', cost_minor: 600, alternative_to: 'boat' }),
		add(1, 'dinner', { title: 'Dinner somewhere new' }),
		add(2, 'cliff', { place_id: 'p-cliff', time: '08:30', end_time: '13:15' }),
		add(4, 'bus', { kind: 'transport', title: 'Bus to the lakes', location: 'Salt Coast', destination: 'Three Lakes', time: '10:00', end_time: '12:20', cost_minor: 2400 })
	]
});
const line = (key: string, item_id: string | null, count = 1, packed = false, name = '') => ({ id: key, item_id, name, count, packed });
changePacking(db, id, { type: 'add', entries: [line('l1', 'g-shirt', 5, true), line('l2', 'g-boots', 1, true), line('l3', 'g-charger'), line('l4', 'g-wash'), line('l5', null, 1, false, 'Snacks for the flight')] });
createTrip(db, { title: 'Winter cabin', start: addDays(today, 60), end: addDays(today, 64), timezone: 'Europe/Berlin', currency: 'EUR' });
createTrip(db, { title: 'Night trains, someday', start: null, end: null, timezone: 'Europe/Berlin', currency: 'EUR' });
createRecord(db, 'tasks', 'demo', {
	id: '33333333-3333-4333-8333-333333333333', name: 'Send the invented tax form',
	values: { project: 'Demo', priority: 'now', due: addDays(today, -1), summary: 'An invented task with steps.' },
	text: '- [ ] Find the papers\n- [ ] Fill in the form\n\nThe **blue** folder has them.'
});
db.close();
console.log(`/trips/${id}`);
