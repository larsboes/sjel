import { expect, test } from 'bun:test';
import type { Shown } from './selection.js';
import { blocks, hoursOf, minutes } from './week.js';

const DATE = '2026-12-24';
const at = (time: string, date = DATE) => Date.parse(`${date}T${time}:00+01:00`);
const event = (title: string, from: number, until: number, allDay = false): Shown => ({ title, from, until, allDay, when: '', url: null, source: null, occurrence: null, names: [] });
const places = (events: Shown[]) => blocks(events, DATE).map(({ event, lane, lanes }) => [event.title, lane, lanes]);

test('events that overlap stand beside each other, and a free lane is used again', () => {
	expect(
		places([
			event('Long', at('09:00'), at('12:00')),
			event('First', at('09:00'), at('10:00')),
			event('Second', at('10:00'), at('11:00')),
			event('Alone', at('14:00'), at('15:00')),
			event('Holiday', at('00:00'), at('00:00', '2026-12-25'), true)
		])
	).toEqual([['Long', 0, 2], ['First', 1, 2], ['Second', 1, 2], ['Alone', 0, 1]]);
});

test('an event over midnight stays inside its day, and a short one keeps a readable height', () => {
	expect(minutes(at('23:00', '2026-12-23'), DATE)).toBe(0);
	expect(minutes(at('01:00', '2026-12-25'), DATE)).toBe(24 * 60);
	const [short] = blocks([event('Call', at('23:55'), at('23:58'))], DATE);
	expect([short!.from, short!.until]).toEqual([23 * 60 + 30, 24 * 60]);
});

test('the hours grow with an early or late event', () => {
	expect(hoursOf([])).toEqual({ first: 8, last: 20 });
	expect(hoursOf(blocks([event('Flight', at('05:40'), at('07:00')), event('Show', at('20:00'), at('22:30'))], DATE))).toEqual({ first: 5, last: 23 });
});
