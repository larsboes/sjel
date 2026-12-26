/**
 * Answers to the decisions of the security scan. The owner gives one on the iPhone. The Mac collects it, checks it
 * again, applies it and settles it here. The app itself changes nothing on the Mac.
 */
import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';
import type { Decisions } from '../overview/schemas.js';
import { filled, list, nullable, object, optional, ShapeError, type Shape } from '../shape.js';

export const MAX_ANSWER_BYTES = 64 * 1024;

export type Answer = { id: string; evidence: string; answer: string; problem: string | null };

const given = object({ id: filled, evidence: filled, answer: nullable(filled) });
const settled = object({ settled: list(object({ id: filled, evidence: filled, problem: optional(nullable(filled), null) })) });

function read<T>(shape: Shape<T>, body: unknown): T {
	try {
		return shape(body, '');
	} catch (error) {
		if (error instanceof ShapeError) throw new RequestError(422, error.message);
		throw error;
	}
}

const all = (db: Database) =>
	db.query<Answer, []>('select id, evidence, answer, problem from decision_answers order by given_at').all();

/** What the Mac still has to do. An answer that failed waits for the owner. */
export const waiting = (db: Database) =>
	all(db).filter(({ problem }) => problem === null).map(({ id, evidence, answer }) => ({ id, evidence, answer }));

/** The answer to exactly this item, or nothing. An answer to older evidence does not count. */
export function answerTo(db: Database): (item: { id: string; evidence: string }) => Answer | undefined {
	const known = new Map(all(db).map((row) => [row.id, row]));
	return ({ id, evidence }) => {
		const row = known.get(id);
		return row?.evidence === evidence ? row : undefined;
	};
}

/** Keeps an answer that the last scan offers for this evidence. `null` takes it back while the Mac has not applied it. */
export function give(db: Database, decisions: Decisions | null, body: unknown, now = new Date()): { answer: string | null } {
	const { id, evidence, answer } = read(given, body);
	if (answer === null) {
		const { changes } = db.query('delete from decision_answers where id = ? and evidence = ?').run(id, evidence);
		if (!changes) throw new RequestError(409, 'The Mac has already applied it.');
		return { answer };
	}
	const item = decisions?.action_items.find((one) => one.id === id && one.evidence === evidence);
	if (!item?.answers.some((offer) => offer.id === answer)) throw new RequestError(409, 'This changed in the meantime, so nothing was done.');
	db.query(
		`insert into decision_answers values (?, ?, ?, ?, null) on conflict (id) do update
		set evidence = excluded.evidence, answer = excluded.answer, given_at = excluded.given_at, problem = null`
	).run(id, evidence, answer, now.toISOString());
	return { answer };
}

/** The Mac is done with these. One with a problem comes back to the owner. */
export function settle(db: Database, body: unknown): { settled: number } {
	const rows = read(settled, body).settled;
	let count = 0;
	db.transaction(() => {
		for (const { id, evidence, problem } of rows)
			count += (problem === null
				? db.query('delete from decision_answers where id = ? and evidence = ?').run(id, evidence)
				: db.query('update decision_answers set problem = ? where id = ? and evidence = ?').run(problem, id, evidence)
			).changes;
	})();
	return { settled: count };
}
