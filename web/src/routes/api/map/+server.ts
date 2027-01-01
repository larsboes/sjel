import { getApp } from '#lib/server/app.js';
import { jsonWithETag } from '#lib/server/body.js';
import { loadAll } from '#lib/server/overview/views.js';
import { mapCopy } from './map.js';

export const GET = ({ request }: { request: Request }) => {
	const data = mapCopy(loadAll(getApp().snapshots, [], ['stack', 'stars']), Date.now());
	return jsonWithETag(request, data, { ...data, saved_at: 0 });
};
