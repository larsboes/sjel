import { ZONE } from '#lib/overview-time.js';
import { getApp } from '#lib/server/app.js';
import { loadRecord } from '#lib/server/records/load.js';
import { listTrips, tripsWithPlace } from '#lib/server/trips/service.js';
import { readPlace } from '#lib/server/trips/vault.js';
import { localTime } from '#lib/trips/time.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params: { id } }) => {
	const { db } = getApp();
	const record = loadRecord('places', id, () => {
		const { lat, lon } = readPlace(db, id)!;
		return lat === null ? [] : [{ href: `https://www.google.com/maps/search/?api=1&query=${lat},${lon}`, label: 'Open in Google Maps' }];
	});
	const trips = tripsWithPlace(db, id).map(({ id, title, home, saved }) => ({ id, title, home, saved }));
	const today = localTime(Date.now(), ZONE).date;
	return {
		...record,
		trips,
		/** The trips that can still take this place, the next one first. */
		open: listTrips(db)
			.filter((trip) => trip.home === 'app' && !trip.newer && !trip.sample && trip.status !== 'cancelled' && (!trip.end || trip.end >= today) && !trips.some(({ id }) => id === trip.id))
			.toSorted((a, b) => (a.start ?? '9999').localeCompare(b.start ?? '9999'))
			.map(({ id, title, start, end }) => ({ id, title, start, end }))
	};
};
