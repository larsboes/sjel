import { expect, test } from 'bun:test';
import { hoursOn, painted, parseRanges, readHours, USUAL, without } from './hours.js';

const record = (fields: Record<string, unknown>) => ({ id: 'x', revision: 'r', fields });

test('ranges are sorted and joined, and a wrong time is refused', () => {
	expect(parseRanges(['18:00-24:00', '09:00-12:00', '11:30-17:00'])).toEqual([[540, 1020], [1080, 1440]]);
	for (const wrong of [['9:00-12:00'], ['12:00-09:00'], ['09:00-09:00'], ['09:00-24:30'], ['09:00'], ['09:00-10:00-11:00'], '09:00-10:00', [9]])
		expect(parseRanges(wrong)).toBeNull();
});

test('a date comes before its weekday, and a day without a record has the usual hours', () => {
	// 2030-01-07 is a Monday.
	const hours = readHours([record({ weekday: 'mon', work: ['09:00-17:00'], free: ['16:00-20:00'] }), record({ date: '2030-01-14' })]);
	expect(hoursOn(hours, '2030-01-07')).toEqual({ work: [[540, 1020]], free: [[1020, 1200]] });
	expect(hoursOn(hours, '2030-01-14')).toEqual({ work: [], free: [] });
	expect(hoursOn(hours, '2030-01-08')).toEqual(USUAL);
});

test('a stroke replaces what was there', () => {
	const day = painted(USUAL, [540, 1020], 'work');
	expect(day).toEqual({ work: [[540, 1020]], free: [[480, 540], [1020, 1260]] });
	expect(painted(day, [720, 780], null)).toEqual({ work: [[540, 720], [780, 1020]], free: day.free });
	expect(painted(day, [480, 1260], 'free')).toEqual(USUAL);
	expect(without([[0, 60]], [[0, 60]])).toEqual([]);
});
