import { expect, test } from 'bun:test';
import { deadline, monthIndex, monthName, project } from './scenario.js';

const start = monthIndex('2030-12-02');
const base = { start, end: start + 12, initial: 100, monthly: 20, annual: 0, withdrawals: [] };

test('December to December has twelve month-end contributions and one effective year of growth', () => {
	expect(monthName(start + 1)).toBe('2031-01');
	expect(project(base)?.last).toBe(340);
	expect(project({ ...base, monthly: 0, annual: 8 })?.last).toBe(108);
	expect(project({ ...base, monthly: 0, annual: -20 })?.last).toBe(80);
	expect(project({ ...base, initial: 0, annual: 12, end: start + 1 })?.last).toBe(20);
});

test('same-month goals share one balance and later deposits cannot erase an earlier gap', () => {
	const at = start + 1;
	const result = project({ ...base, withdrawals: [
		{ month: at, amount: 80.53 }, { month: at, amount: 50.01 }, { month: at + 1, amount: 30 }
	] });
	expect(result?.firstGap).toEqual({ month: at, balance: 0, needed: 130.54, gap: 10.54 });
	expect(result?.gap).toBe(20.54);
	expect(result?.last).toBe(200);
});

test('policy money is due before its month, Life money at year-end', () => {
	const today = '2030-12-02';
	const goal = { id: '1', name: 'Course', amount: 30, source: 'policy' as const, due: '2030-12-31' };
	expect(deadline(goal, today)).toBe(start);
	expect(deadline(goal, today, true)).toBe(start + 11);
	expect(deadline({ ...goal, source: 'life' }, today, true)).toBe(start + 12);
	for (const values of [{ due: null }, { due: '2030-12-01' }, { due: '2030-13-01' }, { due: '2031-02-29' }, { amount: null }])
		expect(deadline({ ...goal, ...values }, today)).toBeNull();
});

test('invalid inputs never drop costs or produce a misleading balance', () => {
	for (const invalid of [{ annual: -100 }, { monthly: NaN }, { initial: -1 }, { end: start + 1201 },
		{ withdrawals: [{ month: start + 13, amount: 5 }] }])
		expect(project({ ...base, ...invalid })).toBeNull();
});
