import type { Database } from 'bun:sqlite';
import { beforeEach, expect, test } from 'bun:test';
import { emptyDraft } from '#lib/policy.js';
import { RequestError } from '../body.js';
import { migrate, openDatabase } from '../database.js';
import { deleteDraft, forgetDraft, readDraft, saveDraft } from './draft.js';
import { finance } from './migrations.js';

const ME = 'me@example.com';
const draft = { ...emptyDraft(['Invented Bank'], 1000, '2031-01-01'), loss: 9000 };
let db: Database;
beforeEach(() => {
	db = openDatabase(':memory:');
	migrate(db, [finance]);
});
const save = (revision: string | null, value: object = draft, answered = 1) => saveDraft(db, ME, { revision, draft: value, answered }).revision;
function refused(status: number, work: () => unknown) {
	const before = readDraft(db);
	let error: unknown;
	try {
		work();
	} catch (caught) {
		error = caught;
	}
	expect(error).toBeInstanceOf(RequestError);
	expect((error as RequestError).status).toBe(status);
	expect(readDraft(db)).toEqual(before);
}

test('one device goes on where the other one stopped', () => {
	expect(readDraft(db)).toBeNull();
	const first = save(null);
	expect(readDraft(db)).toEqual({ revision: first, answered: 1, draft });
	const second = save(first, { ...draft, living: 1200 }, 2);
	expect(second).not.toBe(first);
	expect(readDraft(db)).toMatchObject({ answered: 2, draft: { loss: 9000, living: 1200 } });
	// The answer got lost, so the device sends the same again.
	expect(save(first, { ...draft, living: 1200 }, 2)).toBe(second);
});

test('an old device overwrites and deletes nothing', () => {
	const first = save(null);
	refused(409, () => save(null, { ...draft, loss: 1 }));
	const second = save(first, { ...draft, loss: 8000 });
	refused(409, () => save(first, { ...draft, loss: 7000 }));
	refused(409, () => deleteDraft(db, { revision: first }));
	refused(409, () => deleteDraft(db, { revision: null }));
	deleteDraft(db, { revision: second });
	expect(readDraft(db)).toBeNull();
	// Deleting twice is fine, and a deleted draft does not come back from a device that did not see it go.
	deleteDraft(db, { revision: second });
	refused(409, () => save(second, { ...draft, loss: 7000 }));
});

test('the finished plan deletes the draft, and a wrong draft is refused', () => {
	refused(422, () => save(null, { ...draft, goals: 'a house' }));
	refused(422, () => saveDraft(db, ME, { revision: null, draft }));
	save(null);
	forgetDraft(db);
	expect(readDraft(db)).toBeNull();
});
