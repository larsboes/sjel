import { expect, test } from 'bun:test';
import { nextDay, nextText, openSteps, type Every } from './repeat.js';

const after = (day: string, every: Every, today = day, wanted?: number) => nextDay(day, every, today, wanted)?.day;

test('the next day comes after the due day and after today', () => {
	// Done early, in time and late.
	expect(after('2027-01-08', 'weekly', '2027-01-06')).toBe('2027-01-15');
	expect(after('2027-01-08', 'weekly')).toBe('2027-01-15');
	expect(after('2027-01-08', 'weekly', '2027-01-20')).toBe('2027-01-22');
	expect(after('2027-01-08', 'weekly', '2027-01-15')).toBe('2027-01-22');
	expect(after('2027-01-05', 'daily', '2027-01-06')).toBe('2027-01-07');
	expect(after('2026-11-15', 'monthly', '2027-01-20')).toBe('2027-02-15');
	expect(after('2026-11-15', 'monthly', '2027-01-15')).toBe('2027-02-15');
	expect(after('2026-11-15', 'monthly', '2027-01-14')).toBe('2027-01-15');
	expect(after('2020-03-01', 'yearly', '2027-01-06')).toBe('2027-03-01');
	// Over the change of the clocks.
	expect(after('2027-03-27', 'daily')).toBe('2027-03-28');
	expect(after('2027-03-24', 'weekly')).toBe('2027-03-31');
});

test('a short month takes its last day, and the month after it the kept one', () => {
	const days = ['2027-01-31'];
	let wanted: number | undefined;
	for (let n = 0; n < 5; n++) {
		const next = nextDay(days.at(-1)!, 'monthly', days.at(-1)!, wanted)!;
		days.push(next.day);
		wanted = next.wanted;
	}
	expect(days).toEqual(['2027-01-31', '2027-02-28', '2027-03-31', '2027-04-30', '2027-05-31', '2027-06-30']);
	expect(nextDay('2028-02-29', 'yearly', '2028-02-29')).toEqual({ day: '2029-02-28', wanted: 29 });
	expect(after('2031-02-28', 'yearly', '2031-02-28', 29)).toBe('2032-02-29');
	// A kept day does not count once the task stands on another day.
	expect(after('2027-02-10', 'monthly', '2027-02-10', 31)).toBe('2027-03-10');
	expect(after('2026-12-31', 'monthly')).toBe('2027-01-31');
});

test('nothing follows the last year that a date can name', () => {
	for (const every of ['daily', 'weekly', 'monthly', 'yearly'] as const) expect(after('9999-12-31', every)).toBeUndefined();
});

test('the steps of the next task are open', () => {
	expect(openSteps('Do [x] this\n- [x] One [x]\n  1. [X] Two\n> - [x] Three\n- [ ] Four')).toBe('Do [x] this\n- [ ] One [x]\n  1. [ ] Two\n> - [ ] Three\n- [ ] Four');
});

test('a message names the next day, with the year when it is another one', () => {
	expect(nextText(undefined, '2027-01-06')).toBe('');
	expect(nextText([{ due: '2027-01-15' }], '2027-01-06')).toBe(' Next: Fri 15 Jan.');
	expect(nextText([{ due: '2028-01-15' }], '2027-01-06')).toBe(' Next: Sat 15 Jan 2028.');
	expect(nextText([{ due: '2027-01-15' }, { due: '2027-01-16' }], '2027-01-06')).toBe(' 2 of them come again.');
});
