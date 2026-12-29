import { getApp } from '#lib/server/app.js';
import { focus, overview, reviewPackages, search } from '#lib/server/map/map.js';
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
	const version = at.startsWith('package:') ? get('version') : '';
	const found = at ? focus(sources, at, version) : null;
	return {
		at,
		version,
		packages: !found || found.node.kind === 'package' ? reviewPackages(all.stars) : [],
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
