/** Moves items, places or people between the vault and the app. Trips have a move of their own, with their plans. */
import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';
import { anything, flag, integer, object, optional, ShapeError, type Shape } from '../shape.js';
import { canEdit } from './edit.js';
import { isNoteKind, type RecordKind } from './fields.js';
import { parseBundle, planImport, type Counts } from './import.js';
import { checked } from './requests.js';

export type Owner = 'vault' | 'app';
export const owner: Shape<Owner> = (value) => {
	if (value !== 'vault' && value !== 'app') throw new ShapeError('owner is not vault or app.');
	return value;
};

export const parseRecordMove = checked(
	object({
		owner,
		write: optional(flag, false),
		/** How many stored records may have no note in the vault. */
		accept_missing: optional(integer, 0),
		/** How many records changed in the app may become hidden by the notes, on the way back. */
		accept_edited: optional(integer, 0),
		bundle: optional(anything, undefined)
	})
);
export type RecordMove = ReturnType<typeof parseRecordMove>;

/** Why a kind cannot move to the app, or null. The app must hold exactly what the vault holds now. */
export function importProblem(kind: string, { added, changed, missing }: Counts, accepted: number): string | null {
	if (added || changed) return `The vault has ${added} new and ${changed} changed ${kind} since the last import. Import them first.`;
	if (missing !== accepted)
		return `${missing} stored ${kind} have no note in the vault. Send that number as accept_missing to keep them in the app.`;
	return null;
}

/** Totals only, because an answer can end in a log. */
export function recordReport(db: Database, kind: RecordKind) {
	const count = (sql: string) => db.query<{ n: number }, []>(sql).get()!.n;
	return {
		owner: (canEdit(db, kind) ? 'app' : 'vault') as Owner,
		records: count(`select count(*) as n from ${kind}`),
		edited: count(`select count(distinct record_id) as n from record_changes where kind = '${kind}'`)
	};
}

/** Without `write` it only reports. `backup` runs before the change and returns the name of the checked copy. */
export function moveRecords(db: Database, kind: RecordKind, move: RecordMove, backup: () => string) {
	if (!isNoteKind(kind)) throw new RequestError(409, `The app always owns the ${kind}.`);
	const before = recordReport(db, kind);
	let counts: Counts | null = null;
	let problem: string | null = null;
	if (before.owner === move.owner) problem = `The ${kind} belong to the ${move.owner} already.`;
	else if (move.owner === 'app') {
		if (move.bundle === undefined) throw new RequestError(422, 'A move to the app needs a new bundle of the vault, to compare it with the last import.');
		counts = planImport(db, parseBundle(move.bundle)).counts[kind];
		problem = importProblem(kind, counts, move.accept_missing);
	} else if (before.edited !== move.accept_edited)
		problem = `${before.edited} ${kind} changed in the app. The next import replaces them with their notes. Send that number as accept_edited to allow it.`;
	const report = { ...before, to: move.owner, written: false, problem, import: counts, backup: null as string | null };
	if (!move.write) return report;
	if (problem) throw new RequestError(409, `${problem} Nothing was changed.`);
	const copy = backup();
	db.query('update record_owners set owner = ? where kind = ?').run(move.owner, kind);
	return { ...report, owner: move.owner, written: true, backup: copy };
}
