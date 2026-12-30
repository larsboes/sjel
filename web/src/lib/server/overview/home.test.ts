import { expect, test } from 'bun:test';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { agenda, calendar } from './calendar.js';
import { health } from './health.js';
import { visibleEvents } from '../../../routes/calendar/selection.js';

test('midnight is exclusive on a 23-hour Berlin day and timed events use the local clock', () => {
	const { days } = agenda({ schema: 1, events: [
		{ title: 'Day', start: '2026-03-29', end: '2026-03-30', url: null },
		{ title: 'Ends at midnight', start: '2026-03-29T21:00:00Z', end: '2026-03-29T22:00:00Z', url: 'https://other.example/' },
		{ title: 'Crosses midnight', start: '2026-03-29T21:30:00Z', end: '2026-03-29T22:30:00Z', url: 'https://calendar.google.com/calendar/event?eid=sample' }
	] }, '2026-03-29', 2);
	expect(days.map((day) => day.events.map((event) => event.when))).toEqual([
		['All day', '23:00 – 24:00', '23:30 →'], ['Until 00:30']
	]);
	expect(days[0]!.events[1]!.url).toBeNull();
	expect(days[1]!.events[0]!.url).toContain('calendar.google.com');
});

test('merge duplicate invitations after filtering, not separate occurrences or same-title events', () => {
	const date = '2026-03-29';
	const calendars = [
		{ key: 'a', name: 'Work', primary: true, available: true },
		{ key: 'b', name: 'Team', primary: false, available: true }
	];
	const shared = { source: 'b', title: 'Shift', start: date, end: '2026-03-30', url: null, occurrence: 0 };
	const events = [
		{ ...shared, source: 'a', title: 'My shift' }, shared,
		{ ...shared, occurrence: 1 }, { ...shared, occurrence: undefined }
	];
	const result = agenda({ schema: 1, calendars, events }, date, 1);
	const rows = result.days[0]!.events;
	const all = new Map(calendars.map((c) => [c.key, c.name]));
	expect(visibleEvents(rows, all).map((e) => e.names)).toEqual([['Work', 'Team'], ['Team'], ['Team']]);
	expect(visibleEvents(rows, new Map([['b', 'Team']]))[0]!.title).toBe('Shift');
	expect(visibleEvents(rows, new Map())).toEqual([]);
	expect(visibleEvents(rows, all, rows[0]!.until)).toEqual([]);
	for (const invalid of [[], [calendars[0]], [...calendars, calendars[1]],
		[calendars[0], { ...calendars[1], available: false }]]) {
		expect(() => agenda({ schema: 1, calendars: invalid, events }, date, 1)).toThrow();
	}
});

test('the calendar reader distinguishes no events from no connection or an invalid response', async () => {
	const dir = mkdtempSync('/tmp/sjel-cal-');
	const socket = join(dir, 'reader');
	const date = '2026-12-24';
	let status = 200;
	let schema = 1;
	let request = '';
	const service = Bun.serve({ unix: socket, fetch(req) {
		request = req.url;
		return Response.json({ schema, events: [] }, { status });
	} });
	try {
		expect(await calendar('2026-02-29', 1, socket)).toEqual({ status: 400 });
		expect(await calendar(date, 30, socket)).toEqual({ status: 400 });
		expect(request).toBe('');
		expect(await calendar(date, 1, socket)).toEqual({ status: 200, days: [{ date, events: [] }], calendars: null });
		expect(request).toEndWith('/events?start=2026-12-24&days=1');
		schema = 2;
		expect(await calendar(date, 7, socket)).toEqual({ status: 502 });
		status = 503;
		expect(await calendar(date, 7, socket)).toEqual({ status: 503 });
	} finally {
		await service.stop(true);
		rmSync(dir, { recursive: true });
	}
});

test('health keeps missing backup evidence distinct and exposes only Sjel service states', () => {
	const dir = mkdtempSync('/tmp/sjel-status-');
	try {
		writeFileSync(join(dir, 'last-backup'), '');
		expect(health(dir)?.report).toBeNull();
		writeFileSync(join(dir, 'status.json'), JSON.stringify({
			schema: 1, generated: 101, failed_units: ['private'],
			services: [{ name: 'other', state: 'failed' }, { name: 'sjel-web', state: 'active' }]
		}));
		const result = health(dir)!;
		expect(result.report).toEqual({ at: 101000, failures: 1, services: [{ name: 'sjel-web', state: 'active' }], machine: null });
		expect(result.backups[0]!.stamp).toBeGreaterThan(0);
		expect(result.backups[1]!.stamp).toBeNull();
		const machine = (more: object) => {
			writeFileSync(join(dir, 'status.json'), JSON.stringify({ schema: 1, generated: 101, failed_units: [], services: [], node: 'node-a', ...more }));
			return health(dir)!.report!.machine;
		};
		expect(machine({ cpu: { temp_c: 48, load1: 1.4 }, memory: { used_mb: 4, total_mb: 16 } }))
			.toEqual({ name: 'node-a', temperature: 48, load: 1.4, memory: { used: 4, total: 16 } });
		expect(machine({ cpu: { temp_c: null }, memory: null })).toEqual({ name: 'node-a', temperature: null, load: null, memory: null });
	} finally { rmSync(dir, { recursive: true }); }
});
