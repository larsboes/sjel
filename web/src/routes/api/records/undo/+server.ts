import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { undoChange } from '#lib/server/records/edit.js';
import { MAX_EDIT_BYTES, parseUndo } from '#lib/server/records/requests.js';
import type { RequestHandler } from './$types.js';

export const POST: RequestHandler = ({ request, locals }) =>
	answer(async () => undoChange(getApp().db, locals.login, parseUndo(parseJson(await readJsonBytes(request, MAX_EDIT_BYTES)))));
