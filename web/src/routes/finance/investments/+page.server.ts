import { getApp } from '#lib/server/app.js';
import { mergeHoldings } from '#lib/server/overview/finance.js';
import { loadAll } from '#lib/server/overview/views.js';

export function load() {
	const { snapshots } = getApp();
	const all = loadAll(snapshots);
	const finance = all.finance;
	return {
		finance,
		holdings: finance ? mergeHoldings(finance) : [],
		age: all.freshness('finance')
	};
}
