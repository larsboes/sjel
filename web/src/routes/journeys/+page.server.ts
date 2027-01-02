import { getApp } from '#lib/server/app.js';
import { listTrips } from '#lib/server/trips/service.js';
import { trains } from '#lib/server/journeys/rail.js';
import { ZONE } from '#lib/overview-time.js';
import { formatRange, localTime } from '#lib/trips/time.js';

export async function load() {
	const today = localTime(Date.now(), ZONE).date;
	/** The running and the next trip first. One without a date can still get one. */
	const trips = listTrips(getApp().db)
		.filter((t) => t.home === 'app' && !t.newer && !t.ideasHidden && t.status !== 'cancelled' && t.status !== 'done' && !((t.end ?? t.start ?? today) < today))
		.sort((a, b) => (a.start ?? '9999').localeCompare(b.start ?? '9999'))
		.map(({ id, title, start, end }) => ({ id, title, when: formatRange(start, end) }));
	// Only this page says that the search is missing, so only here a reader waits to be sure of it.
	return { available: trains.known() || (await trains.check()), trips };
}
