import { getApp } from '#lib/server/app.js';
import { valueHistory } from '#lib/server/finance/history.js';
import { ideas } from '#lib/server/finance/ideas.js';
import { ownPlan } from '#lib/server/finance/own-plan.js';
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
		ideas: ideas(db),
		own: ownPlan(finance, age),
		finance,
		holdings: finance ? mergeHoldings(finance) : [],
		history: valueHistory(db),
		age
	};
}
