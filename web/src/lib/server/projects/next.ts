/**
 * New next steps for project notes. The note stays the source: the Mac collects a step, writes it into the note when
 * that still says what the owner saw, and settles it here. Until then the pages show the new step.
 */
import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';
import type { Note } from '../overview/notes.js';
import { filled, list, nullable, object, optional, ShapeError, text, type Shape } from '../shape.js';

export const MAX_NEXT_BYTES = 64 * 1024;
export const MAX_NEXT = 500;

type Step = { note: string; was: string; next: string; problem: string | null };
export type Waiting = Pick<Step, 'next' | 'problem'>;

const given = object({ note: filled, was: text, next: nullable(text) });
const settled = object({ settled: list(object({ note: filled, next: text, problem: optional(nullable(filled), null) })) });

function read<T>(shape: Shape<T>, body: unknown): T {
	try {
		return shape(body, '');
	} catch (error) {
		if (error instanceof ShapeError) throw new RequestError(422, error.message);
		throw error;
	}
}

const all = (db: Database) => db.query<Step, []>('select note, was, next, problem from next_steps order by given_at').all();

/** What the Mac still has to write. A step that failed waits for the owner. */
export const waitingSteps = (db: Database) =>
	all(db).filter(({ problem }) => problem === null).map(({ note, was, next }) => ({ note, was, next }));

/** The step that waits for this note, or null. A step for an older text of the note does not count. */
export const stepFor = (db: Database, { id, next }: Note): Waiting | null => {
	const step = all(db).find((one) => one.note === id && one.was === next);
	return step ? { next: step.next, problem: step.problem } : null;
};

/** The notes as they are after the Mac wrote what waits. */
export function withSteps(db: Database, notes: Note[]): Note[] {
	const steps = new Map(all(db).filter(({ problem }) => problem === null).map((step) => [step.note, step]));
	return notes.map((note) => {
		const step = steps.get(note.id);
		return step?.was === note.next ? { ...note, next: step.next } : note;
	});
}

/** Keeps a new step. `was` is the step in the note that the owner saw. `null` takes the new one back. */
export function giveStep(db: Database, notes: Note[], body: unknown, now = new Date()): { next: string } {
	const { note, was, next } = read(given, body);
	const drop = () => db.query('delete from next_steps where note = ?').run(note).changes;
	if (next === null) {
		if (!drop()) throw new RequestError(409, 'The note has it already.');
		return { next: was };
	}
	const step = next.replace(/\s+/g, ' ').trim();
	if (step.length > MAX_NEXT) throw new RequestError(422, `Use at most ${MAX_NEXT} characters.`);
	if (notes.find(({ id }) => id === note)?.next !== was) throw new RequestError(409, 'The note changed in the meantime. Nothing was saved.');
	if (step === was) drop();
	else
		db.query(
			`insert into next_steps values (?, ?, ?, ?, null) on conflict (note) do update
			set was = excluded.was, next = excluded.next, given_at = excluded.given_at, problem = null`
		).run(note, was, step, now.toISOString());
	return { next: step };
}

/** The Mac is done with these. One with a problem comes back to the owner. A newer step stays. */
export function settleSteps(db: Database, body: unknown): { settled: number } {
	const rows = read(settled, body).settled;
	let count = 0;
	db.transaction(() => {
		for (const { note, next, problem } of rows)
			count += (problem === null
				? db.query('delete from next_steps where note = ? and next = ?').run(note, next)
				: db.query('update next_steps set problem = ? where note = ? and next = ?').run(problem, note, next)
			).changes;
	})();
	return { settled: count };
}
