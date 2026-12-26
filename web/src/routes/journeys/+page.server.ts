import { getApp } from '#lib/server/app.js';
import { listTrips } from '#lib/server/trips/service.js';
import { trains } from '#lib/server/journeys/rail.js';

export async function load() {
	const trips = listTrips(getApp().db)
		.filter((t) => t.home === 'app' && !t.newer && !t.ideasHidden && t.status !== 'cancelled' && t.status !== 'done')
		.map(({ id, title }) => ({ id, title }));
	// Only this page says that the search is missing, so only here a reader waits to be sure of it.
	return { available: trains.known() || (await trains.check()), trips };
}
