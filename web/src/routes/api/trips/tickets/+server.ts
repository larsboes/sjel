import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { MAX_TRIP_BYTES } from '#lib/server/limits.js';
import { takeTicket } from '#lib/server/trips/tickets.js';
import { parseTicket } from '#lib/server/trips/shapes.js';
import type { RequestHandler } from './$types.js';

/** A ticket from the iPhone. It goes into the trip of its days, or makes a trip. */
export const POST: RequestHandler = ({ request }) =>
	answer(async () => takeTicket(getApp().db, parseTicket(parseJson(await readJsonBytes(request, MAX_TRIP_BYTES)))));
