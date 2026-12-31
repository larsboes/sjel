import { expect, test } from 'bun:test';
import { dayNumber } from '#lib/calendar/timeline.js';
import type { Schedule, Shown } from '../selection.js';
import { calendarItems, joinWeeks } from './events.js';

const event = (title: string, from: string, until: string, allDay = false): Shown => ({ title, from: Date.parse(from), until: Date.parse(until), allDay, when: '', url: null, source: null, occurrence: null, names: ['Personal'] });
const week = (date: string, available: boolean): Schedule => ({ days: [{ date, events: [] }], calendars: [{ key: 'main', name: 'Personal', primary: true, available: true }, { key: 'shared', name: 'Shared', primary: false, available }] });

test('an event over several days is one item, and two equal ones on a day stay two', () => {
	const fair = event('Fair', '2030-01-07T23:00:00Z', '2030-01-09T23:00:00Z', true);
	const call = event('Call', '2030-01-08T08:00:00Z', '2030-01-08T09:00:00Z');
	const items = calendarItems([{ date: '2030-01-08', events: [fair, call, call] }, { date: '2030-01-09', events: [fair] }]);
	const hours = (at: number) => Math.round((at - dayNumber('2030-01-08')) * 24);
	expect(items.map(({ title, from, until, timed }) => [title, hours(from), hours(until), timed])).toEqual([['Fair', 0, 48, false], ['Call', 9, 10, true], ['Call', 9, 10, true]]);
	expect(new Set(items.map(({ key }) => key)).size).toBe(3);
	expect(items[1]!.href).toBe('/calendar?date=2030-01-08&view=day');
});

test('a calendar that one week did not reach is unavailable for all of them', () => {
	const all = joinWeeks([week('2030-01-14', true), week('2030-01-07', false), week('2030-01-21', true)])!;
	expect(all.days.map(({ date }) => date)).toEqual(['2030-01-07', '2030-01-14', '2030-01-21']);
	expect(all.calendars!.map(({ available }) => available)).toEqual([true, false]);
	expect(joinWeeks([])).toBeUndefined();
	expect(joinWeeks([{ days: [], calendars: null }])!.calendars).toBeNull();
});
