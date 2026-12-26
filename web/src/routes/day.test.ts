import { expect, test } from 'bun:test';
import { moment } from '#lib/trips/time.js';
import { ZONE } from '#lib/overview-time.js';
import type { Shown } from './calendar/selection.js';
import { hours, lane, restOfDay, type Entry } from './day.js';

const DATE = '2030-07-02';
const at = (time: string) => moment(DATE, time, ZONE);
const entry = (name: string, start: string, end: string | null = null): Entry => ({ name, start: at(start), end: end === null ? null : at(end), detail: '', url: null });
const event = (from: string, until: string, allDay = false) => ({ from: at(from), until: at(until), allDay }) as Shown;

test('the scale holds the waking day, each entry and the present time', () => {
	expect(hours([[]], DATE, at('12:00'))).toEqual({ first: 7, last: 22 });
	expect(hours([[entry('Early', '05:30', '06:00')], [entry('Late', '22:30', '23:15')]], DATE, at('12:00'))).toEqual({ first: 5, last: 24 });
	expect(hours([[]], DATE, at('23:10'))).toEqual({ first: 7, last: 24 });
});

test('entries share a row until a bar or a label would touch, and the last label stands before its bar', () => {
	const scale = { first: 8, last: 20 };
	const { bars, rows } = lane('Calendar', [entry('Long workshop', '09:00', '12:00'), entry('Call', '10:00', '10:15'), entry('Walk', '14:00', '15:00'), entry('Dinner', '19:30')], DATE, at('13:00'), scale, 900);
	expect(bars.map((bar) => bar.row)).toEqual([0, 1, 0, 0]);
	expect(rows).toBe(2);
	expect(bars.map((bar) => bar.past)).toEqual([true, true, false, false]);
	expect(bars[0]!.label).toEqual({ left: bars[0]!.left });
	expect(bars[1]!.label).toEqual({ left: bars[1]!.left + bars[1]!.width });
	expect(bars[3]!.label).toEqual({ right: 100 - bars[3]!.left });
	expect(lane('Calendar', [], DATE, 0, scale, 900)).toMatchObject({ bars: [], rows: 1 });
});

test('the sentence counts only timed events that are not over', () => {
	expect(restOfDay([event('00:00', '23:59', true), event('09:00', '10:00')], at('12:00'))).toBe('The rest of the day is free in the calendar.');
	expect(restOfDay([event('11:00', '13:00'), event('15:00', '16:30')], at('12:00'))).toBe('2 events left today, free from 16:30.');
});
