import { getApp } from '#lib/server/app.js';
import { loadRecord } from '#lib/server/records/load.js';
import { tripsWithPlace } from '#lib/server/trips/service.js';
import { readPlace } from '#lib/server/trips/vault.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) =>
	loadRecord('places', params.id, ({ id }) => {
		const { db } = getApp();
		const { lat, lon } = readPlace(db, id)!;
		return [
			...tripsWithPlace(db, id).map((trip) => ({ href: `/trips/${encodeURIComponent(trip.id)}`, label: trip.title })),
			...(lat === null ? [] : [{ href: `https://www.google.com/maps/search/?api=1&query=${lat},${lon}`, label: 'Open in Google Maps' }])
		];
	});
