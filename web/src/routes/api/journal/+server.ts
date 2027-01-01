import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { dropEntry, giveEntry, journalTexts, waitingEntries } from '#lib/server/journal/edits.js';
import type { RequestHandler } from './$types.js';

const MAX_BYTES = 128 * 1024;

/** What the Mac has to write into the journal. */
export const GET: RequestHandler = () => {
	const { db } = getApp();
	return Response.json({ schema: 1, entries: waitingEntries(db), texts: journalTexts.waiting(db) });
};

/** `{id, day, time, text}` from the owner. */
export const POST: RequestHandler = ({ request }) => answer(async () => giveEntry(getApp().db, parseJson(await readJsonBytes(request, MAX_BYTES))));

/** `{id}` takes an entry back while it waits. */
export const DELETE: RequestHandler = ({ request }) => answer(async () => dropEntry(getApp().db, parseJson(await readJsonBytes(request, MAX_BYTES))));
