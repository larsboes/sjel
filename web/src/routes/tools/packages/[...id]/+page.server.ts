import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { loadAll, packageDetail, placePages } from '#lib/server/overview/views.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const all = loadAll(getApp().snapshots);
	const found = packageDetail(all, params.id);
	if (!found) error(404, `The inventory has no package "${params.id}".`);
	return {
		package: found,
		pages: placePages(all),
		age: all.freshness('stars'),
		scan: all.freshness('decisions'),
		mac: all.freshness('machine')
	};
};
