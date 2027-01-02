import { getApp } from '#lib/server/app.js';
import { valueHistory } from '#lib/server/finance/history.js';
import { loadAll } from '#lib/server/overview/views.js';

export function load() {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots);
	return {
		broker: all.finance?.broker_returns ?? null,
		missing: all.finance?.net_worth?.securities?.missing ?? [],
		history: valueHistory(db),
		age: all.freshness('finance')
	};
}
