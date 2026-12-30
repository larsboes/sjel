import { expect, test } from 'bun:test';
import { sample } from '../../../../test/finance-sample.js';
import { migrate, openDatabase } from '../database.js';
import { finance as shape } from '../overview/finance.js';
import { recordDay, valueHistory } from './history.js';
import { finance } from './migrations.js';
import { observed } from '#lib/life/comparison.js';
import { monthIndex } from '#lib/life/scenario.js';

const upload = (more: object) =>
	shape({ ...sample, net_worth: { ...sample.net_worth, securities: { ...sample.net_worth.securities, ...more } } }, '');

test('a later correction cannot inherit proof of complete coverage', () => {
	const db = openDatabase(':memory:');
	migrate(db, [finance]);
	recordDay(db, upload({ missing: [] }));
	const valid = valueHistory(db)[0]!;
	expect(valid.scope).toBeTruthy();
	recordDay(db, upload({ missing: [], accounts: ['another'] }));
	expect(valueHistory(db)[0]!.scope).toBeNull();
	recordDay(db, upload({ missing: [] }));
	db.run("update securities_days set value_eur = '0.00'");
	expect(valueHistory(db)[0]!.scope).toBeNull();
	recordDay(db, upload({ missing: [] }));
	recordDay(db, upload({ missing: ['Unknown'] }));
	expect(valueHistory(db)[0]!.scope).toBeNull();
	db.close();
});

test('compare the last reading per month only after saving, keeping holes and changed accounts', () => {
	const start = monthIndex('2030-09-10');
	const plan = { start, end: start + 4, today: '2030-09-10', balances: [1000, 1100, 1200, 1300, 1400] };
	const point = (day: string, scope: string | null = 'a') => ({ day, scope, accounts: '[]', value_eur: '12.34', cost_eur: null });
	const rows = observed(plan, [point(plan.today), point('2030-10-25'), point('2030-10-07'),
		point('2030-12-01'), point('2030-12-29', 'b'), point('2031-01-03', null), point('2031-01-11')], 'a', '2031-01-10');
	expect(rows.map((r) => r.difference)).toEqual([null, 134, null, null, null]);
	expect(rows[1]!.day).toBe('2030-10-25');
	expect(rows[3]!.issue).toBe('Different accounts');
	expect(rows[4]!.issue).toBe('Coverage unknown');
});

test('keeps one line for each day that a broker valued', () => {
	const db = openDatabase(':memory:');
	migrate(db, [finance]);
	recordDay(db, upload({ as_of: '2026-12-27', value_eur: '100.00', cost_eur: null }));
	recordDay(db, upload({ as_of: '2026-12-26', value_eur: '90.00' }));
	recordDay(db, upload({ as_of: '2026-12-27', value_eur: '110.00', cost_eur: null }));
	expect(valueHistory(db).map((d) => [d.day, d.value_eur, d.cost_eur])).toEqual([
		['2026-12-26', '90.00', '29500.00'],
		['2026-12-27', '110.00', null]
	]);
});

test('an upload without a broker date adds nothing', () => {
	const db = openDatabase(':memory:');
	migrate(db, [finance]);
	recordDay(db, upload({ as_of: null }));
	recordDay(db, shape({ ...sample, net_worth: { ...sample.net_worth, securities: undefined } }, ''));
	recordDay(db, shape({ schema_version: 1, generated: '2026-12-29T01:00:00Z' }, ''));
	expect(valueHistory(db)).toEqual([]);
});
