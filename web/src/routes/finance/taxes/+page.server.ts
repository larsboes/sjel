import { getApp } from '#lib/server/app.js';
import { loadAll } from '#lib/server/overview/views.js';

export function load() {
	const { snapshots } = getApp();
	const all = loadAll(snapshots);
	return {
		finance: all.finance,
		age: all.freshness('finance')
	};
}
