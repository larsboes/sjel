import type { Database } from 'bun:sqlite';
import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { sample } from '../../../../test/finance-sample.js';
import { finance as parseFinance } from '../overview/finance.js';
import { differences, overlap } from '#lib/life/comparison.js';
import { migrate, openDatabase } from '../database.js';
import { changeRecords, createRecord } from '../records/edit.js';
import { records } from '../records/migrations.js';
import { finance } from './migrations.js';
import { planning } from './planning.js';
import { fundingReview, saveScenario, scenarios, setArchived } from './scenarios.js';

const login = 'test@example.com';
const goal = '77777777-1111-4111-8111-111111111111';
const id = '88888888-1111-4111-8111-111111111111';
const request = (revision: string) => ({
	id, revision, name: 'Course', note: 'With monthly contributions',
	choices: { cash: 100, monthly: 20, annual: 0, until: 2031, shock: '', selected: [goal], later: [] }
});
let db: Database;
let folder: string;
let file: string;
let goalRevision: string;
const current = () => planning(db, null, {
	name: 'finance', label: 'Finance', state: 'missing', time: '', at: null, age: ''
}, Date.parse('2030-12-01T10:00:00Z'));

beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'scenario-'));
	file = join(folder, 'test.sqlite');
	db = openDatabase(file);
	migrate(db, [records, finance]);
	goalRevision = createRecord(db, 'goals', login, {
		id: goal, name: 'Course', text: '', values: { target_eur: '250', by: '2031' }
	}).revision;
});
afterEach(() => {
	db.close();
	rmSync(folder, { recursive: true, force: true });
});

test('same-name saves keep their original goals, assumptions and balances after reopening', () => {
	const input = request(current().revision);
	saveScenario(db, login, input, current);
	changeRecords(db, 'goals', login, [{ id: goal, revision: goalRevision, values: { target_eur: '500' } }]);
	expect(saveScenario(db, login, input, current)).toBe(id);
	expect(() => saveScenario(db, login, { ...input, note: 'Other' }, current)).toThrow('different inputs');
	const second = crypto.randomUUID();
	expect(() => saveScenario(db, login, { ...input, id: second }, current)).toThrow('changed');
	saveScenario(db, login, { ...input, id: second, revision: current().revision }, current);
	db.close();
	db = openDatabase(file);
	const copies = scenarios(db);
	expect(copies).toHaveLength(2);
	expect(copies[1]).toMatchObject({ id, last: 90, gap: 0, broker: null });
	expect(copies[1]!.withdrawals[0]!.amount).toBe(250);
	expect(copies[0]).toMatchObject({ id: second, last: 0, gap: 160 });
	expect(copies[1]!.balances.at(-1)).toBe(9000);
	expect(fundingReview(db)).toEqual({ saved: copies[0]!.savedAt, gap: copies[0]!.firstGap });
	expect(differences(copies[0]!, copies[1]!)).toEqual([expect.stringMatching(/Course.*250,00.*500,00/)]);
	expect(JSON.stringify(copies)).not.toContain(login);
});

test('a broker plan freezes the covered balance and refuses manual cash or a securities-only stress', () => {
	const snapshot = parseFinance(sample, '');
	const plan = () => planning(db, snapshot, {
		name: 'finance', label: 'Finance', state: 'ok', time: '', at: null, age: ''
	}, Date.parse('2026-12-29T10:00:00Z'));
	const tracked = plan().tracked!;
	expect(plan().problem).toBeTruthy();
	expect(tracked.value).toBe(36040);
	const input = request(plan().revision);
	const choices = { ...input.choices, tracked: true, cash: null };
	for (const values of [{ cash: 10 }, { shock: '40' }]) {
		expect(() => saveScenario(db, login, { ...input, choices: { ...choices, ...values } }, plan)).toThrow();
	}
	expect(() => saveScenario(db, login, { ...input, choices }, current)).toThrow();
	saveScenario(db, login, { ...input, choices }, plan);
	expect(scenarios(db)[0]).toMatchObject({
		initial: 36040, broker: { tracked: true, scope: tracked.scope, day: tracked.day }
	});
	snapshot.net_worth!.accounts[0]!.value_eur = '34999';
	expect(plan().tracked).toBeNull();
});

test('archive and restore append events and reject an outdated revision', () => {
	saveScenario(db, login, request(current().revision), current);
	const archive = { id, revision: 0, archived: true };
	setArchived(db, login, archive);
	const hidden = scenarios(db)[0]!;
	expect(hidden.archived).toBe(true);
	expect(fundingReview(db)).toBeNull();
	expect(() => setArchived(db, login, { ...archive, archived: false })).toThrow('changed');
	setArchived(db, login, { id, revision: hidden.revision, archived: false });
	expect(scenarios(db)[0]).toMatchObject({ archived: false, last: 90 });
});

test('no saving an unavailable portfolio, imaginary goals, repeated costs or an invalid return', () => {
	const input = request(current().revision);
	for (const values of [{ cash: null }, { cash: 1.005 }, { monthly: 1.001 }, { shock: '40' },
		{ selected: ['missing'] }, { selected: [goal, goal] }, { annual: -100 }, { until: 2030 }]) {
		expect(() => saveScenario(db, login, { ...input, choices: { ...input.choices, ...values } }, current)).toThrow();
	}
	expect(scenarios(db)).toHaveLength(0);
});

test('compare only overlapping months and keep a one-month overlap', () => {
	const a = { start: 5, end: 7, balances: [10, 20, 30] };
	const b = { start: 6, end: 8, balances: [50, 60, 70] };
	expect(overlap(a, b)).toEqual({ start: 6, end: 7, first: [20, 30], second: [50, 60], peak: 60 });
	expect(overlap(a, { start: 7, end: 7, balances: [4] })?.first).toEqual([30]);
	expect(overlap(a, { start: 8, end: 8, balances: [4] })).toBeNull();
});
