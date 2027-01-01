import { getApp } from '#lib/server/app.js';
import { jsonWithETag } from '#lib/server/body.js';
import { projections } from '#lib/server/cache.js';
import { loadAll } from '#lib/server/overview/views.js';
import { mapCopy } from './map.js';

export const GET = ({ request }: { request: Request }) => {
	const { db, snapshots } = getApp();
	const data = projections.get('api/map', db, snapshots, ['stack', 'stars'], '', () =>
		mapCopy(loadAll(snapshots, [], ['stack', 'stars']), Date.now())
	);
	return jsonWithETag(request, data, { ...data, saved_at: 0 });
};
