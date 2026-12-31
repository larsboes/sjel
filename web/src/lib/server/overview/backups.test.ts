import { expect, test } from 'bun:test';
import { backupDays, DAYS } from './backups.js';

const now = Date.parse('2030-03-31T10:00:00Z');
const states = (row: { days: { date: string; state: string }[] }) => Object.fromEntries(row.days.map(({ date, state }) => [date.slice(5), state]));

test('a day counts as missed only between the first backup and the last look', () => {
	const [row] = backupDays([{
		name: 'Web app', since: '2030-03-24T04:40:00+01:00', checked: '2030-03-29T20:00:00+01:00',
		// The second one is after midnight in Berlin and before it in UTC.
		runs: ['2030-03-24T04:40:00+01:00', '2030-03-25T23:30:00Z', '2030-03-28T04:40:00+01:00']
	}], now, [{ name: 'Web app', stamp: Date.parse('2030-03-31T02:40:00Z') }]);
	expect(row!.days).toHaveLength(DAYS);
	expect(states(row!)).toMatchObject({
		'03-23': 'unknown', '03-24': 'saved', '03-25': 'missed', '03-26': 'saved', '03-27': 'missed',
		'03-28': 'saved', '03-29': 'unknown', '03-30': 'unknown', '03-31': 'saved'
	});
	expect(row).toMatchObject({ saved: 4, missed: ['2030-03-25', '2030-03-27'], last: Date.parse('2030-03-31T02:40:00Z') });
});

test('a backup without any evidence is unknown, and a time in the future is not a backup', () => {
	const rows = backupDays([
		{ name: 'New', since: null, checked: null, runs: [] },
		{ name: 'Wrong clock', since: '2031-01-01T00:00:00Z', checked: '2031-01-02T00:00:00Z', runs: ['2031-01-01T00:00:00Z'] }
	], now);
	for (const row of rows) expect(row).toMatchObject({ last: null, saved: 0, missed: [] });
});
