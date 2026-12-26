import { getApp } from '#lib/server/app.js';
import { loadAll, projectRows } from '#lib/server/overview/views.js';

/** Every project. The page filters them, so this never reads the address. */
export function load() {
	const all = loadAll(getApp().snapshots);
	return {
		projects: projectRows(all),
		data: [all.freshness('stack'), all.freshness('stars'), all.freshness('decisions')]
	};
}
