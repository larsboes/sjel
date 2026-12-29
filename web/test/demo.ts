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
const finance = {
	schema_version: 1,
	generated: new Date().toISOString(),
	net_worth: {
		as_of: '2026-12-28',
		complete: true,
		total_eur: '42000.00',
		assets_eur: '43000.00',
		debts_eur: '-1000.00',
		by_kind: [
			{ kind: 'cash', total_eur: '8000.00', share_pct: '19.0' },
			{ kind: 'securities', total_eur: '35000.00', share_pct: '81.0' }
		],
		accounts: [
			{ id: 'bank-a', name: 'Checking', kind: 'cash', value_eur: '8000.00', as_of: '2026-12-28', days_old: 0, source: 'csv', stale: false, institution: 'Example Bank' },
			{ id: 'broker-a', name: 'Brokerage', kind: 'securities', value_eur: '35000.00', as_of: '2026-12-28', days_old: 0, source: 'snapshot', stale: false, institution: 'Example Broker' }
		],
		gaps: [],
		companies: [
			{ name: 'Harbor ETF', value_eur: '20000.00', share_pct: '57.1', gain_eur: '3000.00', positions: 1 },
			{ name: 'Northwind Corp', value_eur: '15000.00', share_pct: '42.9', gain_eur: '2500.00', positions: 1 }
		],
		positions: [
			{ name: 'Harbor World ETF', isin: 'IE0000000002', account: 'broker-a', company: 'Harbor ETF', value_eur: '20000.00', gain_eur: '3000.00', share_pct: '57.1' },
			{ name: 'Northwind Share', isin: 'US0000000001', account: 'broker-a', company: 'Northwind Corp', value_eur: '15000.00', gain_eur: '2500.00', share_pct: '42.9' }
		]
	},
	risk: {
		as_of: '2026-12-28',
		complete: true,
		securities_eur: '35000.00',
		net_worth_eur: '42000.00',
		effective_holdings: '1.9',
		companies: [
			{ name: 'Harbor ETF', value_eur: '20000.00', share_pct: '57.1', exposure_eur: '20000.00', exposure_pct: '57.1', fund: true },
			{ name: 'Northwind Corp', value_eur: '15000.00', share_pct: '42.9', exposure_eur: '15000.00', exposure_pct: '42.9', fund: false }
		],
		derivatives: [],
		crashes: [{ fall_pct: '20.0', securities_after_eur: '28000.00', loss_eur: '7000.00', loss_pct: '20.0', net_worth_after_eur: '35000.00', knocked_out: [] }],
		single_falls: [{ name: 'Northwind Corp', fall_pct: '30.0', loss_eur: '4500.00', loss_pct: '10.7', knocked_out: [] }],
		gaps: []
	},
	guide: null,
	tax_year: null,
	plan: null,
	overview: null
};
const machine = {
	schema_version: 1,
	generated: new Date().toISOString(),
	ports: [{ title: 'Dev server', process: 'bun', endpoints: ['127.0.0.1:5180'], exposure: 'local', owner: 'user', attention: false }],
	services: [{ title: 'Snapshot job', label: 'local.sjel.web-snapshots', kind: 'LaunchAgent', state: 'running', owner: 'sjel', attention: false }],
	outdated: [{ name: 'example-cli', kind: 'formula', current: '1.0.0', latest: '1.1.0' }]
};
const storage = {
	schema_version: 1,
	generated: new Date().toISOString(),
	free_bytes: 180_000_000_000,
	total_bytes: 500_000_000_000,
	rows: [
		{ label: 'Developer caches', bytes: 42_000_000_000, group: 'Caches', delta_bytes: 1_200_000_000 },
		{ label: 'Documents', bytes: 18_000_000_000, group: 'Files', delta_bytes: 0 }
	]
};
for (const [name, content] of Object.entries({ decisions, stack, stars, tasks, notes, atlas, finance, machine, storage }) as [SnapshotName, object][])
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
