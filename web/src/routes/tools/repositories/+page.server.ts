import { getApp } from '#lib/server/app.js';
import { listQuery } from '#lib/ui/query.js';
import { loadAll, placePages, repositories } from '#lib/server/overview/views.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ url }) => {
	const all = loadAll(getApp().snapshots);
	const { search, get, limit } = listQuery(url);
	const filter = get('filter');
	return {
		search,
		filter,
		list: all.stars && repositories(all.stars, search, filter, limit),
		pages: placePages(all),
		age: all.freshness('stars')
	};
};
