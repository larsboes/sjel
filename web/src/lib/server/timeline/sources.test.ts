import type { Database } from 'bun:sqlite';
import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { dayNumber } from '#lib/calendar/timeline.js';
import { blankItem } from '#lib/trips/model.js';
import { migrate, openDatabase } from '../database.js';
import { SnapshotStore } from '../overview/snapshots.js';
import { createRecord } from '../records/edit.js';
import { records } from '../records/migrations.js';
import { trips } from '../trips/migrations.js';
import { changeTrip, createTrip, readTrip } from '../trips/service.js';
import { jobSource, taskSource, tripSource } from './sources.js';

const now = Date.parse('2030-01-08T11:00:00Z');
const DAY = dayNumber('2030-01-08');
let db: Database;
let folder: string;
let snapshots: SnapshotStore;
beforeEach(() => {
	db = openDatabase(':memory:');
	migrate(db, [records, trips]);
	db.run("update record_owners set owner = 'app'");
	folder = mkdtempSync(join(tmpdir(), 'sjel-timeline-'));
	snapshots = new SnapshotStore(folder);
});
afterEach(() => {
	db.close();
	rmSync(folder, { recursive: true });
});
const hours = (at: number) => Math.round((at - DAY) * 24);
const put = (name: 'tasks' | 'backups' | 'nightly', value: object) => snapshots.put(name, Buffer.from(JSON.stringify({ schema_version: 1, generated: '2030-01-08T04:00:00+01:00', ...value })));

test('a trip has its days, and its journeys have the time in Berlin', () => {
	const id = createTrip(db, { title: 'Salt Coast', start: '2030-01-10', end: '2030-01-12', timezone: 'Europe/Lisbon', currency: 'EUR' });
	createTrip(db, { title: 'Someday', start: null, end: null, timezone: 'Europe/Berlin', currency: 'EUR' });
	const { plan } = readTrip(db, id);
	const add = (key: string, changes: object) => ({ type: 'add_item' as const, day_id: plan.days[0]!.id, item: blankItem(key, plan, changes) });
	changeTrip(db, id, { base_revision: 1, summary: 'Test', operations: [
		add('ferry', { kind: 'transport', title: 'Ferry', location: 'Pier', destination: 'Island', time: '10:00', end_time: '11:00' }),
		add('other', { kind: 'transport', title: 'Bus', time: '10:00', alternative_to: 'ferry' }),
		add('walk', { title: 'Walk', time: '15:00' })
	] });
	const { items, known } = tripSource(db, now);
	expect(known).toBe(true);
	// 10:00 in Lisbon is 11:00 in Berlin.
	expect(items.map(({ title, from, until, timed, state, part }) => [title, hours(from), hours(until), timed, state, part])).toEqual([
		['Salt Coast', 48, 120, false, 'open', undefined], ['Ferry', 59, 60, true, undefined, true]
	]);
	expect(items[1]).toMatchObject({ href: `/trips/${id}?item=ferry`, detail: 'Pier → Island · Salt Coast' });
	changeTrip(db, id, { base_revision: 2, summary: 'Test', operations: [{ type: 'update_trip', changes: { status: 'cancelled' } }] });
	expect(tripSource(db, now).items).toEqual([]);
});

test('trips that cannot be read are unknown, not empty', () => {
	db.run('drop table trip_plans');
	const { error } = console;
	console.error = () => {};
	expect(tripSource(db, now)).toEqual({ items: [], known: false, note: 'Unavailable' });
	console.error = error;
});

test('only open tasks with a day are there, and the vault says when it is missing or old', () => {
	const task = (n: number, name: string, values: Record<string, unknown>) => createRecord(db, 'tasks', 'test', { id: `00000000-0000-4000-8000-00000000000${n}`, name, values, text: '' });
	task(1, 'Late', { due: '2030-01-07', project: 'Demo' });
	task(2, 'Today', { due: '2030-01-08' });
	task(3, 'Sometime', {});
	task(4, 'Done', { due: '2030-01-09', status: 'done' });
	const own = taskSource(db, snapshots, now);
	expect(own.items.map(({ title, from, state, detail }) => [title, from - DAY, state, detail])).toEqual([['Late', -1, 'late', 'Overdue · Demo'], ['Today', 0, undefined, '']]);
	expect(own.note).toBe('Without the vault');
	put('tasks', { tasks: [{ path: 'Projects/Demo/Tasks/Map.md', priority: 1, due: '2030-01-10', doing: false }] });
	const both = taskSource(db, snapshots, now);
	expect([both.items.length, both.items.at(-1)!.title, both.note]).toEqual([3, 'Map', '']);
	expect(taskSource(db, snapshots, now + 3 * 86_400_000).note).toBe('Vault tasks from 3 days ago');
});

test('a job shows only the times that a source has, and the days that it missed', () => {
	expect(jobSource(snapshots, null, now)).toEqual({ items: [], rows: [], known: false, note: 'Unavailable' });
	put('backups', { backups: [{ name: 'Web app', since: '2030-01-04T02:00:00+01:00', checked: '2030-01-07T20:00:00+01:00', runs: ['2030-01-04T02:00:00+01:00', '2030-01-06T02:00:00+01:00', '2030-01-06T18:00:00+01:00'] }] });
	const marker = (stamp: number) => ({ report: null, backups: [{ label: 'USB backup', stamp, days: 2 }, { label: 'Mac copy', stamp: null, days: 14 }] });
	const found = jobSource(snapshots, marker(Date.parse('2030-01-08T01:00:00Z')), now);
	expect(found.rows).toEqual(['Web app']);
	expect(found.note).toBe('Without checks');
	expect(found.items.map(({ from, state }) => [hours(from), state])).toEqual([[-94, undefined], [-46, undefined], [-30, undefined], [2, undefined], [-72, 'missed']]);
	// The marker of a day that the list has is the same run.
	expect(jobSource(snapshots, marker(Date.parse('2030-01-06T17:05:00Z')), now).items).toHaveLength(4);
	put('nightly', { failed: ['web'] });
	const checked = jobSource(snapshots, null, now);
	expect([checked.rows, checked.note]).toEqual([['Web app', 'Nightly checks'], '']);
	expect(checked.items.at(-1)).toMatchObject({ row: 'Nightly checks', state: 'failed', detail: 'Failed: web', href: '/#nightly' });
});

test('the deadline of an application stands with the tasks until I send it', () => {
	const add = (n: number, name: string, values: object) => createRecord(db, 'applications', 'me', { id: `aaaaaaaa-0000-4000-8000-00000000000${n}`, name, values: { ...values }, text: '' });
	add(1, 'Summer school', { deadline: '2030-01-20' });
	add(2, 'Fellowship', { status: 'drafting', deadline: '2030-01-02' });
	add(3, 'Sent already', { status: 'submitted', deadline: '2030-01-20' });
	add(4, 'Without a day', {});
	expect(taskSource(db, snapshots, now).items.map(({ title, from, detail, state }) => [title, from - DAY, detail, state]).sort()).toEqual([
		['Fellowship', -6, 'Deadline over', 'late'], ['Summer school', 12, 'Deadline', undefined]
	]);
});
