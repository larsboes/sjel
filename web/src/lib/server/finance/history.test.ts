import { expect, test } from 'bun:test';
import { sample } from '../../../../test/finance-sample.js';
import { migrate, openDatabase } from '../database.js';
import { finance as shape } from '../overview/finance.js';
import { recordDay, valueHistory } from './history.js';
import { finance } from './migrations.js';

const upload = (more: object) =>
	shape({ ...sample, net_worth: { ...sample.net_worth, securities: { ...sample.net_worth.securities, ...more } } }, '');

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
