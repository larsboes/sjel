import { getApp } from '#lib/server/app.js';
import { valueHistory } from '#lib/server/finance/history.js';
import { planning } from '#lib/server/finance/planning.js';
import { scenarios } from '#lib/server/finance/scenarios.js';
import { mergeHoldings } from '#lib/server/overview/finance.js';
import { loadAll } from '#lib/server/overview/views.js';

export function load() {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots);
	const finance = all.finance;
	const age = all.freshness('finance');
	return {
		planning: planning(db, finance, age),
		saved: scenarios(db),
		finance,
		holdings: finance ? mergeHoldings(finance) : [],
		history: valueHistory(db),
		age
	};
}
