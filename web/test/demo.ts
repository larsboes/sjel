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
import { own, planned, sample as financeSample } from './finance-sample.js';
import type { SnapshotName } from '../src/lib/server/overview/schemas.js';
import { importBundle, parseBundle } from '../src/lib/server/records/import.js';
import { createRecord, saveHours } from '../src/lib/server/records/edit.js';
import { sizeFor, tidy, type Placed } from '../src/lib/life/layout.js';
import { storePicture as storeGearPicture } from '../src/lib/server/gear/pictures.js';
import { storePicture, storeSmall } from '../src/lib/server/life/pictures.js';
import { recordDay } from '../src/lib/server/finance/history.js';
import { saveIdea } from '../src/lib/server/finance/ideas.js';
import { finance as financeArea } from '../src/lib/server/finance/migrations.js';
import { finance as financeShape } from '../src/lib/server/overview/finance.js';
import { records } from '../src/lib/server/records/migrations.js';
import { rooms } from '../src/lib/server/rooms/migrations.js';
import { storeScan } from '../src/lib/server/rooms/store.js';
import { trips } from '../src/lib/server/trips/migrations.js';
import { changePacking, changeTrip, createTrip, readTrip } from '../src/lib/server/trips/service.js';
import { blankItem, blankOption, type ItemChanges, type Operation } from '../src/lib/trips/model.js';
import { addDays, localTime } from '../src/lib/trips/time.js';
import { decisions, scan, stack as smallStack, stars as smallStars } from './fixtures.js';
import { addJourneys } from './journeys.js';
import { large, largeLife } from './large.js';

/** `SJEL_DEMO_PLAN=1` shows Investments after the owner decided on a plan. */
/** `SJEL_DEMO_LARGE=1300` fills the technology graph with that many invented packages, and adds 550 records of a life. */
const size = Number(process.env.SJEL_DEMO_LARGE);
const { stack, stars } = size ? large(size) : { stack: smallStack, stars: smallStars };
const more = size ? largeLife(550, [...new Set(stars.packages.flatMap((p) => p.uses.map((u) => u.by)))]) : null;
const folder = process.argv[2];
if (!folder) throw new Error('Usage: bun test/demo.ts <new data folder>');
const file = join(folder, 'sjel.sqlite');
if (existsSync(file)) throw new Error('This folder has a database already.');
mkdirSync(folder, { recursive: true });
const db = openDatabase(file);
migrate(db, [records, trips, rooms, financeArea]);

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
		// Its state is a record, which the end of this file makes.
		project('Projects/Demo/Garden/Garden', { record: '99999999-0000-4000-8000-000000000000', body: '# Garden\n\nTomatoes along the south wall.\n' }),
		project('Projects/Demo/Someday', { status: 'idea', summary: 'Only an idea.' }),
		project('Workshop/Bench', { vault: '', next: 'Sand the top.' }),
		// Each has the name of a repository.
		project('Workshop/Auto', { vault: '', next: 'Update the brakes.' }),
		project('Workshop/Bakery', { vault: '', next: 'Send the first draft.' }),
		// Their folder has the name of a repository.
		project('Auto/Roof', { vault: '', priority: 1, next: 'Order the canvas.' }),
		project('Auto/Paint', { vault: '', status: 'later', next: 'Choose the colour.' })
	]
};
const written = new Date().toLocaleDateString('sv');
const journal = {
	schema_version: 1,
	generated: new Date().toISOString(),
	vault: 'Demo',
	root: 'Journal',
	notes: [
		{ id: 'Journal', type: 'moc', summary: 'The start of the invented journal.', status: '', body: '# Journal\n\n[[2030-05]]\n' },
		{ id: `Monthly/${written.slice(0, 7)}`, type: 'journal', summary: '', status: '', body: `\n# This month\n\n## Log\n\n- ${written} 08:15 Walked along the *harbor* before breakfast.\n- ${written} 21:40 Long talk about the garden.\n\n  We start with the **tomatoes**.\n` },
		{ id: 'Monthly/2030-05', type: 'journal', summary: 'Two weeks by the sea and the first swim of the year.', status: '', body: '# May 2030\n\n> [!tip] What worked\n> Leaving the phone at home.\n>\n> - Two books\n> - One long letter\n\n---\n\n## The sea\n\nCold water, warm stones. See [[Journal/Reflections/Slow mornings|slow mornings]] and [[North Pier]].\n\n| Day | Water |\n|---|---|\n| Monday | 14 °C<br>windy |\n' },
		{ id: 'Monthly/2030-04', type: 'journal', summary: 'Rain, and a new bench.', status: '', body: '# April 2030\n\nBuilt the bench.\n' },
		{ id: 'Yearly/2030', type: 'journal', summary: '', status: '', body: '# 2030\n\nA calm year.\n' },
		{ id: 'Reflections/Slow mornings', type: 'note', summary: 'Why the first hour stays empty.', status: 'active-practice', body: '# Slow mornings\n\n> The first hour belongs to nobody.\n' }
	]
};
/** Two one-coloured pictures, as the Studio sends its drawings. */
const studio = {
	schema_version: 1,
	generated: new Date().toISOString(),
	next: 'ask the landlord about a sign at the door.',
	goal: 'find out whether a turning model sells more bread.',
	sections: {
		steps: '1. [x] Rent a room.\n2. [ ] Agreement with the first client. Waits for: the landlord.\n3. [ ] Starter kit for a [website](site.md). Waits for: step 2.\n4. [ ] Logo, some day.',
		questions: '- [ ] Which offer comes first?',
		shape: '- **Offer:** a website with a tool behind it.',
		order: '1. [x] **A bakery that turns**\n2. [ ] **One loaf to turn**',
		result: '| Question | Answer |\n|---|---|\n| Is it smooth? | On a laptop, yes. |',
		tests: '1. [ ] Show it to a baker.',
		counts: '- the page works without 3D'
	},
	pictures: [
		{ id: '00000000000000a1', caption: 'The bakery at dawn', type: 'image/png', base64: 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNwqOgBAAJAAUU2AQjJAAAAAElFTkSuQmCC' },
		{ id: '00000000000000a2', caption: 'One loaf', type: 'image/png', base64: 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPY1xMFAAOwAaVMl3H5AAAAAElFTkSuQmCC' }
	]
};
/** One template is a project of its own, and one is only a list. */
const [firstUser, ...otherUsers] = [...new Set(stack.technologies.flatMap((t) => t.projects.map((p) => p.name)))];
const templates = {
	schema_version: 1,
	generated: new Date().toISOString(),
	templates: [
		{ name: 'Site starter', summary: 'An invented small website', source: firstUser, uses: [stack.technologies[1]!.name], projects: ['clients/bakery', ...otherUsers.slice(0, 5)] },
		{ name: 'Data starter', summary: 'An invented service with a store', uses: [stack.technologies[1]!.name, 'Btea'], projects: [firstUser!, ...otherUsers.slice(5, 8)] }
	]
};
const nightly = { schema_version: 1, generated: new Date().toISOString(), failed: ['web'] };
const atlas = {
	schema_version: 1,
	generated: new Date().toISOString(),
	files: [{ name: 'atlas.yaml', content: await Bun.file(join(import.meta.dir, '../samples/atlas.yaml')).text() }]
};
const finance = {
	...financeSample,
	...own,
	...(process.env.SJEL_DEMO_PLAN ? planned : {}),
	generated: new Date().toISOString(),
	tax_year: {
		year: 2026,
		as_of: '2026-12-28',
		complete: false,
		allowance_eur: '1000.00',
		ordered_eur: '800.00',
		used_eur: '300.00',
		unassigned_eur: '200.00',
		institutions: [
			{ name: 'Example Bank', interest_eur: '300.00', dividends_eur: '0.00', tax_booked_eur: '0.00', income_to: '2026-12-28', order_eur: '800.00', used_eur: '300.00', left_eur: '500.00', stock_loss_eur: null, other_loss_eur: null, status_as_of: null, months: [] }
		],
		gaps: [{ institution: null, text: 'Example Broker has no exemption order.' }]
	},
	tax_returns: {
		as_of: '2026-12-28',
		returns: [
			{
				year: 2025, duty: 'unknown', state: 'collecting', next: 'Ask Example Works for the certificate', filed_on: null,
				due: '2026-07-31', days_left: -150, voluntary_until: '2029-12-31', missing: 1,
				documents: [
					{ name: 'Wage tax certificate', from: 'Example Works', state: 'missing' },
					{ name: 'Annual tax statement', from: 'Example Bank', state: 'have' }
				]
			},
			{ year: 2026, duty: 'required', state: 'collecting', next: null, filed_on: null, due: '2027-08-02', days_left: 217, voluntary_until: '2031-01-02', documents: [], missing: 0 },
			{ year: 2024, duty: 'voluntary', state: 'filed', next: null, filed_on: '2025-05-02', due: null, days_left: null, voluntary_until: '2029-01-02', documents: [], missing: 0 }
		]
	},
	plan: {
		as_of: '2026-12-28',
		from: '2026-12-01',
		decisions: [
			{ id: 'reserve', title: 'Fill the reserve first?', state: 'open', due: '2026-12-31', days_left: 3, choice: null, note: null, options: [{ name: 'Yes', recommended: true, pros: ['Safe'], cons: ['Slower'] }] }
		],
		gaps: []
	},
	overview: {
		categories: [{ category: 'Groceries', monthly_avg: '300.00', total: '900.00', change_pct: null }],
		upcoming: []
	},
	// Twelve invented months. The ledger starts in the second one.
	year: [0, 1850, 2100, 1920, 2640, 1780, 2010, 3120, 1690, 1890, 2230, 2000].map((spent, i) => ({
		month: `${i ? 2026 : 2025}-${String(i || 12).padStart(2, '0')}`, income: '3000.00', spending: `${spent}.00`, net: `${3000 - spent}.00`, rows: spent ? 40 : 0, statement_checked: i > 6
	}))
};
const daysAgo = (days: number) => new Date(Date.now() - days * 86_400_000).toISOString();
const backups = {
	schema_version: 1,
	generated: daysAgo(0),
	backups: [
		{ name: 'Web app', since: daysAgo(40), checked: daysAgo(0), runs: Array.from({ length: 30 }, (_, i) => daysAgo(i)).filter((_, i) => i !== 9) },
		{ name: 'Vault', since: daysAgo(18), checked: daysAgo(0), runs: Array.from({ length: 19 }, (_, i) => daysAgo(i)).filter((_, i) => i !== 3 && i !== 4) }
	]
};
const machine = {
	schema_version: 1,
	generated: new Date().toISOString(),
	ports: [{ title: 'Dev server', process: 'bun', endpoints: ['127.0.0.1:5180'], exposure: 'local', owner: 'user', attention: false }],
	services: [{ title: 'Snapshot job', label: 'local.sjel.web-snapshots', kind: 'LaunchAgent', state: 'running', owner: 'sjel', attention: false }],
	outdated: [
		{ name: 'example-cli', kind: 'formula', current: '1.0.0', latest: '1.1.0' },
		{ name: 'delta', kind: 'formula', current: '3', latest: '4' }
	]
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
const minutesAgo = (minutes: number) => Date.now() - minutes * 60_000;
/** What happens now. `own/shed` is only here, as a repository without a package is. */
const repository = (path: string, more: object = {}) => ({ path, branch: 'main', commit: null, changed: 0, ahead: 0, agents: [], checks: null, release: null, ...more });
const activity = {
	schema_version: 1,
	generated: new Date().toISOString(),
	problems: [],
	repos: [
		repository('own/auto', {
			commit: { id: 'a1b2c3d', subject: 'Draw the dashboard without a flicker', at: minutesAgo(12) },
			changed: 3,
			ahead: 1,
			agents: [
				{ agent: 'claude', title: 'Repair the speedometer', turn: 'agent', live: true, at: minutesAgo(1) },
				{ agent: 'pi', title: 'Name the parts of the engine', turn: 'yours', live: true, at: minutesAgo(25) },
				{ agent: 'claude', title: 'Count the wheels', turn: 'yours', live: false, at: minutesAgo(90) }
			],
			checks: { state: 'passed', commit: 'a1b2c3d', at: minutesAgo(4), url: 'https://github.com/example/auto/commit/a1b2c3d/checks' },
			release: { name: 'v2030.01.02', at: minutesAgo(60 * 20), url: 'https://github.com/example/auto/releases/tag/v2030.01.02' }
		}),
		repository('clients/bakery', {
			commit: { id: 'b2c3d4e', subject: 'Show the opening hours', at: minutesAgo(60 * 5) },
			checks: { state: 'failed', commit: 'b2c3d4e', at: minutesAgo(20), url: 'https://github.com/example/bakery/actions/runs/1' }
		}),
		repository('own/shed', {
			commit: { id: 'c3d4e5f', subject: 'Hang the door', at: minutesAgo(3) },
			checks: { state: 'running', commit: 'c3d4e5f', at: minutesAgo(1), url: 'https://github.com/example/shed/commit/c3d4e5f/checks' }
		})
	],
	jobs: [{ name: 'web-snapshots', state: 'ok', exit: 0 }, { name: 'night-check', state: 'failed', exit: 1 }],
	nodes: [
		{ name: 'node-a', state: 'on', on_demand: false, generated: minutesAgo(2), alerts: 0, failed: 0, services: [{ name: 'sjel-web', state: 'active' }] },
		{ name: 'pc', state: 'off', on_demand: true, generated: null, alerts: 0, failed: 0, services: [] }
	]
};
for (const [name, content] of Object.entries({ decisions, stack, stars, tasks, notes, journal, nightly, backups, atlas, templates, finance, machine, storage, activity, studio }) as [SnapshotName, object][])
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
	gear('g-boots', 'Hiking Boots', 'clothing', 'wearing', 980, { trip_types: ['hiking'], location: 'Hall' }),
	gear('g-swim', 'Swim Shorts', 'clothing', 'main', 180, { trip_types: ['beach'] }),
	gear('g-charger', 'USB-C Charger', 'electronics', 'carry-on', 110, { location: 'Study' }),
	gear('g-headphones', 'Headphones', 'electronics', 'carry-on', 254),
	gear('g-wash', 'Wash Bag', 'care', 'main', null, { location: 'Bathroom' }),
	gear('g-bottle', 'Water Bottle', 'kitchen', 'carry-on', 210, { trip_types: ['hiking'] }),
	gear('g-shelf', 'Oak Shelf', 'furniture', '', null, { status: 'wishlist', packable: 'no', trip_types: [], width_cm: 80, depth_cm: 30, height_cm: 180, priority: 1, price_eur: 149 }),
	gear('g-lamp', 'Reading Lamp', 'furniture', '', null, { status: 'wishlist', packable: 'no', trip_types: [], price_eur: 39 }),
	gear('g-tent', 'Trail Tent', 'outdoor', '', null, { status: 'wishlist', packable: 'no', trip_types: [] })
);
sample.people.push(
	record('People', 'h-ada', 'Ada Example', { relation: 'Friend', role: 'Engineer', company: 'Example Works', last_contact: '2026-05-01', interests: ['Maps', 'Boats'], linkedin: 'https://people.example/ada', summary: 'Invented person.' }),
	record('People', 'h-ben', 'Ben Sample', { role: 'Baker', can_host: 'yes', coordinates: ['38.78', '-9.35'] }),
	record('People', 'h-cleo', 'Cleo Demo', { relation: 'Friend', last_contact: '2026-11-20', summary: 'Invented person.' })
);
if (more) for (const kind of ['places', 'items', 'trips'] as const) sample[kind].push(...more[kind]);
importBundle(db, parseBundle(sample), () => {});
// The trip of the vault stays read-only. The other kinds belong to the app.
db.run("update record_owners set owner = 'app' where kind <> 'trips'");

const today = localTime(Date.now(), 'Europe/Lisbon').date;
const start = addDays(today, -1);
const id = createTrip(db, { title: 'Six days on the Salt Coast', start, end: addDays(start, 5), timezone: 'Europe/Lisbon', currency: 'EUR' });
snapshots.put('films', Buffer.from(JSON.stringify({
	schema_version: 1, generated: new Date().toISOString(),
	films: [{ id: 'salt', title: 'Salt air', month: start.slice(0,7), status: 'Delivered', points: [{ lat: 38.7, lon: -9.4 }] }, ...addJourneys(db, today), ...(more?.films ?? [])]
})));
db.query("insert into explore_changes (source,target,relation,active,changed_at,login) values (?,?,?,1,?,'demo')").run('film:salt','trip:'+id,'film',today);
const { plan } = readTrip(db, id);
const mail = { id: 'mail', title: 'Booking email', url: '', notes: '' };
const ticket = { id: 'ticket-demo', title: 'Ticket ZZ101', url: '', notes: 'Atlas/Events/Trips/Tickets/ZZ101-ticket.pdf' };
const sure: ItemChanges = { state: 'confirmed', source_ids: ['mail'] };
const add = (day: number, key: string, changes: ItemChanges): Operation => ({ type: 'add_item', day_id: plan.days[day]!.id, item: blankItem(key, plan, changes) });
changeTrip(db, id, {
	base_revision: 1,
	summary: 'Demo',
	operations: [
		{ type: 'add_source', source: mail },
		{ type: 'add_source', source: ticket },
		{ type: 'add_question', question: { id: 'q-ferry', text: 'Take the ferry back, or the bus?', answer: '' } },
		{ type: 'add_option', option: blankOption('lake-hut', plan, { kind: 'stay', title: 'Hut at the first lake', price_minor: 6200, price_note: 'per night', state: 'estimated' }) },
		{ type: 'add_option', option: blankOption('lake-inn', plan, { kind: 'stay', title: 'Three Lakes Inn', price_minor: 9400, price_note: 'per night', state: 'estimated' }) },
		{ type: 'update_trip', changes: { status: 'booked', budget_minor: 120000, types: ['hiking'], notes: 'Slow days. One plan before noon, one after.\n\n- Ask about the **ferry** in bad weather' } },
		{ type: 'update_day', day_id: plan.days[0]!.id, changes: { title: 'Arrival' } },
		{ type: 'update_day', day_id: plan.days[1]!.id, changes: { title: 'Old town' } },
		{ type: 'update_day', day_id: plan.days[2]!.id, changes: { title: 'Cliffs' } },
		add(0, 'flight', { kind: 'transport', title: 'Flight ZZ 101', location: 'Example City', destination: 'Salt Coast', time: '10:35', end_time: '12:50', timezone: 'Europe/Berlin', end_timezone: 'Europe/Lisbon', cost_minor: 18900, booking: 'DEMO42', state: 'confirmed', source_ids: ['ticket-demo'] }),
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
// Invented goals and a board. The pictures are drawn, not photos: test/pictures.
const picture = async (name: string) => {
	const bytes = await Bun.file(join(import.meta.dir, 'pictures', `${name}.jpg`)).bytes();
	const { id } = storePicture(folder, bytes);
	storeSmall(folder, id, bytes);
	return id;
};
for (const [item, drawn] of [['g-boots', 'peaks'], ['g-swim', 'sea']] as const) storeGearPicture(db, folder, item, await Bun.file(join(import.meta.dir, 'pictures', `${drawn}.jpg`)).bytes());
const idOf = (kind: number | string, n: number) => `${String(kind).repeat(8)}-0000-4000-8000-${String(n).padStart(12, '0')}`;
const board: [area: string, name: string, picture: string, ratio: number][] = [
	['travel', 'Quiet above the clouds', 'peaks', 1.25], ['home', 'Warm light, few things', 'cabin', 1.25], ['people', 'Say yes first, then learn how.', '', 0.7],
	['travel', 'Mornings like this', 'sea', 1.25], ['body', 'Walk before the hard question', 'forest', 1.25], ['home', 'Fewer things, used for longer.', '', 0.7]
];
changeTrip(db, id, { base_revision: readTrip(db, id).revision, summary: 'Picture', operations: [{ type: 'update_trip', changes: { picture: await picture('sea') } }] });
const spots: Placed[] = tidy(board.map(([area, , , ratio], n) => ({ id: idOf(4, n), area, box: { x: 0, y: 0, ...sizeFor(ratio) } })));
for (const [n, [area, name, drawn]] of board.entries()) {
	const { box } = spots.find(({ id }) => id === idOf(4, n))!;
	const place = Object.fromEntries(Object.entries(box).map(([key, value]) => [key, String(value)]));
	createRecord(db, 'pins', 'demo', { id: idOf(4, n), name, values: { area, ...(drawn ? { why: name, picture: await picture(drawn) } : { line: name }), ...place }, text: '' });
}
const year = Number(today.slice(0, 4));
const goal = (n: number, name: string, values: Record<string, unknown>) => createRecord(db, 'goals', 'demo', { id: idOf(5, n), name, values, text: '' });
goal(0, 'Cross the high route in summer', { area: 'travel', focus: 'yes', by: String(year + 1), pins: [idOf(4, 0), idOf(4, 3)], why: 'I want to carry little and stay out for days.', done_when: 'Six huts, one bag under seven kilos.', links: [`/trips/${id}`] });
goal(1, 'A flat that is finished', { area: 'home', focus: 'yes', by: String(year + 1), pins: [idOf(4, 1)], links: ['/projects/plan/Projects/Demo/Demo'], why: 'I want to invite people without tidying first.' });
goal(2, 'Climb twice a week', { area: 'body', focus: 'yes', pins: [idOf(4, 4)] });
goal(3, 'Speak a third language', { area: 'people' });
goal(4, 'Run ten kilometres', { area: 'body', by: String(year - 1) });
goal(5, 'Ship the first version', { area: 'work', by: String(year - 1) });
const step = (n: number, of: number, name: string, status = 'open') => createRecord(db, 'tasks', 'demo', { id: idOf(6, n), name, values: { goal: idOf(5, of), status }, text: '' });
createRecord(db, 'projects', 'demo', { id: idOf(9, 0), name: 'Garden', values: { priority: '2', next: 'Order the seeds.', goal: idOf(5, 1) }, text: '' });
createRecord(db, 'projects', 'demo', { id: idOf(9, 1), name: 'Learn to sail', values: { status: 'later', next: 'Ask for a trial day.' }, text: '' });
step(0, 0, 'Book the first two huts');
step(1, 0, 'Choose the week', 'done');
step(2, 1, 'Measure the wall for the shelf');
createRecord(db, 'tasks', 'demo', { id: idOf(6, 3), name: 'A shelf that folds away', values: { status: 'idea', summary: 'Seen in an invented shop.' }, text: '' });
const workday = { work: ['09:00-12:30', '13:00-17:00'], free: ['18:00-21:30'] };
saveHours(db, 'demo', [
	...['mon', 'tue', 'wed', 'thu'].map((weekday) => ({ weekday, revision: null, parts: workday })),
	{ weekday: 'fri', revision: null, parts: { work: ['09:00-14:00'], free: ['15:00-20:00'] } },
	{ date: addDays(today, 1), revision: null, parts: { work: [], free: ['10:00-22:00'] } }
]);
// For the weekly review: work with and without a time, and a project without a next step.
createRecord(db, 'tasks', 'demo', { id: idOf(6, 4), name: 'Oil the garden gate', values: { due: addDays(today, 4), minutes: '45' }, text: '' });
createRecord(db, 'tasks', 'demo', { id: idOf(6, 5), name: 'Write to the invented boat club', values: { due: addDays(today, 5) }, text: '' });
createRecord(db, 'projects', 'demo', { id: idOf(9, 2), name: 'Repair the old radio', values: { priority: '3' }, text: '' });
// Tasks with a day, two of them on the same one, for the timeline of the calendar.
for (const [n, [name, days]] of ([['Renew the library card', 4], ['Return the borrowed tent', 4], ['Pay the invented invoice', 24]] as const).entries())
	createRecord(db, 'tasks', 'demo', { id: idOf(6, 6 + n), name, values: { project: 'Demo', priority: 'later', due: addDays(today, days) }, text: '' });
createRecord(db, 'recipes', 'demo', {
	id: idOf(3, 5), name: 'Mint tea',
	values: { category: 'Drinks', servings: '2', ingredients: '- Mint leaves\n- Hot water', source: 'Kitchen notes', url: 'https://kitchen.example/tea' },
	text: '1. Rinse the leaves.\n2. Steep for **five minutes**.'
});
// Invented events, one for each verdict and one that waits for it.
const event = (n: number, name: string, values: Record<string, unknown>) => createRecord(db, 'events', 'demo', { id: idOf(7, n), name, values, text: '' });
event(0, 'Lantern concert', { verdict: 'go', day: addDays(today, 3), time: '20:00', venue: 'Tide Hall', city: 'Salt Coast', coordinates: '38.72, -9.43', price: '18 €', url: 'https://events.example/lantern', reason: 'Small room, good sound.' });
// The trip considers the concert, and the concert has a place.
for (const [relation, to] of [['considered', 'trip:' + id], ['venue', 'place:p-market']] as const)
	db.query("insert into explore_changes (source,target,relation,active,changed_at,login) values (?,?,?,1,?,'demo')").run('event:' + idOf(7, 0), to, relation, today);
event(1, 'Harbour design fair', { verdict: 'maybe', day: addDays(today, 20), end_day: addDays(today, 22), venue: 'Dock 4', city: 'Salt Coast', coordinates: '38.68, -9.38', url: 'https://events.example/fair' });
event(2, 'Early run', { verdict: 'not', day: addDays(today, 9), time: '06:30', coordinates: '38.75, -9.5', reason: 'Too early.' });
event(3, 'Night of open studios', { day: addDays(today, 30), url: 'https://events.example/studios' });
// Invented applications and books, with an open deadline, one that is over and states that are closed.
const application = (n: number, name: string, values: Record<string, unknown>, text = '') => createRecord(db, 'applications', 'demo', { id: idOf('a', n), name, values, text });
application(0, 'Tide Lab summer school', { kind: 'programme', provider: 'Tide Lab', deadline: addDays(today, 12), starts: addDays(today, 90), next: 'Ask for a reference', fit: '8', goal: idOf(5, 0), url: 'https://apply.example/tide' }, 'The essay is in the notes.');
application(1, 'Harbour scholarship', { status: 'submitted', kind: 'scholarship', provider: 'Harbour Foundation', deadline: addDays(today, -20), submitted_on: addDays(today, -24), value_eur: '5000' });
application(2, 'Lighthouse fellowship', { status: 'rejected', kind: 'fellowship', provider: 'Lighthouse', deadline: addDays(today, -200) });
const book = (n: number, name: string, values: Record<string, unknown>) => createRecord(db, 'books', 'demo', { id: idOf('b', n), name, values, text: '' });
book(0, 'The Salt Road', { status: 'read', author: 'Mira Example', finished: addDays(today, -30), rating: '4', idea: 'A route is a habit that many people share.' });
book(1, 'Tides for Beginners', { status: 'reading', author: 'Ben Example', started: addDays(today, -5), goal: idOf(5, 0) });
book(2, 'Small Harbours', { author: 'Mira Example' });
// Links of the two collections in Reading.
for (const [n, name, url, source] of [[0, 'Fold a paper boat', 'https://www.instagram.com/reel/Example0001/', 'iPhone'], [1, 'Knots that hold', 'https://blog.example/knots', 'Bookmarks'], [2, 'Harbour webcam', 'https://harbour.example/webcam', 'Bookmarks']] as const)
	createRecord(db, 'reading', 'demo', { id: idOf('c', n), name, values: { url, source, saved_at: addDays(today, -60), reason: 'Boats' }, text: '' });
for (const kind of ['goals', 'tasks', 'events'] as const) for (const one of more?.[kind] ?? []) createRecord(db, kind, 'demo', { ...one, text: '' });
createRecord(db, 'outfits', 'demo', { id: idOf(8, 0), name: 'Rain in the city', values: { pieces: ['g-shirt', 'g-jacket', 'g-boots'], occasion: 'city', worn: [addDays(today, -4)] }, text: '' });
createRecord(db, 'outfits', 'demo', { id: idOf(8, 1), name: 'Beach morning', values: { pieces: ['g-shirt', 'g-swim'], planned: today }, text: '' });
// Invented broker days, with a deposit and one day without a run.
for (let back = 40; back >= 0; back -= back === 21 ? 5 : 1) {
	const cost = back > 15 ? 26000 : 29500;
	const value = cost + 5500 - back * 60 + Math.round(Math.sin(back / 4) * 700);
	const securities = { as_of: addDays(today, -back), value_eur: `${value}.00`, cost_eur: `${cost}.00`, accounts: ['broker-a'], missing: ['Old depot'] };
	recordDay(db, financeShape({ ...financeSample, net_worth: { ...financeSample.net_worth, securities } }, ''));
}
for (const [n, idea] of [
	{ name: 'More ships', state: 'rejected', theme: 'shipping', why: 'Goods always move.', against: 'It fell with everything else.', wrong: '', note: '' },
	{ name: 'Wind and solar parks', state: 'looking', theme: 'parks', why: 'Contracts fix a part of the income.', against: 'The value falls when interest rises.', wrong: 'It falls as deep as world shares in the next fall.', note: 'https://example.com/note' }
].entries())
	saveIdea(db, 'demo', { id: `00000000-0000-4000-8000-00000000000${n}`, revision: null, idea });
db.close();
console.log(`/trips/${id}`);
