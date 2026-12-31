import { describe, expect, test } from 'bun:test';
import { own, planned, sample } from '../../../../test/finance-sample.js';
import { finance } from '../overview/finance.js';
import { ownPlan } from './own-plan.js';

const ok = { state: 'ok' } as const;
const old = { state: 'old' } as const;

describe('the reports about the owner’s own plan', () => {
	test('an older snapshot without them stays valid', () => {
		const parsed = finance(sample, '');
		expect([parsed.rules, parsed.month, parsed.sales]).toEqual([null, null, null]);
		expect(ownPlan(parsed, ok)).toEqual({ rules: null, month: null, sales: null });
		expect(ownPlan(null, { state: 'missing' })).toEqual({ rules: null, month: null, sales: null });
	});

	test('a fresh snapshot keeps what the Mac says', () => {
		const parsed = finance({ ...sample, ...own, ...planned }, '');
		const shown = ownPlan(parsed, ok);
		expect(shown.rules?.rules.map((r) => String(r.state))).toEqual(planned.rules.rules.map((r) => r.state));
		expect(shown.month?.amounts?.classes[1]?.amount_eur).toBe('400.00');
		expect(shown.sales).toEqual(parsed.sales);
	});

	test('an old copy calls no rule fine and names no amount', () => {
		const shown = ownPlan(finance({ ...sample, ...own, ...planned }, ''), old);
		expect(new Set(shown.rules?.rules.map((r) => r.state))).toEqual(new Set(['unknown']));
		expect(shown.rules?.rules[0]).toMatchObject({ since: null, note: 'These figures are from 28 Dec 2026.' });
		expect(shown.month).toMatchObject({ amounts: null, gaps: ['These figures are from 28 Dec 2026.'] });
		expect(shown.sales).toMatchObject({ positions: [], problem: 'These figures are from 28 Dec 2026.' });
	});

	test('a state that this version does not know is open', () => {
		const rules = { ...own.rules, rules: [{ ...own.rules.rules[4], state: 'splendid' }] };
		expect(ownPlan(finance({ ...sample, rules }, ''), ok).rules?.rules[0]?.state).toBe('unknown');
	});
});
