import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { createLayout } from '#lib/server/rooms/store.js';
import type { RequestHandler } from './$types.js';

export const POST: RequestHandler = ({ request, locals }) =>
	answer(async () =>
		createLayout(getApp().db, locals.login, parseJson(await readJsonBytes(request, 512 * 1024)))
	);
