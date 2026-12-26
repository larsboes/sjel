import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { changeLayout, deleteLayout } from '#lib/server/rooms/store.js';
import type { RequestHandler } from './$types.js';

export const PUT: RequestHandler = ({ params, request, locals }) =>
	answer(async () =>
		changeLayout(getApp().db, locals.login, params.id, parseJson(await readJsonBytes(request, 512 * 1024)))
	);

export const DELETE: RequestHandler = ({ params, request }) =>
	answer(async () => deleteLayout(getApp().db, params.id, parseJson(await readJsonBytes(request, 1024))));
