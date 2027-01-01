import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { storeFronts } from '#lib/server/rooms/store.js';
import type { RequestHandler } from './$types.js';

export const PUT: RequestHandler = ({ params: { flat, stamp }, request, locals }) =>
	answer(async () => storeFronts(getApp().db, locals.login, flat, stamp, parseJson(await readJsonBytes(request, 64 * 1024))));
