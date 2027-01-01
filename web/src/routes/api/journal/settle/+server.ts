import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { settleJournal } from '#lib/server/journal/edits.js';
import type { RequestHandler } from './$types.js';

/** The Mac sends this after the new journal. */
export const POST: RequestHandler = ({ request }) => answer(async () => settleJournal(getApp().db, parseJson(await readJsonBytes(request, 1024 * 1024))));
