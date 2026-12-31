import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { MAX_TRIP_BYTES } from '#lib/server/limits.js';
import { hideArrival, takeArrivals } from '#lib/server/trips/arrivals.js';
import { parseArrivals, parseHidden } from '#lib/server/trips/shapes.js';
import { readTrip } from '#lib/server/trips/service.js';
import type { RequestHandler } from './$types.js';

/** When journeys arrived. Sending the same ones again changes nothing. */
export const POST: RequestHandler = ({ request }) =>
	answer(async () => takeArrivals(getApp().db, parseArrivals(parseJson(await readJsonBytes(request, MAX_TRIP_BYTES)))));

/** Takes a wrong arrival away, or brings it back. */
export const PATCH: RequestHandler = ({ request }) =>
	answer(async () => {
		const { db } = getApp(), change = parseHidden(parseJson(await readJsonBytes(request, MAX_TRIP_BYTES)));
		hideArrival(db, change);
		return { arrivals: readTrip(db, change.trip_id).arrivals };
	});
