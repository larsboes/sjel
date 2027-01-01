import { expect, test } from 'bun:test';
import { dateAxis, nearest, rangesOf, valueAxis } from './axis.js';

const plain = (text: string) => text.replace(/\s/g, ' ');

test('the value lines are whole steps around every value, with the unit once', () => {
	const axis = valueAxis(12_645.12, 36_040);
	expect([axis.from, axis.to]).toEqual([10_000, 40_000]);
	expect(axis.ticks.map((t) => plain(t.label))).toEqual(['10.000', '20.000', '30.000', '40.000 €']);
});

test('a flat line, zero and small prices still get at least two lines', () => {
	for (const [low, high] of [[500, 500], [0, 0], [1.02, 1.09], [0, 1], [-40, 60]] as const) {
		const { from, to, ticks } = valueAxis(low, high);
		expect(from).toBeLessThanOrEqual(low);
		expect(to).toBeGreaterThanOrEqual(high);
		expect(ticks.length).toBeGreaterThanOrEqual(2);
		expect(ticks.length).toBeLessThanOrEqual(6);
		expect(new Set(ticks.map((t) => t.label)).size).toBe(ticks.length);
	}
});

test('the dates fit the range and never crowd', () => {
	const labels = (from: string, to: string) => dateAxis(Date.parse(from), Date.parse(to)).map((t) => t.label);
	expect(labels('2026-11-06', '2026-12-28')).toEqual(['16 Nov', '30 Nov', '14 Dec', '28 Dec']);
	expect(labels('2026-01-20', '2026-12-28')).toEqual(['Apr', 'Jul', 'Oct']);
	expect(labels('2024-07-15', '2026-12-28')).toEqual(['2025', 'Jul', '2026', 'Jul']);
	expect(labels('2027-01-01', '2062-12-01')).toEqual(['2030', '2040', '2050', '2060']);
	expect(labels('2026-12-28', '2026-12-28')).toEqual(['28 Dec']);
	for (const years of [1, 2, 3, 5, 8, 14, 30, 60, 100]) {
		const count = labels('2026-03-02', `${2026 + years}-03-02`).length;
		expect(count).toBeGreaterThanOrEqual(1);
		expect(count).toBeLessThanOrEqual(6);
	}
});

test('a range shows only when it leaves something out', () => {
	expect(rangesOf([])).toEqual([]);
	expect(rangesOf(['2026-11-06', '2026-12-28']).map((r) => r.name)).toEqual(['All']);
	expect(rangesOf(['2026-03-06', '2026-12-28'])).toEqual([{ name: '3 months', since: '2026-09-27' }, { name: 'All', since: '' }]);
	expect(rangesOf(['2024-07-15', '2026-12-28']).map((r) => r.name)).toEqual(['3 months', '1 year', 'All']);
});

test('a touch finds the closest reading', () => {
	expect([-5, 4, 6, 100].map((time) => nearest([0, 10, 20], time))).toEqual([0, 0, 1, 2]);
});
