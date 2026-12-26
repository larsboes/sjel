import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { MAX_TRIP_BYTES } from '#lib/server/limits.js';
import { changePacking } from '#lib/server/trips/service.js';
import { parsePackingChange } from '#lib/server/trips/shapes.js';
import type { RequestHandler } from './$types.js';

export const POST: RequestHandler = ({ params, request }) =>
	answer(async () => {
		const change = parsePackingChange(parseJson(await readJsonBytes(request, MAX_TRIP_BYTES)));
		return changePacking(getApp().db, params.id, change);
	});
