import { getApp } from '#lib/server/app.js';
import { focus, overview, search } from '#lib/server/map/map.js';
import { listQuery } from '#lib/ui/query.js';
import { loadAll } from '#lib/server/overview/views.js';
import type { PageServerLoad } from './$types.js';

const RESULTS = 8;

export const load: PageServerLoad = ({ url }) => {
	const all = loadAll(getApp().snapshots);
	const { search: text, get } = listQuery(url);
	const at = get('at');
	const found = at ? focus(all, at) : null;
	return {
		at,
		search: text,
		results: search(all, text, RESULTS),
		overview: overview(all),
		focus: found,
		/** The address names something that the data no longer has. */
		unknown: Boolean(at) && !found,
		ages: [all.freshness('stack'), all.freshness('stars')]
	};
};
