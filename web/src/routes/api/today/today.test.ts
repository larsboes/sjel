import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { agenda } from '#lib/server/overview/calendar.js';
import { SnapshotStore } from '#lib/server/overview/snapshots.js';
import { loadAll } from '#lib/server/overview/views.js';
import { decisions } from '../../../../test/fixtures.js';
import { today } from './today.js';
import example from './today-v1.json';

const now = Date.now();
const seconds = now / 1000;
let folder: string;
let store: SnapshotStore;
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'sjel-today-'));
	store = new SnapshotStore(folder);
});
afterEach(() => rmSync(folder, { recursive: true }));

const put = (name: 'decisions' | 'tasks' | 'nightly', value: unknown) => store.put(name, new TextEncoder().encode(JSON.stringify(value)));
const task = (name: string, more: object = {}) => ({ path: `Projects/Garden/Tasks/${name}.md`, priority: 2, doing: false, due: null, ...more });
const answer = (more: Partial<Parameters<typeof today>[0]> = {}) =>
	today({ now, snapshots: loadAll(store), answered: () => undefined, health: null, calendar: null, ...more });

test('without any source, everything is missing and nothing is an empty list', () => {
	const { schema, saved_at, calendar, tasks, decisions, nodes, services } = answer();
	expect([schema, saved_at]).toEqual([1, now]);
	for (const source of [calendar, tasks, decisions, nodes, services]) expect(source).toMatchObject({ state: 'missing', at: null, items: null });
	expect([tasks.count, decisions.count, services.failed]).toEqual([null, null, null]);
	expect(answer({ calendar: { status: 503 } }).calendar.state).toBe('missing');
});

test('events have instants, one row for each invitation and no address', () => {
	const calendars = [{ key: 'a', name: 'Home', primary: true, available: true }, { key: 'b', name: 'Club', primary: false, available: false }];
	const event = { source: 'a', url: 'https://calendar.google.com/calendar/event?eid=sample' };
	const day = agenda({ schema: 1, calendars, events: [
		{ ...event, title: 'Fair', start: '2030-07-01', end: '2030-07-02' },
		{ ...event, title: 'Late show', start: '2030-06-30T20:00:00Z', end: '2030-06-30T23:00:00Z' },
		{ ...event, title: 'Dentist', start: '2030-07-01T07:30:00Z', end: '2030-07-01T08:00:00Z', occurrence: 0 },
		{ ...event, title: 'Dentist', start: '2030-07-01T07:30:00Z', end: '2030-07-01T08:00:00Z', occurrence: 0 },
		{ ...event, title: 'Night train', start: '2030-07-01T20:00:00Z', end: '2030-07-02T05:00:00Z' }
	] }, '2030-07-01', 1);
	const at = (iso: string) => Date.parse(iso);
	expect(answer({ calendar: { status: 200, ...day } }).calendar).toEqual({
		state: 'ok', at: now, date: '2030-07-01', partial: true, items: [
			{ title: 'Fair', start: at('2030-06-30T22:00:00Z'), end: at('2030-07-01T22:00:00Z'), all_day: true },
			{ title: 'Late show', start: at('2030-06-30T22:00:00Z'), end: at('2030-06-30T23:00:00Z'), all_day: false },
			{ title: 'Dentist', start: at('2030-07-01T07:30:00Z'), end: at('2030-07-01T08:00:00Z'), all_day: false },
			{ title: 'Night train', start: at('2030-07-01T20:00:00Z'), end: at('2030-07-02T05:00:00Z'), all_day: false }
		]
	});
	expect(answer({ calendar: { status: 200, ...agenda({ schema: 1, events: [] }, '2030-07-01', 1) } }).calendar)
		.toMatchObject({ state: 'ok', partial: false, items: [] });
});

test('two calendar days include tomorrow events and keep overnight events once', () => {
	const calendars = [{ key: 'a', name: 'Home', primary: true, available: true }];
	const event = { source: 'a', url: null };
	const twoDays = agenda({ schema: 1, calendars, events: [
		{ ...event, title: 'Night train', start: '2030-07-01T20:00:00Z', end: '2030-07-02T05:00:00Z' },
		{ ...event, title: 'Morning standup', start: '2030-07-02T07:00:00Z', end: '2030-07-02T07:30:00Z' }
	] }, '2030-07-01', 2);
	const found = answer({ calendar: { status: 200, ...twoDays } }).calendar;
	expect(found.date).toBe('2030-07-01');
	expect(found.items?.map((item) => item.title)).toEqual(['Night train', 'Morning standup']);
});

test('tasks keep the order of Home and their real dates, and an old snapshot says so', () => {
	const rows = [task('Prune'), task('Seeds', { due: '2020-01-02' }), ...Array.from({ length: 12 }, (_, i) => task(`Bed ${i}`, { priority: 3 }))];
	put('tasks', { schema_version: 1, generated: new Date(now - 60_000).toISOString(), tasks: rows });
	const { tasks } = answer();
	expect(tasks).toMatchObject({ state: 'ok', at: now - 60_000, count: 14 });
	expect(tasks.items).toHaveLength(12);
	expect(tasks.items![0]).toEqual({
		title: 'Seeds', project: 'Garden', url: 'obsidian://open?vault=Vault&file=Projects%2FGarden%2FTasks%2FSeeds.md', due: '2020-01-02', doing: false
	});
	const day = new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Berlin' }).format(now);
	put('tasks', { schema_version: 1, generated: new Date(now - 30 * 3600_000).toISOString(), tasks: [task('Water', { due: day })] });
	expect(answer().tasks).toMatchObject({ state: 'old', items: [{ title: 'Water', due: day }] });
});

test('decisions send no command, and an old scan stays old', () => {
	const command = 'example-tool --rotate';
	put('decisions', { ...decisions, action_items: decisions.action_items.map((item: object) => ({ ...item, action_command: command })) });
	const found = answer().decisions;
	expect(found.state).toBe('old');
	expect(found.count).toBeGreaterThan(0);
	for (const item of found.items!) expect(Object.keys(item)).toEqual(['id', 'title', 'detail', 'urgent', ...('answers' in item ? ['answers', 'evidence'] : [])]);
	expect(JSON.stringify(found)).not.toContain(command);
	const fresh = Object.fromEntries(['repos', 'apps', 'installed', 'posture'].map((scope) => [scope, seconds - 60]));
	put('decisions', { ...decisions, scan_errors: 1, scope_times: fresh });
	expect(answer().decisions).toMatchObject({ state: 'ok', partial: true, at: now - 60_000 });
});

test('an answered decision is gone, and comes back with the reason when the Mac refused it', () => {
	put('decisions', decisions);
	const [open] = answer().decisions.items!.filter((item) => 'answers' in item);
	const { id, evidence } = open as { id: string; evidence: string };
	const reply = (problem: string | null) =>
		answer({ answered: (item) => (item.id === id && item.evidence === evidence ? { id, evidence, answer: 'confirm', problem } : undefined) }).decisions;
	expect(reply(null).items!.map((item) => item.id)).not.toContain(id);
	expect(reply(null).count).toBe(answer().decisions.count! - 1);
	expect(reply('The file changed.').items!.find((item) => item.id === id)!.detail).toStartWith('The file changed. · ');
});

test('the machine comes from the report of the node, and an old report gives no figures', () => {
	const services = [{ name: 'sjel-web', state: 'active' }];
	const machine = { name: 'alpha', temperature: 48.4, load: 1.4, memory: null };
	const nodes = (more: object) => answer({ health: { report: { at: now - 1000, failures: 0, services, machine, ...more }, backups: [] } }).nodes;
	expect(nodes({})).toEqual({ state: 'ok', at: now - 1000, items: [{ name: 'alpha', state: 'on', temperature: 48, hot: false }] });
	expect(nodes({ at: now - 6 * 60_000 })).toEqual({ state: 'old', at: now - 6 * 60_000, items: null });
	expect(nodes({ machine: null })).toEqual({ state: 'missing', at: null, items: null });
});

test('an installed app from before the queue was removed never waits for its jobs', () => {
	expect(answer().jobs).toEqual({ state: 'ok', at: now, items: [] });
});

test('the nightly result is independent of security and node health', () => {
	expect(answer().nightly).toBeUndefined();
	const send = (at: number, failed: string[]) => put('nightly', { schema_version: 1, generated: new Date(at).toISOString(), failed });
	send(now, ['web']);
	expect(answer().nightly).toEqual({ state: 'ok', at: now, items: ['web'] });
	const old = now - 37 * 3600_000;
	send(old, []);
	expect(answer().nightly).toEqual({ state: 'old', at: old, items: [] });
});

test('services hide old states, and a backup without evidence is old', () => {
	const backups = [{ label: 'USB backup', stamp: now - 3600_000, days: 2 }, { label: 'Mac copy', stamp: null, days: 14 }];
	const report = { at: now - 1000, failures: 1, services: [{ name: 'sjel-web', state: 'active' }, { name: 'sjel-rail', state: 'failed' }], machine: null };
	expect(answer({ health: { report, backups } }).services).toEqual({
		state: 'ok', at: now - 1000, failed: 1, items: [{ name: 'sjel-web', active: true }, { name: 'sjel-rail', active: false }],
		backups: [{ name: 'USB backup', at: now - 3600_000, old: false }, { name: 'Mac copy', at: null, old: true }]
	});
	expect(answer({ health: { report: { ...report, at: now - 6 * 60_000 }, backups } }).services).toMatchObject({ state: 'old', failed: null, items: null });
});

/** The Swift client reads the same file. A field that only one side has fails here. */
test('the example for clients has every field and no other', () => {
	put('decisions', { ...decisions, action_items: decisions.action_items.map((item: object) => ({ ...item, hard_gate: true })) });
	put('tasks', { schema_version: 1, generated: new Date(now).toISOString(), tasks: [task('Seeds')] });
	put('nightly', { schema_version: 1, generated: new Date(now).toISOString(), failed: ['web'] });
	const full = answer({
		health: { report: { at: now, failures: 0, services: [{ name: 'sjel-web', state: 'active' }], machine: { name: 'alpha', temperature: 48, load: 1, memory: null } }, backups: [{ label: 'USB backup', stamp: now, days: 2 }] },
		calendar: { status: 200, ...agenda({ schema: 1, events: [{ title: 'Fair', start: '2030-07-01', end: '2030-07-02', url: null }] }, '2030-07-01', 1) }
	});
	const fields = (value: unknown): unknown =>
		Array.isArray(value) ? value.slice(0, 1).map(fields)
			: value && typeof value === 'object' ? Object.fromEntries(Object.entries(value).map(([key, part]) => [key, fields(part)]))
				: null;
	expect(fields(full)).toEqual(fields(example));
});
