import { expect, test } from 'bun:test';
import { finance } from '#lib/server/overview/finance.js';
import { own, planned, sample } from '../../../../test/finance-sample.js';
import { broken, planSteps, waiting } from './path.js';

const allocation = (unmapped_pct: string | null) => ({
	as_of: '2026-12-28', securities_eur: '35000.00', unmapped_pct, drift_pp: null, classes: [], cost: { known_pct: null, known_annual_eur: null, weighted_pct: null }
});
const open = (answered: number, data: object) => planSteps(finance({ ...sample, ...data }, ''), answered).filter((s) => !s.done).map((s) => s.key);

test('the next step is the first open one, and answers in this tab count until the file is saved', () => {
	expect(open(0, { ...own, allocation: allocation('12.0') })).toEqual(['loss', 'goals', 'money', 'where', 'save', 'class', 'band']);
	expect(open(2, own)).toEqual(['money', 'where', 'save', 'band']);
	expect(open(4, own)).toEqual(['save', 'band']);
});

test('a saved plan leaves only what the Mac still misses', () => {
	expect(open(0, { ...own, ...planned })).toEqual([]);
	expect(open(0, { ...own, ...planned, allocation: allocation('12.0') })).toEqual(['class']);
	expect(open(0, { ...own, ...planned, allocation: allocation('0.0') })).toEqual([]);
	// The Mac does not know the share, so the page does not call it done or open.
	expect(planSteps(finance({ ...sample, ...own, allocation: allocation(null) }, ''), 0).some((s) => s.key === 'class')).toBe(false);
});

test('a plan file with an error asks for the file, not for the answers again', () => {
	const policy = { ready: false, decided: null, blockers: ['The review_by date has passed. Review the policy.'] };
	expect(broken(policy)).toBe(true);
	expect(broken(sample.policy)).toBe(false);
	expect(open(0, { ...own, policy })).toEqual(['save', 'band']);
});

test('what waits comes from the reports', () => {
	expect(waiting(finance({ ...sample, ...own }, ''))).toEqual([
		'this month’s amounts', 'the warning for a fall that costs too much', 'the check of your mix', 'your review date'
	]);
	expect(waiting(finance({ ...sample, ...own, ...planned }, ''))).toEqual([]);
	expect(waiting(finance(sample, ''))).toEqual(['the warning for a fall that costs too much']);
});
