import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { deleteDraft, MAX_DRAFT_BYTES, readDraft, saveDraft } from '#lib/server/finance/draft.js';
import type { RequestHandler } from './$types.js';

const read = async (request: Request) => parseJson(await readJsonBytes(request, MAX_DRAFT_BYTES));

export const GET: RequestHandler = () => Response.json({ saved: readDraft(getApp().db) }, { headers: { 'Cache-Control': 'no-store' } });
export const PUT: RequestHandler = ({ request, locals }) => answer(async () => saveDraft(getApp().db, locals.login, await read(request)));
export const DELETE: RequestHandler = ({ request }) => answer(async () => deleteDraft(getApp().db, await read(request)));
