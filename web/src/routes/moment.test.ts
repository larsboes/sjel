import { expect, test } from 'bun:test';
import type { Shown } from './calendar/selection.js';
import { isNear, moments } from './moment.js';

const HOUR = 3600_000;
const event = (title: string, from: number, until: number, allDay = false): Shown => ({ title, from: from * HOUR, until: until * HOUR, allDay, when: '', url: null, source: null, occurrence: null, names: [] });
const stop = (name: string, start: number | null, running = false) =>
	({ name, date: null, time: null, until: null, route: '', directions: null, start: start === null ? null : start * HOUR, running }) as Parameters<typeof moments>[0];
const names = (...args: Parameters<typeof moments>) => moments(...args).map((m) => (m.kind === 'stop' ? m.stop.name : m.event.title));

test('the trip and the calendar share one order, and what runs leads', () => {
	const events = [event('Over', 1, 2), event('Holiday', 0, 24, true), event('Call', 11, 12), event('Dinner', 19, 20)];
	expect(names(stop('Museum', 14), events, 10 * HOUR)).toEqual(['Call', 'Museum', 'Dinner']);
	expect(names(stop('Museum', 9, true), events, 11.5 * HOUR)).toEqual(['Museum', 'Call', 'Dinner']);
	expect(names(stop('Walk', null), events, 10 * HOUR)).toEqual(['Call', 'Dinner', 'Walk']);
	expect(names(null, [], 0)).toEqual([]);
});

test('only what runs or starts within three hours is near', () => {
	const near = (stopAt: number | null, now: number, running = false) => isNear(moments(stop('Museum', stopAt, running), [], now * HOUR)[0]!, now * HOUR);
	expect([near(14, 11.5), near(14, 10), near(null, 10), near(9, 10, true)]).toEqual([true, false, false, true]);
});
