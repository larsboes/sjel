import { give, MAX_ANSWER_BYTES, waiting } from '#lib/server/answers/answers.js';
import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import type { RequestHandler } from './$types.js';

/** What the Mac has to apply. */
export const GET: RequestHandler = () => Response.json({ schema: 1, answers: waiting(getApp().db) });

/** `{id, evidence, answer}` from the owner. */
export const POST: RequestHandler = ({ request }) =>
	answer(async () => {
		const body = parseJson(await readJsonBytes(request, MAX_ANSWER_BYTES));
		const { db, snapshots } = getApp();
		const found = snapshots.get('decisions');
		return give(db, found.state === 'ok' ? found.data : null, body);
	});
