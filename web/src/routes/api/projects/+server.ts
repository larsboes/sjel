import { ZONE } from '#lib/overview-time.js';
import { getApp } from '#lib/server/app.js';
import { jsonWithETag } from '#lib/server/body.js';
import { projections } from '#lib/server/cache.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll } from '#lib/server/overview/views.js';
import { localTime } from '#lib/trips/time.js';
import { projectsCopy } from './projects.js';

export const GET = ({ url, request }: { url: URL; request: Request }) => {
	const { db, snapshots } = getApp();
	const now = Date.now();
	const day = localTime(now, ZONE).date;
	const data = projections.get('api/projects', db, snapshots, ['stack', 'stars', 'decisions', 'tasks'], `${url.origin}|${day}`, () =>
		projectsCopy(loadAll(snapshots, recordTasks(db, url.origin), ['stack', 'stars', 'decisions', 'tasks']), now)
	);
	return jsonWithETag(request, data, { ...data, saved_at: 0 });
};
