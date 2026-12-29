import { expect, test } from 'bun:test';
import { deadline, needsAttention } from './tax-returns.js';

const open = { duty: 'required', state: 'collecting', due: '2027-08-02', days_left: 216, filed_on: null };

test('names the deadline that counts and never turns an open question into a duty', () => {
	expect(deadline(open)).toBe('Due 2 Aug 2027');
	expect(deadline({ ...open, days_left: 12 })).toBe('Due 2 Aug 2027, 12 days left');
	expect(deadline({ ...open, due: '2026-07-31', days_left: -151 })).toBe('Was due 31 Jul 2026');
	expect(deadline({ ...open, duty: 'unknown', due: '2026-07-31', days_left: -151 })).toBe('If required, was due 31 Jul 2026');
	expect(deadline({ ...open, state: 'filed', due: null, days_left: null, filed_on: '2026-05-02' })).toBe('Filed 2 May 2026');
	expect(deadline({ ...open, state: 'assessed', due: null, days_left: null })).toBe('Assessed');
});

test('only a near or passed deadline is on the overview', () => {
	expect([216, 60, 0, -151, null].map((days_left) => needsAttention({ days_left }))).toEqual([false, true, true, true, false]);
});
