import { error, redirect } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { RequestError } from '#lib/server/body.js';
import { mapSettings } from '#lib/server/settings/map.js';
import { outlineOf, points } from '#lib/server/trips/google.js';
import { readTrip } from '#lib/server/trips/service.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const settings = mapSettings(getApp().db);
	if (!settings) redirect(303, `/trips/${encodeURIComponent(params.id)}`);
	try {
		const trip = outlineOf(readTrip(getApp().db, params.id));
		const ids = [...trip.stops, ...trip.ideas].flatMap((s) => s.google ?? []);
		return { trip, settings, points: points.get(ids) };
	} catch (problem) {
		if (problem instanceof RequestError) error(problem.status, problem.message);
		throw problem;
	}
};
