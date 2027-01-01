import { ZONE } from '#lib/overview-time.js';
import { getApp } from '#lib/server/app.js';
import { jsonWithETag } from '#lib/server/body.js';
import { projections } from '#lib/server/cache.js';
import { loadAll } from '#lib/server/overview/views.js';
import { searchIndex } from '#lib/server/search.js';
import { localTime } from '#lib/trips/time.js';

export function GET({ request }: { request: Request }) {
	const { db, snapshots } = getApp();
	const now = Date.now();
	const day = localTime(now, ZONE).date;
	// The browser reads only `entries`. The phone keeps the answer, so it needs the format and the age.
	const data = projections.get('api/search', db, snapshots, ['stack', 'stars', 'decisions', 'notes'], day, () => ({
		schema: 1,
		saved_at: now,
		entries: searchIndex(db, loadAll(snapshots, [], ['stack', 'stars', 'decisions', 'notes']))
	}));
	return jsonWithETag(request, data, { ...data, saved_at: 0 });
}
