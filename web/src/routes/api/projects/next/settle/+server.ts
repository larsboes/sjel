import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { MAX_NEXT_BYTES, settleSteps } from '#lib/server/projects/next.js';
import type { RequestHandler } from './$types.js';

/** The Mac sends this after the new notes, so the old step never comes back in between. */
export const POST: RequestHandler = ({ request }) =>
	answer(async () => settleSteps(getApp().db, parseJson(await readJsonBytes(request, MAX_NEXT_BYTES))));
