import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { journalTexts } from '#lib/server/journal/edits.js';
import type { RequestHandler } from './$types.js';

/** `{note, was, body}` from the owner. */
export const POST: RequestHandler = ({ request }) =>
	answer(async () => {
		const body = parseJson(await readJsonBytes(request, 1024 * 1024));
		const { db, snapshots } = getApp();
		const found = snapshots.get('journal');
		return journalTexts.give(db, found.state === 'ok' ? found.data.notes : [], body);
	});
