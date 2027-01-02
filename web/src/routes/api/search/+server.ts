import { ZONE } from '#lib/overview-time.js';
import { getApp } from '#lib/server/app.js';
import { jsonWithETag } from '#lib/server/body.js';
import { projections } from '#lib/server/cache.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll } from '#lib/server/overview/views.js';
import { searchIndex } from '#lib/server/search.js';
import { localTime } from '#lib/trips/time.js';

const NEEDS = ['stack', 'stars', 'decisions', 'notes', 'tasks'] as const;

export function GET({ request }: { request: Request }) {
	const { db, snapshots } = getApp();
	const now = Date.now();
	const day = localTime(now, ZONE).date;
	// The browser reads only `entries`. The phone keeps the answer, so it needs the format and the age.
	const data = projections.get('api/search', db, snapshots, NEEDS, day, () => ({
		schema: 1,
		saved_at: now,
		entries: searchIndex(db, loadAll(snapshots, recordTasks(db), NEEDS))
	}));
	return jsonWithETag(request, data, { ...data, saved_at: 0 });
}
