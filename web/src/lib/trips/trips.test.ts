import { expect, test } from 'bun:test';
import { applyOperations, checkPlan, fillDays } from './apply.js';
import { betweenItems, continuingStays, costsOf, impactOf, nextItem, nextDetails, nightsWithoutStay, phaseOf, pickCurrent, spanOf, stayFits, travelOf, weigh } from './insights.js';
import { fieldRows, fieldsFor, itemKindName, partsOf, readValue, shortlistKinds, type OwnField, type OwnKind } from './custom.js';
import { chooseOption, chooseRoute, editPrice, isPerNight, parseDuration, parseOption, parsePrice, parseStops, priceText, routeDays, waitingStays } from './options.js';
import { appleMaps, BETWEEN, directions, googleMaps, targetOf } from './maps.js';
import { blankItem, blankOption, blankPlan, isStay, itemAt, type Gear, type Item, type ItemChanges, type Operation, type Option, type Packed, type Plan } from './model.js';
import { editMoney, formatMoney, parseMoney } from './money.js';
import { groupLines } from './packing.js';
import { endFrom, isPartial, lastDay, lengthText, windowsText, windowText } from './possible.js';
import { formatRange, isDate, localTime, moment } from './time.js';

const plan = (changes: Partial<Plan> = {}): Plan => ({
	...blankPlan({ title: 'Lumen Bay', timezone: 'Europe/Berlin', currency: 'EUR' }),
	start: '2030-05-01', end: '2030-05-03', days: fillDays([], '2030-05-01', '2030-05-03'), ...changes
});
const item = (id: string, changes: ItemChanges = {}): Item => blankItem(id, { currency: 'EUR' }, { title: id, ...changes });
const add = (day: string, ...items: Item[]): Operation[] =>
	items.map((i) => ({ type: 'add_item', day_id: `date-2030-05-0${day}`, item: i }));
const names = (p: Plan, day = 0) => p.days[day]!.items.map((i) => i.id);

test('dates, zones and clock changes', () => {
	expect(isDate('2030-02-29')).toBe(false);
	expect(isDate('2028-02-29')).toBe(true);
	expect(new Date(moment('2030-05-01', '10:00', 'Asia/Tokyo')).toISOString()).toBe('2030-05-01T01:00:00.000Z');
	// Berlin changes its clock on 2030-03-31 and on 2030-10-27.
	expect(new Date(moment('2030-03-31', '12:00', 'Europe/Berlin')).toISOString()).toBe('2030-03-31T10:00:00.000Z');
	expect(new Date(moment('2030-10-27', '12:00', 'Europe/Berlin')).toISOString()).toBe('2030-10-27T11:00:00.000Z');
	expect(localTime(Date.parse('2030-05-01T23:30:00Z'), 'Asia/Tokyo')).toEqual({ date: '2030-05-02', time: '08:30' });
	expect(formatRange('2030-05-01', '2030-05-03')).toBe('1–3 May 2030');
	expect(formatRange('2030-04-30', '2030-05-03')).toBe('30 Apr – 3 May 2030');
	expect(formatRange(null, null)).toBe('No dates yet');
});

test('money is read and shown in the decimals of its currency', () => {
	expect([parseMoney('12,5', 'EUR'), parseMoney('1 250', 'EUR'), parseMoney('', 'EUR'), parseMoney('900', 'JPY'), parseMoney('1.234', 'KWD')]).toEqual([1250, 125000, null, 900, 1234]);
	for (const [text, currency] of [['1,234', 'EUR'], ['9.5', 'JPY'], ['-3', 'EUR'], ['about 5', 'EUR']])
		expect(() => parseMoney(text!, currency!)).toThrow();
	expect([formatMoney(1250, 'EUR'), formatMoney(1200, 'EUR'), formatMoney(900, 'JPY'), editMoney(1250, 'EUR')]).toEqual(['€12.50', '€12', 'JP¥900', '12.50']);
});

test('totals leave out alternatives, keep currencies apart and count missing prices', () => {
	const next = applyOperations(plan(), add('1',
		item('train', { kind: 'transport', cost_minor: 5000 }),
		item('bus', { kind: 'transport', cost_minor: 2000, alternative_to: 'train' }),
		item('museum', { cost_minor: 900, currency: 'JPY' }),
		item('walk'), item('free', { cost_minor: 0 }), item('hint', { kind: 'note' })));
	const costs = costsOf(next);
	expect(costs.totals.map((t) => [t.currency, t.minor])).toEqual([['EUR', 5000], ['JPY', 900]]);
	expect([costs.missing, costs.alternatives]).toEqual([1, 1]);
	const chosen = applyOperations(next, [{ type: 'choose_item', item_id: 'bus' }]);
	expect(chosen.days[0]!.items.find((i) => i.id === 'train')!.alternative_to).toBe('bus');
	expect(names(chosen).slice(0, 2)).toEqual(['bus', 'train']);
	expect(impactOf(next, chosen)).toEqual(['Total −€30']);
});

test('a train across zones and a night has the right length, and an end before the start is refused', () => {
	const flight = item('flight', { kind: 'transport', time: '13:00', end_time: '09:00', end_days: 1, end_timezone: 'Asia/Tokyo' });
	const next = applyOperations(plan(), add('1', flight));
	const span = spanOf(next, next.days[0]!, next.days[0]!.items[0]!)!;
	expect((span.end! - span.start) / 3600_000).toBe(13);
	expect(() => applyOperations(plan(), add('1', { ...flight, end_days: 0 }))).toThrow('The end is before the start');
	// To the east it can arrive on the day before.
	const back = item('back', { kind: 'transport', time: '01:00', timezone: 'Pacific/Auckland', end_time: '18:00', end_days: -1, end_timezone: 'Pacific/Honolulu' });
	expect(() => applyOperations(plan(), add('2', back))).not.toThrow();
});

test('items go where their time fits, and move by hand', () => {
	let next = applyOperations(plan(), add('1', item('late', { time: '18:00' }), item('open'), item('early', { time: '09:00' })));
	expect(names(next)).toEqual(['early', 'late', 'open']);
	next = applyOperations(next, [{ type: 'move_item', item_id: 'open', day_id: 'date-2030-05-01', before: 'early' }]);
	expect(names(next)).toEqual(['open', 'early', 'late']);
	next = applyOperations(next, [...add('1', item('other', { alternative_to: 'early' })), { type: 'move_item', item_id: 'early', day_id: 'date-2030-05-02' }]);
	expect([names(next), names(next, 1)]).toEqual([['open', 'late'], ['early', 'other']]);
	expect(() => applyOperations(next, [{ type: 'remove_item', item_id: 'early' }])).toThrow('has alternatives');
	expect(() => applyOperations(next, [{ type: 'move_item', item_id: 'late', day_id: 'date-2030-05-02', before: 'gone' }])).toThrow('not in this day');
});

test('free time and overlaps come only from known times', () => {
	const next = applyOperations(plan(), add('1',
		item('a', { time: '09:00', end_time: '10:00' }), item('b', { time: '11:30', end_time: '13:00' }),
		item('c', { time: '12:30' }), item('d', { time: '15:00' })));
	const found = betweenItems(next, next.days[0]!);
	expect([...found].map(([id, b]) => [id, b.text])).toEqual([['b', '1 h 30 min between stops'], ['c', 'Overlaps by 30 min']]);
});

test('nights without a stay', () => {
	expect(nightsWithoutStay(plan())).toEqual([]);
	const one = applyOperations(plan(), add('1', item('hotel', { kind: 'stay', end_days: 1 })));
	expect(nightsWithoutStay(one).map((d) => d.date)).toEqual(['2030-05-02']);
	expect(continuingStays(one, 1).map((s) => s.night)).toEqual([2]);
	const night = applyOperations(one, add('2', item('sleeper', { kind: 'transport', end_days: 1 })));
	expect(nightsWithoutStay(night)).toEqual([]);
});

test('every kind of place to sleep covers the night', () => {
	for (const kind of ['hotel', 'Guesthouse', 'guest house', 'mountain hut', 'apartment', 'Unterkunft']) expect([kind, isStay(kind)]).toEqual([kind, true]);
	for (const kind of ['', 'food', 'sight', 'shut mine']) expect([kind, isStay(kind)]).toEqual([kind, false]);
	const at = (id: string, kind: string) => itemAt({ id, name: id, kind, lat: null, lon: null }, id, plan(), { time: '15:00' });
	expect(at('inn', 'guesthouse')).toMatchObject({ kind: 'stay', end_days: 1, place_id: 'inn', time: '15:00' });
	expect(at('pier', 'sight')).toMatchObject({ kind: 'activity', end_days: 0, place_id: 'pier' });
	const open = applyOperations(plan(), add('1', item('hotel', { kind: 'stay', end_days: 1 })));
	expect(nightsWithoutStay(applyOperations(open, add('2', at('inn', 'guesthouse'))))).toEqual([]);
});

test('a stay starts with the first open night and lasts until the next one that has a stay', () => {
	const week = (...operations: Operation[]) => applyOperations(plan({ end: '2030-05-08', days: fillDays([], '2030-05-01', '2030-05-08') }), operations);
	const fits = (of: Plan, today: string, asked?: string) => {
		const found = stayFits(of, today, asked);
		return found && [found.day.date, found.nights];
	};
	// The nights of 3, 4 and 6 May are open, and so is the one of 7 May, the last of the trip.
	const some = week(...add('1', item('hotel', { kind: 'stay', end_days: 2 })), ...add('5', item('hut', { kind: 'stay', end_days: 1 })));
	expect(fits(some, '2030-04-01')).toEqual(['2030-05-03', 2]);
	expect(fits(some, '2030-04-01', 'date-2030-05-04')).toEqual(['2030-05-04', 1]);
	expect(fits(some, '2030-04-01', 'date-2030-05-01')).toEqual(['2030-05-03', 2]);
	// A night that is over waits for nobody.
	expect(fits(some, '2030-05-05')).toEqual(['2030-05-06', 2]);
	expect(fits(week(), '2030-04-01')).toEqual(['2030-05-01', 7]);
	expect(fits(week(...add('1', item('hotel', { kind: 'stay', end_days: 7 }))), '2030-04-01')).toBeUndefined();
});

test('the stays that wait on the shortlist, and a price for one night', () => {
	const option = (id: string, changes: Partial<Option>): Operation => ({ type: 'add_option', option: blankOption(id, { currency: 'EUR' }, { title: id, ...changes }) });
	expect(waitingStays(applyOperations(plan(), [option('bus', { kind: 'train' }), option('inn', { kind: 'stay', status: 'out' })]))).toBeNull();
	const two = applyOperations(plan(), [option('inn', { kind: 'stay' }), option('hut', { kind: 'stay' })]);
	expect(waitingStays(two)).toEqual({ kind: 'stay', count: 2 });
	const chosen = applyOperations(two, chooseOption(two, two.shortlist[0]!, { dayId: 'date-2030-05-01', itemId: 'i', sourceId: 's', nights: 1, cost: null }));
	expect(waitingStays(chosen)).toEqual({ kind: 'stay', count: 1 });
	const own = applyOperations(plan(), [{ type: 'add_kind', kind: { id: 'k', name: 'Huts', icon: 'tent', like: 'stay', removed: false } }, option('hut', { kind: 'stay', custom_kind: 'k' })]);
	expect(waitingStays(own)).toEqual({ kind: 'k', count: 1 });
	for (const price_note of ['per night', 'two people, Per Night', 'per person and night', '€62/night', 'pro Nacht', 'nightly rate']) expect([price_note, isPerNight({ price_note })]).toEqual([price_note, true]);
	for (const price_note of ['', 'two nights', 'for 3 nights', 'per person', 'two people, return']) expect([price_note, isPerNight({ price_note })]).toEqual([price_note, false]);
});

test('the packing list by the place where things are kept', () => {
	const gear = (id: string): Gear => ({ id, name: id, category: 'care', bag: 'main', weight: null, tripTypes: [], quantity: 1 });
	const line = (item_id: string | null): Packed => ({ id: `l-${item_id}`, item_id, name: 'Snacks', count: 1, packed: false });
	const lines = ['loose', null, 'boots', 'gone', 'soap', 'coat'].map(line);
	const groups = groupLines(lines, Object.fromEntries(['loose', 'boots', 'soap', 'coat'].map((id) => [id, gear(id)])), 'place', { loose: '', boots: 'Hall · Box', soap: 'Bath', coat: 'Hall · Box' });
	expect(groups.map((g) => [g.title, g.lines.map((l) => l.item_id)])).toEqual([['Bath', ['soap']], ['Hall · Box', ['boots', 'coat']], ['No place yet', ['loose', null, 'gone']]]);
});

test('dates move the plan, and a day with content is never lost', () => {
	const full = applyOperations(plan(), add('3', item('last')));
	const moved = applyOperations(full, [{ type: 'set_dates', start: '2030-06-10', end: '2030-06-12', move_days: true }]);
	expect(moved.days.map((d) => [d.date, d.items.length])).toEqual([['2030-06-10', 0], ['2030-06-11', 0], ['2030-06-12', 1]]);
	const short = applyOperations(full, [{ type: 'set_dates', start: '2030-05-01', end: '2030-05-01', move_days: false }]);
	expect(short.days.map((d) => d.date)).toEqual(['2030-05-01', '2030-05-03']);
	const undated = applyOperations(full, [{ type: 'set_dates', start: null, end: null, move_days: false }]);
	expect([undated.days.map((d) => d.date), phaseOf(undated, Date.now()).state]).toEqual([[null, null, null], 'undated']);
	const again = applyOperations(undated, [{ type: 'set_dates', start: '2031-01-01', end: '2031-01-03', move_days: false }]);
	expect(again.days.map((d) => [d.date, d.items.length]).at(-1)).toEqual(['2031-01-03', 1]);
	const swapped = applyOperations(full, [{ type: 'move_day', day_id: 'date-2030-05-03', to: 0 }]);
	expect(swapped.days.map((d) => [d.date, d.items.length])).toEqual([['2030-05-01', 1], ['2030-05-02', 0], ['2030-05-03', 0]]);
	expect(() => applyOperations(full, [{ type: 'remove_day', day_id: 'date-2030-05-02' }])).toThrow('first or the last');
});

test('quoted and confirmed need a source, and a used source stays', () => {
	const booked = add('1', item('hotel', { kind: 'stay', state: 'confirmed', source_ids: ['mail'] }));
	expect(() => applyOperations(plan(), add('1', item('hotel', { state: 'quoted' })))).toThrow('need a source');
	expect(() => applyOperations(plan(), booked)).toThrow('does not have');
	const next = applyOperations(plan(), [{ type: 'add_source', source: { id: 'mail', title: 'Email', url: '', notes: '' } }, ...booked]);
	expect(() => applyOperations(next, [{ type: 'remove_source', source_id: 'mail' }])).toThrow('still uses');
	checkPlan(next);
});

test('the next item follows the clock of the place', () => {
	const next = applyOperations(plan(), add('1', item('walk', { time: '09:00', end_time: '11:00' }), item('call', { time: '20:00', timezone: 'Asia/Tokyo' }), item('dinner', { time: '19:00' })));
	const at = (iso: string) => { const n = nextItem(next, Date.parse(iso)); return n && [n.item.id, n.running]; };
	expect(at('2030-05-01T06:00:00Z')).toEqual(['walk', false]);
	expect(at('2030-05-01T08:00:00Z')).toEqual(['walk', true]);
	expect(at('2030-05-01T09:30:00Z')).toEqual(['call', false]);
	expect(at('2030-05-01T12:00:00Z')).toEqual(['dinner', false]);
	expect(at('2030-05-02T12:00:00Z')).toBeNull();
	expect(phaseOf(next, Date.parse('2030-05-02T12:00:00Z')).text).toBe('Day 2 of 3');
	const later = { ...plan({ title: 'Later' }), start: '2030-07-01', end: '2030-07-02' };
	expect(pickCurrent([later, plan(), plan({ status: 'cancelled', start: '2030-04-01' })], Date.parse('2030-04-20T12:00:00Z'))!.start).toBe('2030-05-01');
});

test('weight counts what has a weight', () => {
	const gear = { a: { id: 'a', name: 'A', category: '', bag: 'main', tripTypes: [], weight: 200, quantity: 3 }, b: { id: 'b', name: 'B', category: '', bag: 'wearing', tripTypes: [], weight: 700, quantity: 1 }, c: { id: 'c', name: 'C', category: '', bag: '', tripTypes: [], weight: null, quantity: 1 } };
	const line = (item_id: string | null, count = 1) => ({ id: item_id ?? 'text', item_id, name: '', count, packed: false });
	expect(weigh([line('a', 3), line('b'), line('c'), line('gone'), line(null)], gear)).toEqual({ bag: 600, worn: 700, unknown: 3 });
});

test('Next distinguishes the two local clocks and routes to the right end of a journey', () => {
	const p = plan();
	const flight = item('ZZ 101', { kind: 'transport', location: 'Gate A & B', destination: 'Lisbon', time: '10:35', end_time: '12:50', end_timezone: 'Europe/Lisbon' });
	const next = { item: flight, day: p.days[0]!, start: 0, running: false };
	const before = nextDetails(next, p, {});
	expect(before).toMatchObject({ time: '10:35 Berlin', until: '12:50 Lisbon', route: 'Gate A & B → Lisbon' });
	expect(new URL(before.directions!.href).searchParams.get('destination')).toBe('Gate A & B');
	expect(nextDetails({ ...next, running: true }, p, {}).directions?.name).toBe('Lisbon');
	expect(nextDetails({ ...next, item: item('No address') }, p, {}).directions).toBeNull();
	const place = { id: 'a', name: 'Tower', lat: 10, lon: -20, kind: 'sight' };
	const stop = nextDetails({ ...next, item: item('A', { place_id: 'a' }) }, p, { a: place });
	expect(stop.directions?.href).toBe('https://www.google.com/maps/dir/?api=1&destination=10%2C-20');
});

test('map links hold the position, else the name', () => {
	expect(googleMaps({ name: 'A & B', lat: 10.5, lon: -20.25 })).toBe('https://www.google.com/maps/search/?api=1&query=10.5%2C-20.25');
	expect(appleMaps({ name: 'A & B', lat: null, lon: null })).toBe('https://maps.apple.com/?q=A+%26+B');
});

test('partly known dates', () => {
	expect(['2030', '2030-05', '2028-02-29', '2030-13', '2030-02-30', '30', null].map(isPartial)).toEqual([true, true, true, false, false, false, false]);
	expect([lastDay('2028-02'), lastDay('2030'), lastDay('2030-12')]).toEqual(['2028-02-29', '2030-12-31', '2030-12-31']);
	const text = (from: string, to: string) => windowText({ from, to });
	expect([text('2030', '2030'), text('2030-05', '2030-05'), text('2030-04', '2030-05'), text('2030-11', '2031-02'), text('2030-05-01', '2030-05-03')]).toEqual(['2030', 'May 2030', 'Apr – May 2030', 'Nov 2030 – Feb 2031', '1–3 May 2030']);
	const window = (from: string, to: string) => ({ id: from, from, to, note: '' });
	expect(windowsText([window('2030-09', '2030-10'), window('2030-04', '2030-05')])).toBe('Apr – May or Sep – Oct 2030');
	expect(windowsText([window('2030-12', '2031-02'), window('2030-04', '2030-05')])).toBe('Apr – May 2030 or Dec 2030 – Feb 2031');
	expect([lengthText({ min: 10, max: 14 }), lengthText({ min: 1, max: 1 }), endFrom('2030-05-01', 3, { min: 10, max: 14 }), endFrom('2030-05-01', 12, null)]).toEqual(['10 to 14 days', '1 day', '2030-05-10', '2030-05-12']);
	expect(() => applyOperations(plan(), [{ type: 'add_window', window: window('2030-06', '2030-05') }])).toThrow('ends before it starts');
	expect(() => applyOperations(plan(), [{ type: 'update_trip', changes: { length: { min: 5, max: 3 } } }])).toThrow('the shorter one first');
});

test('a pasted line gives what it surely says, and keeps the rest as the name', () => {
	const read = (line: string) => {
		const { title, url, price_minor, currency, minutes, time, end_time, noted_on } = parseOption(line, 'o', 'train', { currency: 'EUR' }, '2030-01-02');
		return [title, url, price_minor, currency, minutes, time, end_time, noted_on];
	};
	expect(read('Night train https://www.example.org/a?b=1 €89,50 12 h 30')).toEqual(['Night train', 'https://www.example.org/a?b=1', 8950, 'EUR', 750, null, null, '2030-01-02']);
	expect(read('https://www.example.org/a')).toEqual(['example.org', 'https://www.example.org/a', null, 'EUR', null, null, null, null]);
	expect(read('8:15-12:55 Express 45 CNY')).toEqual(['Express', '', 4500, 'CNY', null, '08:15', '12:55', '2030-01-02']);
	// Not sure, so nothing is guessed and no text is lost.
	for (const line of ['Hotel 1 299 €', 'Hotel €1.299,00', 'Hotel $90', 'Hotel €1 299', 'Room 25:00-26:00', 'Gate 12'])
		expect(read(line)).toEqual([line, '', null, 'EUR', null, null, null, null]);
	expect([parseDuration('4 h 20 min'), parseDuration('4:20'), parseDuration('90 min'), parseDuration('2h'), parseDuration('')]).toEqual([260, 260, 90, 120, null]);
	for (const text of ['90', 'soon']) expect(() => parseDuration(text)).toThrow('Write a duration');
	expect(parseStops('Harbour Town 3\n\nPier, 1')).toEqual([{ name: 'Harbour Town', nights: 3 }, { name: 'Pier', nights: 1 }]);
	expect(() => parseStops('Pier')).toThrow('one stop in each line');
});

test('a choice from the shortlist becomes an item, and its source comes along', () => {
	const hotel: Option = blankOption('o', { currency: 'EUR' }, { kind: 'stay', title: 'Pier Hotel', url: 'https://example.org/h', price_minor: 9000, price_note: 'per night', noted_on: '2030-01-02', state: 'quoted' });
	const start = applyOperations(plan(), [{ type: 'add_option', option: hotel }]);
	const to = { dayId: 'date-2030-05-01', itemId: 'i', sourceId: 's', nights: 2, cost: 18000 };
	const next = applyOperations(start, chooseOption(start, hotel, to));
	expect(next.days[0]!.items[0]).toMatchObject({ kind: 'stay', end_days: 2, cost_minor: 18000, state: 'quoted', source_ids: ['s'], notes: 'Price noted on 2030-01-02, per night.' });
	expect(next.shortlist[0]).toMatchObject({ item_id: 'i', status: 'favourite', price_minor: 9000 });
	// The same page is one source.
	const again = applyOperations(next, chooseOption(next, hotel, { ...to, itemId: 'j', sourceId: 't' }));
	expect(again.sources.map((s) => s.id)).toEqual(['s']);
	const night = { ...hotel, kind: 'train' as const, state: 'unverified' as const, time: '22:00', end_time: '07:00', minutes: 540 };
	const ride = applyOperations(start, chooseOption(start, night, { ...to, cost: null }));
	expect(ride.days[0]!.items[0]).toMatchObject({ kind: 'transport', end_days: 1, notes: '' });
	expect(travelOf(ride)).toEqual({ ms: 9 * 3600_000, missing: 0 });
});

test('a route names the days, adds missing ones and leaves items alone', () => {
	const route = (id: string, ...stops: [string, number][]) => blankOption(id, { currency: 'EUR' }, { kind: 'route', title: id, stops: stops.map(([name, nights]) => ({ name, nights })) });
	const [a, b] = [route('a', ['Pier', 2], ['Hill', 1]), route('b', ['Hill', 1], ['Pier', 3])];
	expect(routeDays(b)).toEqual(['Hill', 'Pier', 'Pier', 'Pier', 'Pier']);
	let n = 0;
	const open = blankPlan({ title: 'Open', timezone: 'UTC', currency: 'EUR', shortlist: [a, b], days: [{ id: 'd', date: null, title: '', notes: '', origin: null, items: [item('walk')] }] });
	const first = applyOperations(open, chooseRoute(open, a, () => `n${n++}`));
	expect(first.days.map((d) => [d.title, d.items.length])).toEqual([['Pier', 1], ['Pier', 0], ['Hill', 0], ['Hill', 0]]);
	const second = applyOperations(first, chooseRoute(first, b, () => `n${n++}`));
	expect([second.days.length, second.days[0]!.title, second.shortlist.map((o) => o.status)]).toEqual([5, 'Hill', ['idea', 'favourite']]);
	// The dates come later, on all days.
	const dated = applyOperations(second, [{ type: 'set_dates', start: '2030-05-01', end: endFrom('2030-05-01', 5, null), move_days: true }]);
	expect(dated.days.map((d) => [d.date, d.title])).toEqual([['2030-05-01', 'Hill'], ['2030-05-02', 'Pier'], ['2030-05-03', 'Pier'], ['2030-05-04', 'Pier'], ['2030-05-05', 'Pier']]);
});

const KIND: OwnKind = { id: 'k', name: 'Hut', icon: 'tent', like: 'stay', removed: false };
const FIELD: OwnField = { id: 'f', name: 'Breakfast', type: 'choice', choices: ['yes', 'no'], on: 'k', removed: false };
const oneDay = () => blankPlan({ title: 'T', timezone: 'UTC', currency: 'EUR', days: [{ id: 'd', date: null, title: '', notes: '', origin: null, items: [] }, { id: 'e', date: null, title: '', notes: '', origin: null, items: [] }, { id: 'g', date: null, title: '', notes: '', origin: null, items: [] }] });

test('an own kind does what the kind that it is like does', () => {
	const plan = applyOperations(oneDay(), [
		{ type: 'add_kind', kind: KIND },
		{ type: 'add_item', day_id: 'd', item: blankItem('i', oneDay(), { title: 'Ridge hut', custom_kind: 'k', end_days: 1 }) },
		{ type: 'add_option', option: blankOption('o', oneDay(), { title: 'Lake hut', custom_kind: 'k' }) }
	]);
	expect([plan.days[0]!.items[0]!.kind, plan.shortlist[0]!.kind]).toEqual(['stay', 'stay']);
	expect(nightsWithoutStay(plan).map((d) => d.id)).toEqual(['e']);
	expect(shortlistKinds(plan).filter((k) => k.options.length).map((k) => k.label)).toEqual(['Hut']);
	// From the shortlist into the plan, and the entry keeps its kind.
	const chosen = applyOperations(plan, chooseOption(plan, plan.shortlist[0]!, { dayId: 'e', itemId: 'j', sourceId: 's', nights: 1, cost: null }));
	expect(itemKindName(chosen, chosen.days[1]!.items[0]!)).toBe('Hut');
	expect(nightsWithoutStay(chosen)).toEqual([]);
	// A removed kind that is in use stays with its entries, and is not offered.
	const removed = applyOperations(plan, [{ type: 'remove_kind', kind_id: 'k' }]);
	expect(itemKindName(removed, removed.days[0]!.items[0]!)).toBe('Hut');
	expect(removed.custom.kinds[0]!.removed).toBe(true);
	// A release that knows only the built-in kinds changes `kind` alone.
	const older = structuredClone(plan);
	older.days[0]!.items[0]!.kind = 'activity';
	expect(itemKindName(older, older.days[0]!.items[0]!)).toBe('Activity');
	const back = applyOperations(plan, [{ type: 'update_item', item_id: 'i', changes: { kind: 'note' } }]);
	expect(back.days[0]!.items[0]!.custom_kind).toBeUndefined();
	expect(() => applyOperations(plan, [{ type: 'update_item', item_id: 'i', changes: { custom_kind: 'x' } }])).toThrow('not in the trip');
});

test('a removed field never takes a value with it', () => {
	const plan = applyOperations(oneDay(), [
		{ type: 'add_kind', kind: KIND },
		{ type: 'add_field', field: FIELD },
		{ type: 'add_item', day_id: 'd', item: blankItem('i', oneDay(), { title: 'Hut', custom_kind: 'k' }) },
		{ type: 'set_field', field_id: 'f', item_id: 'i', value: 'yes' },
		{ type: 'remove_field', field_id: 'f' }
	]);
	const values = plan.days[0]!.items[0]!.fields;
	expect(values).toEqual({ f: 'yes' });
	expect(fieldsFor(plan.custom, 'k', values).unused.map((f) => f.name)).toEqual(['Breakfast']);
	expect(fieldRows(plan.custom, plan.days[0]!.items)).toEqual([{ label: 'Breakfast', values: ['yes'] }]);
	// Another kind keeps the value too.
	const moved = applyOperations(plan, [{ type: 'update_item', item_id: 'i', changes: { kind: 'activity' } }]);
	expect(moved.days[0]!.items[0]!.fields).toEqual({ f: 'yes' });
	// The last value takes the removed field with it.
	const cleared = applyOperations(plan, [{ type: 'set_field', field_id: 'f', item_id: 'i', value: null }]);
	expect([cleared.custom.fields, cleared.days[0]!.items[0]!.fields]).toEqual([[], undefined]);
	expect(applyOperations(cleared, [{ type: 'remove_kind', kind_id: 'k' }]).custom.kinds).toHaveLength(1);
	expect(() => applyOperations(oneDay(), [{ type: 'add_field', field: { ...FIELD, type: 'number', on: 'trip' } }, { type: 'set_field', field_id: 'f', value: 'two' }])).toThrow('does not fit');
	expect(readValue({ ...FIELD, type: 'number' }, '2,5')).toBe(2.5);
	expect(() => readValue({ ...FIELD, type: 'link' }, 'javascript:alert(1)')).toThrow('not a link');
});

test('sections hold lines or a text, in the order of the owner', () => {
	const plan = applyOperations(oneDay(), [
		{ type: 'add_section', section: { id: 's', type: 'checklist', title: 'Paperwork' } },
		{ type: 'add_entry', section_id: 's', entry: { id: 'l', text: 'Copy the pass', done: false } },
		{ type: 'update_entry', section_id: 's', entry_id: 'l', changes: { done: true } },
		{ type: 'arrange_sections', order: ['s', 'notes'], hidden: ['costs'] }
	]);
	expect(partsOf(plan.custom).map((p) => p.id)).toEqual(['s', 'notes', 'ideas', 'packing', 'costs']);
	expect(partsOf(plan.custom).filter((p) => p.hidden).map((p) => p.id)).toEqual(['costs']);
	expect(plan.custom.sections[0]!.entries).toEqual([{ id: 'l', text: 'Copy the pass', done: true }]);
	const removed = applyOperations(plan, [{ type: 'remove_section', section_id: 's' }]);
	expect([removed.custom.sections, removed.custom.order]).toEqual([[], ['notes']]);
});

test('a price can be a range', () => {
	const plan = oneDay();
	const range = parseOption('Express 405-614 CNY 4 h', 'o', 'train', plan, '2030-01-01');
	expect([range.title, range.price_minor, range.price_max_minor, priceText(range)]).toEqual(['Express', 40500, 61400, 'CN¥405–614']);
	expect(parseOption('Express €45-20', 'o', 'train', plan, '2030-01-01')).toMatchObject({ title: 'Express €45-20', price_minor: null });
	expect(parseOption('Express €45', 'o', 'train', plan, '2030-01-01')).toMatchObject({ price_minor: 4500, price_max_minor: null });
	expect(parsePrice('45 – 90,50', 'EUR')).toEqual({ price_minor: 4500, price_max_minor: 9050 });
	expect(editPrice(range)).toBe('405.00–614.00');
	expect(() => parsePrice('90-45', 'EUR')).toThrow('lower price first');
	expect(() => applyOperations(plan, [{ type: 'add_option', option: { ...range, price_max_minor: 1 } }])).toThrow('upper price');
	// The release before can leave an upper price behind that is too low.
	expect(priceText({ ...range, price_minor: 70000 })).toBe('CN¥700');
});

test('directions split a long day, and each part starts where the last one ends', () => {
	const stop = (i: number, google: string | null = null) => ({ name: `Stop ${i}`, lat: null, lon: null, google });
	const all = Array.from({ length: 7 }, (_, i) => stop(i));
	expect(directions(all, BETWEEN.phone).map((l) => [l.from, l.to])).toEqual([[0, 4], [4, 6]]);
	expect(directions(all, BETWEEN.other)).toHaveLength(1);
	expect(directions(all.slice(0, 1), 3)).toEqual([]);
	const query = (stops: ReturnType<typeof stop>[]) => new URL(directions(stops, 9)[0]!.url).searchParams;
	expect(query([stop(1, 'one'), stop(2, 'two'), stop(3)]).get('origin_place_id')).toBe('one');
	expect(query([stop(1), stop(2, 'two'), stop(3)]).get('waypoint_place_ids')).toBe('two');
	expect(query([stop(1), stop(2, 'two'), stop(3), stop(4)]).get('waypoint_place_ids')).toBeNull();
	const long = all.map((s) => ({ ...s, name: 'ä'.repeat(200) }));
	for (const { url } of directions(long.slice(0, 3), 9)) expect(url.length).toBeLessThan(3000);
});

test('a place of Google is one ID on an entry', () => {
	const changes = { title: 'Pier', google_place_id: 'ChIJ_pier-0001' };
	const one = applyOperations(oneDay(), [{ type: 'add_item', day_id: 'd', item: blankItem('i', oneDay(), changes) }, { type: 'add_option', option: blankOption('o', oneDay(), changes) }]);
	expect(targetOf(one.days[0]!.items[0]!, {})).toEqual({ name: 'Pier', lat: null, lon: null, google: 'ChIJ_pier-0001' });
	const chosen = chooseOption(one, one.shortlist[0]!, { dayId: 'e', itemId: 'j', sourceId: 's', nights: 0, cost: null });
	expect(applyOperations(one, chosen).days[1]!.items[0]!.google_place_id).toBe('ChIJ_pier-0001');
	const none = applyOperations(one, [{ type: 'update_item', item_id: 'i', changes: { google_place_id: null } }]);
	expect(none.days[0]!.items[0]).not.toHaveProperty('google_place_id');
});
