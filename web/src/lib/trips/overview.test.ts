import { expect, test } from 'bun:test';
import { applyOperations, fillDays } from './apply.js';
import { blankCustom } from './custom.js';
import { blankItem, blankOption, blankPlan, type Gear, type ItemChanges, type Operation, type OptionChanges, type Packed, type Place, type Plan, type TripView } from './model.js';
import { isEmpty, overviewOf } from './overview.js';

const place = (id: string, lat: number | null = 1): Place => ({ id, name: `The ${id}`, kind: 'sight', lat, lon: lat });
const gear = (id: string): Gear => ({ id, name: id, category: '', bag: '', weight: null, tripTypes: [], quantity: 1 });
const line = (item_id: string | null, packed = false, name = ''): Packed => ({ id: `line-${item_id ?? name}`, item_id, name, count: 1, packed });
const add = (day: number, id: string, changes: ItemChanges): Operation => ({ type: 'add_item', day_id: `date-2030-05-0${day}`, item: blankItem(id, { currency: 'EUR' }, { title: id, ...changes }) });
const option = (id: string, changes: OptionChanges): Operation => ({ type: 'add_option', option: blankOption(id, { currency: 'EUR' }, { title: id, ...changes }) });
const view = (operations: Operation[] = [], more: Partial<TripView> = {}, changes: Partial<Plan> = {}) => {
	const plan = { ...blankPlan({ title: 'Lumen Bay', timezone: 'Europe/Berlin', currency: 'EUR' }), start: '2030-05-01', end: '2030-05-05', days: fillDays([], '2030-05-01', '2030-05-05'), ...changes };
	return { plan: applyOperations(plan, operations), places: {}, loose: [], packing: [], gear: {}, ...more };
};
const BEFORE = Date.parse('2030-04-01T12:00:00Z');
const on = (day: number) => Date.parse(`2030-05-0${day}T12:00:00Z`);
const open = (...of: Parameters<typeof overviewOf>) => Object.fromEntries(overviewOf(...of).open.map((o) => [o.id, o.leads.map((l) => l.text)]));

test('a trip without content has no overview', () => {
	expect(isEmpty(overviewOf(view(), BEFORE))).toBe(true);
});

test('what is open is found in the plan, and what the trip has passed is not open any more', () => {
	const trip = view([
		add(1, 'ferry', { kind: 'transport' }),
		add(1, 'tram', { kind: 'transport', alternative_to: 'ferry' }),
		add(1, 'hut', { kind: 'stay', end_days: 2 }),
		add(2, 'walk', { time: '10:00', end_time: '12:00' }), add(2, 'museum', { time: '12:00' }), add(2, 'late', { time: '11:00' }),
		add(3, 'train', { kind: 'transport', booking: 'AB1' }),
		add(5, 'bus', { kind: 'transport' })
	]);
	expect(open(trip, BEFORE)).toEqual({ nights: ['Fri 3 May', 'Sat 4 May'], clashes: ['Thu 2 May'], bookings: ['ferry', 'hut', 'bus'] });
	// The hut began before today and still counts on the day of its check-out.
	expect(open(trip, on(3)).bookings).toEqual(['hut', 'bus']);
	expect(open(trip, on(4))).toEqual({ nights: ['Sat 4 May'], bookings: ['bus'] });
	expect(open(trip, Date.parse('2030-05-09T12:00:00Z'))).toEqual({});
	expect(open(view([add(5, 'bus', { kind: 'transport' })], {}, { status: 'cancelled' }), BEFORE)).toEqual({});
});

test('a kind of the shortlist is open until one of it is in the plan', () => {
	const shortlist = [option('a', { kind: 'train' }), option('b', { kind: 'train' }), option('c', { kind: 'stay', status: 'out' }), option('north', { kind: 'route', stops: [{ name: 'North', nights: 2 }] })];
	expect(open(view(shortlist), BEFORE)).toEqual({ choices: ['Trains (2)', 'Routes (1)'] });
	const chosen: Operation[] = [add(1, 'x', { kind: 'transport', state: 'estimated', booking: 'AB1' }), { type: 'update_option', option_id: 'a', changes: { item_id: 'x' } }, { type: 'update_option', option_id: 'north', changes: { status: 'favourite' } }];
	expect(open(view([...shortlist, ...chosen]), BEFORE)).toEqual({});
	const question = (id: string, answer = ''): Operation => ({ type: 'add_question', question: { id, text: id, answer } });
	expect(open(view([question('Which ferry?'), question('Car?', 'No')]), BEFORE)).toEqual({ questions: ['Which ferry?'] });
});

test('a hidden part says nothing', () => {
	const hidden = { ...blankCustom(), hidden: ['ideas', 'packing', 'costs'] };
	const trip = view([option('a', { kind: 'train' }), add(1, 'x', { cost_minor: 100 })], { packing: [line('boots')], gear: { boots: gear('boots') } });
	expect(isEmpty(overviewOf(trip, BEFORE, { boots: 'Hall' }))).toBe(false);
	expect(isEmpty(overviewOf({ ...trip, plan: { ...trip.plan, custom: hidden } }, BEFORE, { boots: 'Hall' }))).toBe(true);
});

test('what is left to pack stands under the place where it is stored', () => {
	const packing = [line('boots'), line('lamp'), line('shirt', true), line('jacket'), line(null, false, 'Snacks')];
	const trip = view([], { packing, gear: Object.fromEntries(['boots', 'lamp', 'shirt', 'jacket'].map((id) => [id, gear(id)])) });
	expect(overviewOf(trip, BEFORE, { boots: 'Hall · Rack', jacket: 'Hall · Rack', lamp: 'Attic', shirt: 'Bedroom' }).packing).toEqual({
		total: 5, left: 4, groups: [{ place: 'Attic', names: ['lamp'] }, { place: 'Hall · Rack', names: ['boots', 'jacket'] }, { place: '', names: ['Snacks'] }]
	});
	expect(overviewOf(trip, BEFORE).packing!.groups).toEqual([{ place: '', names: ['boots', 'lamp', 'jacket', 'Snacks'] }]);
	expect(overviewOf(trip, Date.parse('2030-06-01T12:00:00Z')).packing).toBeNull();
});

test('bookings name their code, their source and the file of a ticket, and currencies stay apart', () => {
	const trip = view([
		{ type: 'add_source', source: { id: 'ticket-1', title: 'Ticket ZZ 101', url: '', notes: 'Atlas/Events/Trips/Tickets/ZZ101.pdf' } },
		{ type: 'add_source', source: { id: 'mail', title: 'Mail', url: 'https://mail.example/1', notes: 'Free text' } },
		add(1, 'flight', { kind: 'transport', booking: 'AB1', state: 'confirmed', source_ids: ['ticket-1', 'mail'], cost_minor: 5000 }),
		add(2, 'tour', { cost_minor: 900, currency: 'JPY' }), add(2, 'boat', { cost_minor: 100, alternative_to: 'tour' })
	]);
	const { bookings, costs } = overviewOf(trip, BEFORE);
	expect(bookings).toEqual([{ id: 'flight', name: 'flight', when: 'Wed 1 May', code: 'AB1', papers: [
		{ title: 'Ticket ZZ 101', url: 'sjel://ticket?file=Atlas%2FEvents%2FTrips%2FTickets%2FZZ101.pdf', file: '' }, { title: 'Mail', url: 'https://mail.example/1', file: '' }
	] }]);
	expect(costs!.totals.map((t) => [t.currency, t.minor])).toEqual([['EUR', 5000], ['JPY', 900]]);
	// On the way only what comes next, and afterwards all of them.
	expect([on(3), Date.parse('2030-06-01T12:00:00Z')].map((now) => overviewOf(trip, now).bookings.length)).toEqual([0, 1]);
});

test('places count once, and one without a position is not on the map', () => {
	const places = { a: place('a'), b: place('b', null), c: place('c') };
	const trip = view([add(1, 'x', { place_id: 'a' }), add(2, 'y', { place_id: 'a' }), add(2, 'z', { place_id: 'b' })], { places, loose: ['c'] });
	expect(overviewOf(trip, BEFORE).places).toEqual({ planned: 2, mapped: true, saved: [places.c], unplaced: [places.b] });
	const { costs, open } = overviewOf(trip, BEFORE);
	expect([costs, open]).toEqual([null, []]);
});
