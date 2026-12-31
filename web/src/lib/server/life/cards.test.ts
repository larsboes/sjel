import type { Database } from 'bun:sqlite';
import { afterEach, beforeEach, expect, spyOn, test } from 'bun:test';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { ZONE } from '#lib/overview-time.js';
import { addDays, localTime } from '#lib/trips/time.js';
import { decisions, stack, stars } from '../../../../test/fixtures.js';
import { answers } from '../answers/migrations.js';
import { migrate, openDatabase } from '../database.js';
import { finance } from '../finance/migrations.js';
import { SnapshotStore } from '../overview/snapshots.js';
import type { SnapshotName } from '../overview/schemas.js';
import { projects } from '../projects/migrations.js';
import { changeRecords, createRecord } from '../records/edit.js';
import type { RecordKind } from '../records/fields.js';
import { records } from '../records/migrations.js';
import { readShared } from '../records/store.js';
import { settings } from '../settings/migrations.js';
import { trips } from '../trips/migrations.js';
import { changeTrip, createTrip } from '../trips/service.js';
import { review, type Card, type CardOf } from './cards.js';
import { markWeek } from './week.js';

const ME = 'me@example.com';
const idOf = (n: number) => `${String(n).repeat(8)}-1111-4111-8111-111111111111`;
const today = () => localTime(Date.now(), ZONE).date;
let db: Database;
let folder: string;
let snapshots: SnapshotStore;
const status = process.env.SJEL_STATUS_DIR;
beforeEach(() => {
	delete process.env.SJEL_STATUS_DIR;
	db = openDatabase(':memory:');
	migrate(db, [records, trips, settings, answers, projects, finance]);
	folder = mkdtempSync(join(tmpdir(), 'sjel-cards-'));
	mkdirSync(join(folder, 'snapshots'));
	snapshots = new SnapshotStore(join(folder, 'snapshots'));
});
afterEach(() => {
	if (status === undefined) delete process.env.SJEL_STATUS_DIR;
	else process.env.SJEL_STATUS_DIR = status;
	rmSync(folder, { recursive: true, force: true });
});

const generated = (days = 0) => new Date(Date.now() - days * 86_400_000).toISOString();
const put = (name: SnapshotName, value: object) => snapshots.put(name, Buffer.from(JSON.stringify(value)));
const note = (id: string, more: object = {}) => ({ id, vault: '', status: 'active', priority: null, next: '', summary: '', body: '', ...more });
/** Every source is there, fresh and without a finding. */
function quiet() {
	const seconds = Date.now() / 1000;
	put('tasks', { schema_version: 1, generated: generated(), tasks: [] });
	put('notes', { schema_version: 1, generated: generated(), notes: [] });
	put('nightly', { schema_version: 1, generated: generated(), failed: [] });
	put('backups', { schema_version: 1, generated: generated(), backups: [] });
	put('stack', { ...stack, generated: generated(), technologies: [] });
	put('stars', { ...stars, generated: generated() });
	put('decisions', { ...decisions, action_items: [], projects: [], scan_errors: 0, scope_times: { repos: seconds, apps: seconds, installed: seconds, posture: seconds } });
}
const add = (kind: RecordKind, n: number, name: string, values: Record<string, unknown> = {}) => createRecord(db, kind, ME, { id: idOf(n), name, values, text: '' });
const change = (kind: RecordKind, n: number, values: Record<string, unknown>) =>
	changeRecords(db, kind, ME, [{ id: idOf(n), revision: readShared(db, kind, idOf(n))!.revision, values }]);
const cards = () => review(db, snapshots, ME).cards;
const card = <Id extends Card['id']>(id: Id) => cards().find((one): one is CardOf<Id> => one.id === id);

test('a quiet week has only the card that ends the review', () => {
	quiet();
	expect(cards().map(({ id }) => id)).toEqual(['seen']);
});

test('each card holds its own question, and says from where and when its data is', () => {
	quiet();
	add('tasks', 1, 'Pay the harbour fee', { due: addDays(today(), -2), minutes: '30' });
	add('tasks', 2, 'Paint the hull', { due: addDays(today(), 6) });
	add('tasks', 3, 'Sell the trailer', { due: addDays(today(), 7) });
	add('tasks', 4, 'Buy rope');
	change('tasks', 4, { status: 'done' });
	add('goals', 5, 'Sail around the island', { focus: 'yes' });
	add('goals', 6, 'Read more');
	add('projects', 7, 'Boat house');
	add('projects', 8, 'Jetty', { next: 'Measure it.', due: addDays(today(), -1) });
	add('projects', 9, 'Someday', { status: 'later' });
	createTrip(db, { title: 'Coast', start: addDays(today(), 10), end: addDays(today(), 12), timezone: ZONE, currency: 'EUR' });
	createTrip(db, { title: 'Far away', start: addDays(today(), 80), end: addDays(today(), 82), timezone: ZONE, currency: 'EUR' });

	expect(cards().map(({ id }) => id)).toEqual(['done', 'late', 'week', 'goals', 'projects', 'trips', 'seen']);
	expect(card('done')!.finished.map(({ title }) => title)).toEqual(['Buy rope']);
	const late = card('late')!;
	expect([late.tasks.map(({ title }) => title), late.projects.map(({ name }) => name)]).toEqual([['Pay the harbour fee'], ['Jetty']]);
	const week = card('week')!;
	expect([week.tasks.map(({ title }) => title), week.later.map(({ title }) => title)]).toEqual([['Paint the hull'], ['Sell the trailer']]);
	// The overdue task needs time as well, and one without an estimate stays visible.
	expect(week.load.map(({ minutes }) => minutes)).toEqual([30, null]);
	expect(card('goals')!.focus).toMatchObject([{ name: 'Sail around the island', step: null, project: null }]);
	expect(card('projects')!.stuck.map(({ name }) => name)).toEqual(['Boat house']);
	expect(card('trips')!.trips).toMatchObject([{ title: 'Coast', phase: 'In 10 days', open: ['Nothing planned yet'] }]);
	for (const { sources } of cards()) for (const { label, href, at } of sources) expect([!!label, href[0], at !== null]).toEqual([true, '/', true]);
});

test('an event waits for a yes or a no in the next four weeks, and its answer takes it off the card', () => {
	quiet();
	add('events', 1, 'Harbour fair', { verdict: 'maybe', day: addDays(today(), 20), end_day: addDays(today(), 22), venue: 'Dock 4', city: 'Alpha' });
	add('events', 2, 'Late concert', { day: addDays(today(), 28), time: '20:00', price: '18 €', url: 'https://events.example/late' });
	add('events', 3, 'Next month', { day: addDays(today(), 29) });
	add('events', 4, 'Over', { day: addDays(today(), -1) });
	add('events', 5, 'Runs since yesterday', { day: addDays(today(), -1), end_day: today() });
	add('events', 6, 'Decided', { verdict: 'go', day: addDays(today(), 1) });
	add('events', 7, 'Not for me', { verdict: 'not', day: addDays(today(), 1) });
	add('events', 8, 'No day yet');
	const { events } = card('events')!;
	expect(events.map(({ name }) => name)).toEqual(['Runs since yesterday', 'Harbour fair', 'Late concert', 'No day yet']);
	expect(events[1]).toMatchObject({ maybe: true, place: 'Dock 4, Alpha', page: '' });
	expect(events[2]).toMatchObject({ maybe: false, time: '20:00', price: '18 €', page: 'https://events.example/late' });
	changeRecords(db, 'events', ME, [{ ...events[0]!.record, values: { verdict: 'not' } }]);
	expect(card('events')!.events).toHaveLength(3);
});

test('an idea becomes a task or goes, and the one that changed last comes first', () => {
	quiet();
	add('tasks', 1, 'Old idea', { status: 'idea' });
	add('tasks', 2, 'New idea', { status: 'idea', summary: 'Seen in a shop.' });
	add('tasks', 3, 'A task');
	db.query("update tasks set imported_at = '2020-01-01T00:00:00.000Z' where id = ?").run(idOf(1));
	const { ideas } = card('ideas')!;
	expect(ideas).toMatchObject([{ name: 'New idea', summary: 'Seen in a shop.' }, { name: 'Old idea' }]);
	changeRecords(db, 'tasks', ME, [{ ...ideas[0]!.record, values: { status: 'open' } }]);
	changeRecords(db, 'tasks', ME, [{ ...ideas[1]!.record, values: { status: 'cancelled' } }]);
	expect(card('ideas')).toBeUndefined();
});

test('a goal without a step of its own shows the one of its project, and no card names an amount', () => {
	quiet();
	add('goals', 1, 'Own a boat', { focus: 'yes', target_eur: '4321' });
	add('projects', 2, 'Find a boat', { next: 'Ask at the pier.', goal: idOf(1) });
	expect(card('goals')!.focus[0]!.project).toMatchObject({ name: 'Find a boat', next: 'Ask at the pier.' });
	expect(JSON.stringify(cards())).not.toContain('4321');
	add('tasks', 3, 'Look at two boats', { goal: idOf(1) });
	expect(card('goals')!.focus[0]).toMatchObject({ step: { name: 'Look at two boats' }, project: null });
});

test('an answer on a card changes the record with its revision and reaches the next checkpoint', () => {
	quiet();
	add('tasks', 1, 'Pay the harbour fee', { due: addDays(today(), -2) });
	markWeek(db, ME, { revision: review(db, snapshots, ME).review.revision, undo: false });
	expect(card('done')).toBeUndefined();
	changeRecords(db, 'tasks', ME, [{ ...card('late')!.tasks[0]!.task!, values: { status: 'done' } }]);
	expect(card('late')).toBeUndefined();
	expect(card('done')!.finished).toHaveLength(1);
	const { revision } = review(db, snapshots, ME).review;
	const marked = markWeek(db, ME, { revision, undo: false });
	expect(cards().map(({ id }) => id)).toEqual(['seen']);
	markWeek(db, ME, { revision: marked.revision, undo: true });
	expect(card('done')!.finished).toHaveLength(1);
});

test('a missing or old source is named and never looks like nothing to do', () => {
	expect(card('system')!.unread.map(({ label, state }) => [label, state])).toEqual([
		['Project tasks', 'missing'], ['Project notes', 'missing'], ['Technologies and projects', 'missing'], ['Security scan', 'missing'], ['Nightly checks', 'missing'], ['Backup times', 'missing']
	]);
	quiet();
	put('notes', { schema_version: 1, generated: generated(3), notes: [note('Workshop/Bench'), note('Workshop/Lamp', { status: 'later' })] });
	expect(card('system')!.unread).toMatchObject([{ label: 'Project notes', state: 'old', href: '/projects' }]);
	const { stuck, sources } = card('projects')!;
	expect(stuck).toMatchObject([{ name: 'Bench', record: null }]);
	expect(sources.map(({ state }) => state)).toEqual(['ok', 'old']);
});

test('one area that cannot be read leaves the other cards and is named', () => {
	quiet();
	add('projects', 1, 'Boat house');
	const log = spyOn(console, 'error').mockImplementation(() => {});
	db.run('drop table trip_packing');
	createTrip(db, { title: 'Secret coast', start: today(), end: today(), timezone: ZONE, currency: 'EUR' });
	const found = cards();
	expect(found.map(({ id }) => id)).toEqual(['projects', 'system', 'seen']);
	expect(card('system')!.matters).toMatchObject([{ title: 'Trips: not readable', href: '/trips' }]);
	// The log keeps no content of a trip.
	expect(JSON.stringify(log.mock.calls)).not.toContain('Secret');
	log.mockRestore();
});

test('the machines say what failed, what is late and what nobody knows', () => {
	quiet();
	put('nightly', { schema_version: 1, generated: generated(), failed: ['web'] });
	put('backups', { schema_version: 1, generated: generated(), backups: [{ name: 'Vault', since: generated(20), checked: generated(), runs: Array.from({ length: 20 }, (_, i) => generated(i)).filter((_, i) => i !== 2 && i !== 12) }] });
	process.env.SJEL_STATUS_DIR = folder;
	const titles = () => card('system')!.matters.map(({ title }) => title);
	expect(titles()).toEqual(['Nightly checks failed', 'Vault: no backup on 1 day', 'USB backup: unknown', 'Mac copy: unknown', 'Service status unavailable']);
	const report = (ago: number) => writeFileSync(join(folder, 'status.json'), JSON.stringify({ schema: 1, generated: Math.floor(Date.now() / 1000) - ago, failed_units: ['a'], services: [{ name: 'sjel-web', state: 'active' }, { name: 'sjel-rail', state: 'failed' }] }));
	for (const marker of ['last-backup', 'last-copy']) writeFileSync(join(folder, marker), '');
	report(0);
	expect(titles()).toEqual(['Nightly checks failed', 'Vault: no backup on 1 day', '1 service not active', '1 failed unit']);
	report(3600);
	expect(titles().at(-1)).toBe('Service status out of date');
});

test('a trip on the way names only what is still to come', () => {
	quiet();
	const start = addDays(today(), -3);
	const id = createTrip(db, { title: 'Coast', start, end: addDays(today(), 1), timezone: ZONE, currency: 'EUR' });
	const { trips: [trip] } = card('trips')!;
	expect(trip).toMatchObject({ id, phase: 'Day 4 of 5' });
	changeTrip(db, id, { base_revision: 1, summary: 'Off', operations: [{ type: 'update_trip', changes: { status: 'cancelled' } }] });
	expect(card('trips')).toBeUndefined();
});
