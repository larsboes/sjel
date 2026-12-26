import { Database } from 'bun:sqlite';
import { beforeEach, expect, test } from 'bun:test';
import { decisions } from '../../../../test/fixtures.js';
import { migrate } from '../database.js';
import { answerTo, give, settle, waiting } from './answers.js';
import { answers } from './migrations.js';

const { id, evidence } = decisions.action_items[0];
const confirm = { id, evidence, answer: 'confirm' };
let db: Database;
beforeEach(() => {
	db = new Database(':memory:', { strict: true });
	migrate(db, [answers]);
});

function refusal(work: () => unknown): number {
	try {
		work();
	} catch (error) {
		return (error as { status: number }).status;
	}
	return 200;
}

test('only an offered answer for the present evidence is kept', () => {
	expect(refusal(() => give(db, decisions, { ...confirm, evidence: 'old' }))).toBe(409);
	expect(refusal(() => give(db, decisions, { ...confirm, answer: 'delete' }))).toBe(409);
	expect(refusal(() => give(db, decisions, { ...confirm, id: 'other' }))).toBe(409);
	expect(refusal(() => give(db, null, confirm))).toBe(409);
	expect(refusal(() => give(db, decisions, { id }))).toBe(422);
	expect(waiting(db)).toEqual([]);
	give(db, decisions, confirm);
	give(db, decisions, confirm);
	expect(waiting(db)).toEqual([confirm]);
	expect(answerTo(db)({ id, evidence })?.answer).toBe('confirm');
	expect(answerTo(db)({ id, evidence: 'new' })).toBeUndefined();
});

test('an answer can be taken back until the Mac settled it', () => {
	give(db, decisions, confirm);
	give(db, decisions, { ...confirm, answer: null });
	expect(waiting(db)).toEqual([]);
	give(db, decisions, confirm);
	expect(settle(db, { settled: [{ id, evidence: 'old' }] })).toEqual({ settled: 0 });
	expect(settle(db, { settled: [{ id, evidence }] })).toEqual({ settled: 1 });
	expect(refusal(() => give(db, decisions, { ...confirm, answer: null }))).toBe(409);
});

test('a refused answer waits for the owner, who can give it again', () => {
	give(db, decisions, confirm);
	settle(db, { settled: [{ id, evidence, problem: 'The file changed.' }] });
	expect(waiting(db)).toEqual([]);
	expect(answerTo(db)({ id, evidence })?.problem).toBe('The file changed.');
	give(db, decisions, confirm);
	expect(waiting(db)).toEqual([confirm]);
});
