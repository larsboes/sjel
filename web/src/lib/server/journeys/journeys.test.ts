import { afterAll, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { ShapeError } from '../shape.js';
import { Availability, findStations, isAvailable, search } from './rail.js';
import { readSearch } from './view.js';

// The Python tests check that the service gives this answer for a recorded search.
const answer = await Bun.file(join(import.meta.dir, '../../../../../rail/fixtures/search-answer.json')).json();
type Json = Record<string, any>;
const changed = (change: (answer: Json) => void) => {
	const copy = structuredClone(answer) as Json;
	change(copy);
	return readSearch(copy, '');
};
const only = (journey: Json) =>
	changed((a) => {
		a.journeys = [{ ...a.journeys[0], ...journey }];
	}).recommended!;
const leg = (departure: string, arrival: string, more: Json = {}): Json => ({
	...answer.journeys[0].legs[0],
	departure,
	arrival,
	planned_departure: departure,
	planned_arrival: arrival,
	...more
});

const folder = mkdtempSync('/tmp/sjel-rail-');
afterAll(() => rmSync(folder, { recursive: true }));
function service(name: string, reply: () => Response | Promise<Response>) {
	const socket = join(folder, name);
	const server = Bun.serve({ unix: socket, fetch: reply });
	return { socket, stop: () => server.stop(true) };
}

test('the recorded search has a recommendation, a margin, a backup and a booking link', () => {
	const result = readSearch(answer, '');
	const best = result.recommended!;
	expect([best.dep.clock, best.arr.clock, best.dep.day]).toEqual(['07:55', '12:29', 'Tue 12 Jan']);
	expect([best.minutes, best.changes, best.nights, best.margin]).toEqual([274, 0, 0, 151]);
	expect(best.book!.host).toBe('bahn.de');
	expect(best.price).toBeNull();
	expect(result.backup).toMatchObject({ atStart: true, option: { margin: 105 } });
	expect(result.arriveBy!.clock).toBe('15:00');
	const starts = result.others.map((option) => option.dep.clock);
	expect(starts).toEqual(starts.toSorted());
	expect(starts).not.toContain('07:55');
});

test('a change has its time, and less than the boarding allowance is short', () => {
	const option = readSearch(answer, '').others.find((one) => one.minutes === 294)!;
	expect(option.parts.map((part) => (part.kind === 'ride' ? part.line : part.minutes))).toEqual(['RB25', 3, 'ICE 217', 2, 'ICE 565']);
	expect(option.parts.filter((part) => part.kind === 'change' && part.short)).toHaveLength(2);
});

test('a margin below the wanted one is small', () => {
	const at = (minutes: number) =>
		changed((a) => (a.journeys[0].arrival_margin_minutes = minutes)).smallMargin;
	expect([at(30), at(29)]).toEqual([null, 30]);
	expect(changed((a) => delete a.min_margin_minutes).smallMargin).toBeNull();
});

test('separate tickets keep their issuers', () => {
	expect(readSearch(answer, '').recommended!.issuers).toEqual(['DB']);
	expect(only({ ticket_issuers: ['DB', 'FlixTrain'] }).issuers).toEqual(['DB', 'FlixTrain']);
});

test('nothing tells a probability', () => {
	expect(JSON.stringify(readSearch(answer, ''))).not.toMatch(/probab|risk|hold/);
});

test('an arrival on the next day and the clock changes', () => {
	const night = only({ departure: '2027-01-12T23:30:00+01:00', arrival: '2027-01-13T01:10:00+01:00' });
	expect([night.nights, night.arr.day, night.minutes]).toEqual([1, 'Wed 13 Jan', 100]);
	const spring = only({ departure: '2027-03-28T01:30:00+01:00', arrival: '2027-03-28T03:30:00+02:00' });
	expect([spring.dep.clock, spring.arr.clock, spring.nights, spring.minutes]).toEqual(['01:30', '03:30', 0, 60]);
	const autumn = only({ departure: '2027-10-31T01:30:00+02:00', arrival: '2027-10-31T02:30:00+01:00' });
	expect([autumn.arr.clock, autumn.minutes]).toEqual(['02:30', 120]);
});

test('a delay shows the planned time', () => {
	const late = only({ legs: [leg('2027-01-12T08:05:00+01:00', '2027-01-12T12:29:00+01:00', { planned_departure: '2027-01-12T07:55:00+01:00' })], departure: '2027-01-12T08:05:00+01:00' });
	expect(late.dep).toMatchObject({ clock: '08:05', planned: '07:55' });
	expect(late.arr.planned).toBeUndefined();
});

test('the same train is one ride, and a change can need a walk', () => {
	const first = leg('2027-01-12T08:00:00+01:00', '2027-01-12T09:00:00+01:00', { destination: 'M', destination_ref: 'm' });
	const second = leg('2027-01-12T09:10:00+01:00', '2027-01-12T10:00:00+01:00', { origin: 'M', origin_ref: 'm' });
	const legs = [first, second];
	const same = only({ legs, transfer_risks: [{ status: 'same_train' }] });
	expect(same.parts).toMatchObject([{ kind: 'ride', minutes: 120 }]);
	expect(same.changes).toBe(0);
	const walk = only({ legs: [first, { ...second, origin: 'N', origin_ref: 'n' }], transfer_risks: [{ status: 'station_or_walk' }] });
	expect(walk.parts[1]).toEqual({ kind: 'change', at: 'M', minutes: 10, short: false, walkTo: 'N' });
});

test('a missing price stays missing, also with a budget', () => {
	const option = only({ price_eur: null, budget_status: 'unpriced', fare_name: 'Sparpreis' });
	expect([option.price, option.budget, option.fare]).toEqual([null, 'unpriced', null]);
});

test('only an https address becomes a booking link', () => {
	for (const booking_url of ['javascript:alert(1)', 'http://www.bahn.de/', 'bahn.de', null])
		expect(only({ booking_url }).book).toBeNull();
});

test('a late backup has a negative margin', () => {
	const late = changed((a) => (a.backup.journey.arrival = '2027-01-12T15:20:00+01:00'));
	expect(late.backup!.option.margin).toBe(-20);
});

test('no journey and a failed backup lookup', () => {
	expect(changed((a) => Object.assign(a, { journeys: [], recommended_index: null, backup: null }))).toMatchObject({ recommended: null, others: [], backup: null });
	expect(changed((a) => Object.assign(a, { backup: null, backup_checked: false })).backupChecked).toBe(false);
});

test('a wrong shape is refused', () => {
	for (const change of [
		(a: Json) => (a.schema_version = 2),
		(a: Json) => (a.journeys[0].arrival = 'later'),
		(a: Json) => (a.journeys[0].price_eur = '39'),
		(a: Json) => delete a.backup_checked
	])
		expect(() => changed(change)).toThrow(ShapeError);
});

test('without a service the search is unavailable', async () => {
	const unavailable = { status: 503, body: { error: 'unavailable' } };
	expect(await search({}, undefined)).toEqual(unavailable);
	expect(await search({}, join(folder, 'missing.sock'))).toEqual(unavailable);
	expect(await isAvailable(join(folder, 'missing.sock'))).toBe(false);
	const { socket, stop } = service('stopped.sock', () => Response.json({ status: 'ok' }));
	expect(await isAvailable(socket)).toBe(true);
	stop();
	expect(await isAvailable(socket)).toBe(false);
});

test('an error keeps its code, and a malformed answer is a provider error', async () => {
	const cases: [Response, object][] = [
		[Response.json({ error: 'busy' }, { status: 429 }), { status: 429, body: { error: 'busy' } }],
		[
			Response.json({ error: 'unknown_station', field: 'to' }, { status: 422 }),
			{ status: 422, body: { error: 'unknown_station', field: 'to' } }
		],
		[new Response('<html>', { status: 200 }), { status: 502, body: { error: 'provider' } }],
		[Response.json({ schema_version: 1 }), { status: 502, body: { error: 'provider' } }],
		[Response.json({}, { status: 500 }), { status: 502, body: { error: 'provider' } }]
	];
	for (const [index, [reply, wanted]] of cases.entries()) {
		const { socket, stop } = service(`${index}.sock`, () => reply);
		expect(await search({}, socket)).toEqual(wanted as never);
		stop();
	}
});

test('station names pass through', async () => {
	const { socket, stop } = service('stations.sock', () => Response.json({ stations: [{ id: 'k', name: 'Köln Hbf' }] }));
	expect(await findStations({ query: 'Koeln' }, socket)).toEqual({ status: 200, body: { stations: [{ id: 'k', name: 'Köln Hbf' }] } });
	stop();
});

test('a page gets the last answer about the search at once, and the next page the new one', async () => {
	let answer = Promise.withResolvers<boolean>();
	let asked = 0;
	const trains = new Availability(() => (asked++, answer.promise), 20);
	expect([trains.known(), trains.known(), asked]).toEqual([false, false, 1]);
	answer.resolve(true);
	expect(await trains.check()).toBe(true);
	expect([trains.known(), asked]).toEqual([true, 1]);
	answer = Promise.withResolvers();
	await Bun.sleep(25);
	// The search hangs now. The page still gets its answer.
	expect([trains.known(), trains.known(), asked]).toEqual([true, true, 2]);
	answer.resolve(false);
	await trains.check();
	expect(trains.known()).toBe(false);
});
