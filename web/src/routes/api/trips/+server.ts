import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { MAX_TRIP_BYTES } from '#lib/server/limits.js';
import { createTrip, listTrips } from '#lib/server/trips/service.js';
import { parseCreate } from '#lib/server/trips/shapes.js';
import type { RequestHandler } from './$types.js';

/** Only the names, for a tool that adds to a shortlist. A trip that cannot be changed is not `editable`. */
export const GET: RequestHandler = () =>
	Response.json({
		trips: listTrips(getApp().db)
			.filter((trip) => !trip.newer)
			.map(({ id, title, home }) => ({ id, title, editable: home === 'app' }))
	});

export const POST: RequestHandler = ({ request }) =>
	answer(async () => {
		const trip = parseCreate(parseJson(await readJsonBytes(request, MAX_TRIP_BYTES)));
		return { id: createTrip(getApp().db, trip) };
	});
