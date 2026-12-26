import { MAX_ANSWER_BYTES, settle } from '#lib/server/answers/answers.js';
import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import type { RequestHandler } from './$types.js';

/** The Mac sends this after its new decision list, so an applied item never comes back in between. */
export const POST: RequestHandler = ({ request }) =>
	answer(async () => settle(getApp().db, parseJson(await readJsonBytes(request, MAX_ANSWER_BYTES))));
