import { getApp } from '#lib/server/app.js';
import { loadAll, security } from '#lib/server/overview/views.js';

export function load() {
	const all = loadAll(getApp().snapshots);
	return {
		headline: all.decisions?.headline ?? '',
		security: all.decisions && security(all.decisions),
		age: all.freshness('decisions')
	};
}
