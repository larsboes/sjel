import { getApp } from '#lib/server/app.js';
import { health } from '#lib/server/overview/health.js';
import { jobSource, taskSource, tripSource } from '#lib/server/timeline/sources.js';

/** Every day at once, because these sources are short. So moving in time needs no new answer of this load. */
export const load = () => {
	const { db, snapshots } = getApp();
	const now = Date.now();
	return { now, trips: tripSource(db, now), tasks: taskSource(db, snapshots, now), jobs: jobSource(snapshots, health(), now) };
};
