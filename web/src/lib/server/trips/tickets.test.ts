import type { Database } from 'bun:sqlite';
import { beforeEach, expect, test } from 'bun:test';
import { join } from 'node:path';
import { zoneName } from '#lib/trips/time.js';
import { openDatabase, migrate } from '../database.js';
import { records } from '../records/migrations.js';
import { blankItem, type Operation } from '#lib/trips/model.js';
import { arrivalsOf, hideArrival, takeArrivals } from './arrivals.js';
import { exportTrips, rebuildTrips } from './export.js';
import { trips } from './migrations.js';
import { changeTrip, createTrip, deleteTrip, listRevisions, listTrips, readTrip, restoreTrip } from './service.js';
import { parseArrivals, parseHidden, parseTicket } from './shapes.js';
import { takeTicket } from './tickets.js';

let db: Database;
beforeEach(() => {
	db = openDatabase(':memory:');
	migrate(db, [records, trips]);
});
const uuid = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;
const leg = (n: number, changes: object = {}) => ({ id: uuid(n), title: 'Train ICE 100', from: 'Alpha', to: 'Beta', departs: '2031-03-02T09:40+01:00', arrives: '2031-03-02T12:10+01:00', booking: 'ABC123', notes: 'Coach 5 Seat 61', ...changes });
const ticket = (n: number, legs: object[] = [leg(n + 100)], changes: object = {}) =>
	parseTicket({ id: uuid(n), trip: 'auto', title: 'Beta', timezone: 'Europe/Berlin', currency: 'EUR', file: 'Tickets/a.pdf', legs, ...changes });
const WEEK = { title: 'Test week', start: '2031-03-01', end: '2031-03-07', timezone: 'Europe/Berlin', currency: 'EUR' };
const items = (id: string) => readTrip(db, id).plan.days.flatMap((day) => day.items.map((item) => ({ date: day.date, ...item })));
const edit = (id: string, operations: Operation[]) => changeTrip(db, id, { base_revision: readTrip(db, id).revision, summary: 'Test', operations });

test('a ticket goes into the shortest trip that has its days, once, and can be undone', () => {
	createTrip(db, { ...WEEK, title: 'Long', start: '2031-02-01', end: '2031-03-31' });
	const id = createTrip(db, WEEK);
	const answer = takeTicket(db, ticket(1));
	expect(answer).toEqual({ trip_id: id, title: 'Test week', changed: true, legs: [{ id: uuid(101), item_id: uuid(101), other_times: false }] });
	expect(items(id)).toMatchObject([{ date: '2031-03-02', id: uuid(101), kind: 'transport', time: '09:40', end_time: '12:10', end_days: 0, timezone: null, end_timezone: null, booking: 'ABC123', notes: 'Coach 5 Seat 61', state: 'confirmed', source_ids: [`ticket-${uuid(1)}`] }]);
	expect(readTrip(db, id).plan.sources).toEqual([{ id: `ticket-${uuid(1)}`, title: 'Ticket ICE100', url: '', notes: 'Tickets/a.pdf' }]);

	// The answer got lost, or the same PDF is imported again with new IDs.
	expect(takeTicket(db, ticket(1))).toEqual({ ...answer, changed: false });
	expect(takeTicket(db, ticket(2))).toMatchObject({ trip_id: id, changed: false, legs: [{ item_id: uuid(101) }] });
	expect(listRevisions(db, id).length).toBe(2);

	restoreTrip(db, id, 2, 1);
	expect(items(id)).toEqual([]);
	// A late repeat must not bring back what the owner took away.
	expect(takeTicket(db, ticket(1))).toMatchObject({ changed: false, legs: [{ item_id: null }] });
	expect(items(id)).toEqual([]);
});

test('without a trip for its days, a ticket makes one, and the way back in it belongs to the same trip', () => {
	const back = leg(102, { title: 'Train ICE 101', from: 'Beta', to: 'Alpha', departs: '2031-03-04T22:00+01:00', arrives: '2031-03-05T01:00+01:00' });
	const { trip_id, changed } = takeTicket(db, ticket(1, [leg(101), back]));
	const { plan } = readTrip(db, trip_id);
	expect([changed, plan.title, plan.start, plan.end, plan.timezone, plan.days.length]).toEqual([true, 'Beta', '2031-03-02', '2031-03-05', 'Europe/Berlin', 4]);
	expect(items(trip_id).map((i) => [i.date, i.title, i.end_days])).toEqual([['2031-03-02', 'Train ICE 100', 0], ['2031-03-04', 'Train ICE 101', 1]]);
	expect(listTrips(db)).toHaveLength(1);
});

test('a new PDF joins a confirmed journey once, even when no field is missing', () => {
	const { trip_id } = takeTicket(db, ticket(1));
	const file = 'Atlas/Events/Trips/Tickets/b.pdf';
	expect(takeTicket(db, ticket(2, undefined, { file })).changed).toBe(true);
	expect(takeTicket(db, ticket(3, undefined, { file })).changed).toBe(false);
	expect(items(trip_id).map((item) => item.source_ids)).toEqual([[`ticket-${uuid(1)}`, `ticket-${uuid(2)}`]]);
	expect(readTrip(db, trip_id).plan.sources.map((s) => s.notes)).toEqual(['Tickets/a.pdf', file]);
});

test('an overnight ticket needs both dates in an automatic match and extends a named trip', () => {
	const short = createTrip(db, { ...WEEK, end: '2031-03-02' }), long = createTrip(db, WEEK);
	const night = { departs: '2031-03-02T22:40+01:00', arrives: '2031-03-03T02:10+01:00' };
	expect(takeTicket(db, ticket(1, [leg(101, night)])).trip_id).toBe(long);
	takeTicket(db, ticket(2, [leg(102, { ...night, title: 'Train ICE 102' })], { trip: short }));
	expect(readTrip(db, short).plan.end).toBe('2031-03-03');
	expect(items(short)).toMatchObject([{ date: '2031-03-02', end_days: 1 }]);
});

test('a journey that the plan has without times gets them, and what the owner wrote stays', () => {
	const id = createTrip(db, WEEK);
	const day = readTrip(db, id).plan.days[1]!.id;
	edit(id, [{ type: 'add_item', day_id: day, item: blankItem('own', { currency: 'EUR' }, { kind: 'transport', title: 'ICE 100 to the coast', notes: 'My note', location: 'Alpha Hbf' }) }]);
	expect(takeTicket(db, ticket(1))).toMatchObject({ changed: true, legs: [{ item_id: 'own', other_times: false }] });
	expect(items(id)).toMatchObject([{ id: 'own', title: 'ICE 100 to the coast', time: '09:40', end_time: '12:10', booking: 'ABC123', location: 'Alpha Hbf', destination: 'Beta', notes: 'My note', state: 'confirmed' }]);

	// Other times in the plan stay too, and the answer says so.
	edit(id, [{ type: 'update_item', item_id: 'own', changes: { time: '09:55' } }]);
	expect(takeTicket(db, ticket(2))).toMatchObject({ changed: false, legs: [{ item_id: 'own', other_times: true }] });
	expect(items(id)[0]!.time).toBe('09:55');
});

test('the owner chooses the trip, and it grows by the days of the ticket', () => {
	const id = createTrip(db, WEEK), other = createTrip(db, { ...WEEK, title: 'Other' });
	const late = leg(101, { departs: '2031-03-09T09:40+01:00', arrives: '2031-03-09T12:10+01:00' });
	takeTicket(db, ticket(1, [late], { trip: id }));
	const { plan, revision } = readTrip(db, id);
	expect([plan.start, plan.end, plan.days.length, revision]).toEqual(['2031-03-01', '2031-03-09', 9, 2]);
	for (const trip of [other, 'new']) expect(() => takeTicket(db, ticket(2, [late], { trip }))).toThrow('already in another trip');
	const made = takeTicket(db, ticket(3, [leg(103)], { trip: 'new', title: 'Own' }));
	expect([id, other]).not.toContain(made.trip_id);
	deleteTrip(db, other);
	expect(() => takeTicket(db, ticket(4, [leg(104, { title: 'Train RE 5' })], { trip: other }))).toThrow('takes no booking');
});

test('a flight keeps the clocks at both ends', () => {
	const id = createTrip(db, { ...WEEK, timezone: 'Europe/Lisbon' });
	const flight = (n: number, title: string, departs: string, arrives: string) => leg(n, { title, departs, arrives });
	takeTicket(db, ticket(1, [
		flight(101, 'Flight ZZ 101', '2031-03-02T09:15+01:00', '2031-03-02T10:35Z'),
		flight(102, 'Flight ZZ 102', '2031-03-03T10:00+00:00', '2031-03-04T05:00+09:00'),
		flight(103, 'Flight ZZ 103', '2031-03-05T10:00+05:30', '2031-03-05T12:00+05:30')
	]));
	expect(items(id).map((i) => [i.date, i.time, i.timezone, i.end_time, i.end_timezone, i.end_days])).toEqual([
		['2031-03-02', '09:15', 'Europe/Berlin', '10:35', 'Europe/Lisbon', 0],
		['2031-03-03', '10:00', null, '05:00', 'Etc/GMT-9', 1],
		['2031-03-05', '04:30', null, '06:30', null, 0]
	]);
});

test('a wrong ticket is refused with the field', () => {
	for (const [wrong, problem] of [
		[{ legs: [] }, 'legs has no journey'], [{ legs: [leg(1, { arrives: '2031-03-02T09:00+01:00' })] }, 'arrives before it departs'], [{ legs: [leg(1, { departs: '2031-03-02T09:00' })] }, 'departs is not a moment'],
		[{ timezone: 'Nowhere' }, 'timezone is not a time zone'], [{ currency: 'euro' }, 'currency is not a currency'], [{ seat: '1' }, 'does not know']
	] as const) expect(() => ticket(1, undefined, wrong)).toThrow(problem);
});

test('an arrival shows once, can be taken away and is in the export', () => {
	const id = createTrip(db, WEEK);
	const arrival = (arrived_at: string) => ({ trip_id: id, item_id: 'a', code: 'ICE 100', arrived_at, planned_at: '2031-03-02T11:10:00Z', expected_at: null, live: { delay_minutes: 5, cancelled: false, platform: '4', platform_changed: false, note: null } });
	const send = (...all: object[]) => takeArrivals(db, parseArrivals({ arrivals: all }));
	expect(send(arrival('2031-03-02T11:22:20Z'))).toEqual({ saved: 1 });
	expect(send(arrival('2031-03-02T11:22:20Z'), arrival('2031-03-02T11:05:00Z'))).toEqual({ saved: 1 });
	expect(readTrip(db, id).arrivals).toEqual({ a: { arrived_at: '2031-03-02T11:22:20.000Z', delay_minutes: 12 } });

	const hide = (removed: boolean) => hideArrival(db, parseHidden({ trip_id: id, item_id: 'a', arrived_at: '2031-03-02T11:22:20.000Z', removed }));
	hide(true);
	send(arrival('2031-03-02T11:22:20Z'));
	expect(arrivalsOf(db, id).a!.delay_minutes).toBe(-5);
	hide(false);
	expect(arrivalsOf(db, id).a!.delay_minutes).toBe(12);
	expect(() => hideArrival(db, { trip_id: id, item_id: 'b', arrived_at: '', removed: true })).toThrow('no such arrival');

	const copy = openDatabase(':memory:');
	migrate(copy, [records, trips]);
	rebuildTrips(copy, JSON.parse(JSON.stringify(exportTrips(db))));
	expect(readTrip(copy, id).arrivals).toEqual(readTrip(db, id).arrivals!);
});

test('the ticket and the arrival that the iPhone sends are accepted', async () => {
	const fixture = await Bun.file(join(import.meta.dir, '../../../../test/ticket-v1.json')).json();
	const { trip_id, legs } = takeTicket(db, parseTicket(fixture.ticket));
	const [arrival] = parseArrivals(fixture.arrivals);
	expect(takeArrivals(db, [{ ...arrival!, trip_id }])).toEqual({ saved: 1 });
	expect(readTrip(db, trip_id).arrivals).toEqual({ [legs[0]!.item_id!]: { arrived_at: '2031-03-02T11:22:00.000Z', delay_minutes: 12 } });
});

test('a zone without a city shows its distance to UTC', () => {
	expect(['Etc/GMT-9', 'Etc/GMT+3', 'America/New_York'].map(zoneName)).toEqual(['GMT+9', 'GMT-3', 'New York']);
});
