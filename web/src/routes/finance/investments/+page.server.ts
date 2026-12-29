import { getApp } from '#lib/server/app.js';
import { valueHistory } from '#lib/server/finance/history.js';
import { mergeHoldings } from '#lib/server/overview/finance.js';
import { loadAll } from '#lib/server/overview/views.js';

export function load() {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots);
	const finance = all.finance;
	return {
		finance,
		holdings: finance ? mergeHoldings(finance) : [],
		history: valueHistory(db),
		age: all.freshness('finance')
	};
}
