import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { MAX_SCAN_BYTES } from '#lib/server/rooms/scan.js';
import { storeScan } from '#lib/server/rooms/store.js';
import type { RequestHandler } from './$types.js';

export const PUT: RequestHandler = ({ request, locals }) =>
	answer(async () =>
		storeScan(getApp().db, locals.login, parseJson(await readJsonBytes(request, MAX_SCAN_BYTES)))
	);
