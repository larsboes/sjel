import { getApp } from '#lib/server/app.js';
import { loadAll, technologyRows } from '#lib/server/overview/views.js';

/** Every technology. The page filters them, so this never reads the address. */
export function load() {
	const all = loadAll(getApp().snapshots);
	return { technologies: all.stack && technologyRows(all.stack), age: all.freshness('stack') };
}
