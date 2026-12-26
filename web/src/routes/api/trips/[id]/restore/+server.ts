import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { MAX_TRIP_BYTES } from '#lib/server/limits.js';
import { restoreTrip } from '#lib/server/trips/service.js';
import { parseRestore } from '#lib/server/trips/shapes.js';
import type { RequestHandler } from './$types.js';

export const POST: RequestHandler = ({ params, request }) =>
	answer(async () => {
		const { base_revision, revision } = parseRestore(parseJson(await readJsonBytes(request, MAX_TRIP_BYTES)));
		return restoreTrip(getApp().db, params.id, base_revision, revision);
	});
