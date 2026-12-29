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
	const filter = get('filter');
	const drawing = get('view') === 'drawing';
	const sources = { stack: all.stack, stars: all.stars, decisions: all.decisions };
	const found = at ? focus(sources, at) : null;
	return {
		at,
		filter,
		drawing,
		search: text,
		results: search(sources, text, RESULTS),
		overview: overview(sources),
		focus: found,
		/** The address names something that the data no longer has. */
		unknown: Boolean(at) && !found,
		ages: [all.freshness('stack'), all.freshness('stars'), all.freshness('decisions')]
	};
};
