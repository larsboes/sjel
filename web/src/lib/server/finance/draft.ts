import type { Database } from 'bun:sqlite';
import type { Draft } from '#lib/policy.js';
import { RequestError } from '../body.js';
import { checked } from '../records/requests.js';
import { integer, list, nullable, number, object, text } from '../shape.js';

const shape = object({
	loss: nullable(number),
	goals: list(object({ name: text, needed_by: text, amount: nullable(number) })),
	living: nullable(number), months: nullable(number), reserve: nullable(number), upcoming: nullable(number), monthly: nullable(number),
	targets: list(object({ name: text, weight: nullable(number) })),
	custodians: list(text),
	review_by: text
});
const revision = nullable(text);
const parseSave = checked(object({ revision, draft: shape, answered: integer }));
const parseDelete = checked(object({ revision }));
export const MAX_DRAFT_BYTES = 32 * 1024;

export type SavedDraft = { revision: string; answered: number; draft: Draft };
type Row = { revision: string; answered: number; draft: string };

/**
 * The one draft of the investment plan. It names goals and amounts, so only its own address gives it out: no page, no
 * record and nothing in Explore holds it.
 */
export function readDraft(db: Database): SavedDraft | null {
	const row = db.query<Row, []>('select revision, answered, draft from finance_draft').get();
	return row && { revision: row.revision, answered: row.answered, draft: JSON.parse(row.draft) as Draft };
}

/** Null is a draft that is not here. A device that saw another one must look at it before it writes. */
function expect(db: Database, seen: string | null): void {
	const now = readDraft(db)?.revision ?? null;
	if (now !== seen) throw new RequestError(409, now ? 'Another device changed the draft.' : 'Another device deleted the draft.');
}

export function saveDraft(db: Database, login: string, value: unknown): { revision: string } {
	const { revision: seen, draft, answered } = parseSave(value);
	return db.transaction(() => {
		const before = readDraft(db);
		// The same draft again, after an answer that got lost.
		if (before && before.answered === answered && JSON.stringify(before.draft) === JSON.stringify(draft)) return { revision: before.revision };
		expect(db, seen);
		const next = crypto.randomUUID();
		db.query('insert or replace into finance_draft (id, revision, answered, draft, saved_at, login) values (1, ?, ?, ?, ?, ?)')
			.run(next, answered, JSON.stringify(draft), new Date().toISOString(), login);
		return { revision: next };
	}).immediate();
}

export function deleteDraft(db: Database, value: unknown): { revision: null } {
	const { revision: seen } = parseDelete(value);
	return db.transaction(() => {
		if (readDraft(db)) expect(db, seen);
		forgetDraft(db);
		return { revision: null };
	}).immediate();
}

/** The Mac has the finished file, so the draft has done its work. */
export const forgetDraft = (db: Database) => void db.run('delete from finance_draft');
