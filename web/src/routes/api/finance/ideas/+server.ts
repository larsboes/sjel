import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { ideas, MAX_IDEA_BYTES, saveIdea, undoIdea } from '#lib/server/finance/ideas.js';
import type { RequestHandler } from './$types.js';

const read = async (request: Request) => parseJson(await readJsonBytes(request, MAX_IDEA_BYTES));

export const GET: RequestHandler = () => Response.json({ ideas: ideas(getApp().db) }, { headers: { 'Cache-Control': 'no-store' } });
export const PUT: RequestHandler = ({ request, locals }) => answer(async () => saveIdea(getApp().db, locals.login, await read(request)));
/** Takes back the last change. */
export const POST: RequestHandler = ({ request, locals }) => answer(async () => undoIdea(getApp().db, locals.login, await read(request)));
