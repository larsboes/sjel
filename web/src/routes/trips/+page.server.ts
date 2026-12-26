import { getApp } from '#lib/server/app.js';
import { deletedTrips, listTrips } from '#lib/server/trips/service.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ url }) => {
	const { db } = getApp();
	return { trips: listTrips(db), deleted: deletedTrips(db), justDeleted: url.searchParams.get('deleted'), now: Date.now() };
};
