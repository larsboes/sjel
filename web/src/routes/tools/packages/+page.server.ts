import { getApp } from '#lib/server/app.js';
import { listQuery } from '#lib/ui/query.js';
import { brewUpdates, loadAll, packages, placePages } from '#lib/server/overview/views.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ url }) => {
	const all = loadAll(getApp().snapshots);
	const { search, get, limit } = listQuery(url);
	const filters = { state: get('state'), kind: get('kind'), project: get('project') };
	return {
		search,
		filters,
		list: all.stars && packages(all.stars, search, filters, limit, brewUpdates(all.machine)),
		pages: placePages(all),
		age: all.freshness('stars')
	};
};
