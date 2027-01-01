import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { giveStep, MAX_NEXT_BYTES, projectTexts, waitingSteps } from '#lib/server/projects/next.js';
import type { RequestHandler } from './$types.js';

/** What the Mac has to write into the notes. */
export const GET: RequestHandler = () => {
	const { db } = getApp();
	const texts = projectTexts.waiting(db);
	return Response.json({ schema: 1, steps: waitingSteps(db), ...(texts.length && { texts }) });
};

/** `{note, was, next}` from the owner. */
export const POST: RequestHandler = ({ request }) =>
	answer(async () => {
		const body = parseJson(await readJsonBytes(request, MAX_NEXT_BYTES));
		const { db, snapshots } = getApp();
		const found = snapshots.get('notes');
		return giveStep(db, found.state === 'ok' ? found.data.notes : [], body);
	});
