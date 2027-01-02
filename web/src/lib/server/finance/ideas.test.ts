import type { Database } from 'bun:sqlite';
import { beforeEach, expect, test } from 'bun:test';
import { RequestError } from '../body.js';
import { migrate, openDatabase } from '../database.js';
import { ideas, saveIdea, undoIdea } from './ideas.js';
import { finance } from './migrations.js';

const ME = 'me@example.com';
const ID = '00000000-0000-4000-8000-000000000001';
const idea = { name: 'Invented harbours', state: 'looking', theme: 'shipping', why: 'Trade grows', against: '', wrong: '', note: '' };
let db: Database;
beforeEach(() => {
	db = openDatabase(':memory:');
	migrate(db, [finance]);
});
const save = (revision: number | null, changes: object = {}, removed = false, id = ID) =>
	saveIdea(db, ME, { id, revision, idea: { ...idea, ...changes }, removed }).revision;
const undo = (revision: number) => undoIdea(db, ME, { id: ID, revision }).revision;
function refused(status: number, work: () => unknown) {
	const before = ideas(db);
	let error: unknown;
	try {
		work();
	} catch (caught) {
		error = caught;
	}
	expect(error).toBeInstanceOf(RequestError);
	expect((error as RequestError).status).toBe(status);
	expect(ideas(db)).toEqual(before);
}

test('an idea changes, goes and comes back', () => {
	const first = save(null);
	const second = save(first, { state: 'rejected', against: 'Too many ships' });
	expect(ideas(db)).toMatchObject([{ ...idea, state: 'rejected', against: 'Too many ships', revision: second }]);
	const gone = save(second, { state: 'rejected', against: 'Too many ships' }, true);
	expect(ideas(db)).toEqual([]);
	const back = undo(gone);
	expect(ideas(db)).toMatchObject([{ state: 'rejected', revision: back }]);
	// Undo of a new idea removes it, and nothing leaves the table.
	db.run('delete from finance_idea_versions');
	undo(save(null));
	expect(ideas(db)).toEqual([]);
	expect(db.query<{ n: number }, []>('select count(*) as n from finance_idea_versions').get()!.n).toBe(2);
});

test('an old device overwrites nothing, and a repeated save is one save', () => {
	const first = save(null);
	expect(save(null)).toBe(first);
	const second = save(first, { why: 'Other' });
	expect(save(first, { why: 'Other' })).toBe(second);
	refused(409, () => save(first, { why: 'Third' }));
	refused(409, () => undo(first));
});

test('a field that this version does not know stays', () => {
	const first = save(null);
	db.query('update finance_idea_versions set content = json_set(content, \'$.later\', \'kept\') where revision = ?').run(first);
	save(first, { why: 'Changed' });
	expect(ideas(db)[0]).toMatchObject({ why: 'Changed', later: 'kept' });
});

test('wrong fields are refused', () => {
	refused(422, () => save(null, { state: 'bought' }));
	refused(422, () => save(null, { name: ' ' }));
	refused(422, () => save(null, { name: 'x'.repeat(81) }));
	refused(422, () => save(null, { why: 'x'.repeat(2001) }));
	refused(422, () => save(null, { note: 'javascript:alert(1)' }));
	refused(422, () => save(null, {}, false, 'not-a-uuid'));
	refused(404, () => undo(1));
});

test('the order stays when an idea changes', () => {
	const other = '00000000-0000-4000-8000-000000000002';
	const first = save(null);
	save(null, { name: 'Second' }, false, other);
	save(first, { why: 'Changed' });
	expect(ideas(db).map((i) => i.name)).toEqual(['Invented harbours', 'Second']);
});
