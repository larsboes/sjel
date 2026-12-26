import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { mapSettings } from '#lib/server/settings/map.js';
import { points } from '#lib/server/trips/google.js';
import { parsePoints } from '#lib/server/trips/shapes.js';
import type { RequestHandler } from './$types.js';

/** Coordinates that the map page just read from Google, for the other devices and the next visit. */
export const POST: RequestHandler = ({ request }) =>
	answer(async () => {
		const sent = parsePoints(parseJson(await readJsonBytes(request, 200_000)));
		const on = mapSettings(getApp().db) !== null;
		if (on) points.put(sent);
		return { kept: on ? sent.length : 0 };
	});
