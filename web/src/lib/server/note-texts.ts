/**
 * New texts for notes that the Mac owns. A text waits here until the Mac wrote it into the note, or refused it because
 * the note had changed. Then the owner decides.
 */
import type { Database } from 'bun:sqlite';
import { RequestError } from './body.js';
import { filled, nullable, object, optional, ShapeError, text, type Of, type Shape } from './shape.js';

export function readAs<T>(shape: Shape<T>, body: unknown): T {
	try {
		return shape(body, '');
	} catch (error) {
		if (error instanceof ShapeError) throw new RequestError(422, error.message);
		throw error;
	}
}

export const problem = optional(nullable(filled), null);
/** What the Mac says about one text. */
export const settledText = object({ note: filled, id: filled, problem });
const given = object({ note: filled, was: text, body: nullable(text), dismiss: optional(text, '') });

type Text = { note: string; id: string; was: string; body: string };
export type WaitingText = Text & { problem: string | null };

export class TextQueue {
	/** The table has the columns of `WaitingText`, one row for each note. */
	constructor(private readonly table: 'project_text' | 'journal_text') {}

	/** What the Mac still has to write. */
	waiting = (db: Database) => db.query<Text, []>(`select note, id, was, body from ${this.table} where problem is null`).all();

	of = (db: Database, note: string) => db.query<WaitingText, [string]>(`select * from ${this.table} where note = ?`).get(note);

	/** One submission at a time. Only a text that the Mac has refused can be dismissed. */
	give(db: Database, notes: { id: string; body: string }[], input: unknown) {
		const { note, was, body, dismiss } = readAs(given, input);
		if (body === null) {
			const deleted = db.query(`delete from ${this.table} where note = ? and id = ? and problem is not null`).run(note, dismiss);
			if (!deleted.changes) throw new RequestError(409, 'This edit is no longer waiting for review.');
			return { dismissed: true };
		}
		if (notes.find(({ id }) => id === note)?.body !== was) throw new RequestError(409, 'The note changed. Copy your text before reloading.');
		if (!body.trim() || body.includes('\0') || body.length > 128_000) throw new RequestError(422, 'Enter between 1 and 128,000 characters.');
		const id = crypto.randomUUID();
		const saved = db.query(`insert or ignore into ${this.table} values (?, ?, ?, ?, null)`).run(note, id, was, body);
		if (!saved.changes) throw new RequestError(409, 'Another edit is waiting for this note. Copy your text before reloading.');
		return { id };
	}

	settle = (db: Database, rows: Of<typeof settledText>[]) =>
		rows.reduce((count, { note, id, problem }) => count + (problem === null
			? db.query(`delete from ${this.table} where note = ? and id = ?`).run(note, id)
			: db.query(`update ${this.table} set problem = ? where note = ? and id = ?`).run(problem, note, id)
		).changes, 0);
}
