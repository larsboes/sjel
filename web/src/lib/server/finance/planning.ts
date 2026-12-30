import type { Database } from 'bun:sqlite';
import { toNumber } from '#lib/finance-format.js';
import { ZONE } from '#lib/overview-time.js';
import { localTime } from '#lib/trips/time.js';
import { goalsOf } from '../life/views.js';
import { hashOf } from '../records/import.js';
import type { FinanceSnapshot } from '../overview/finance.js';
import type { Freshness } from '../overview/views.js';
import { total } from '#lib/life/returns.js';
import { verifiedScope } from './history.js';

export type Target = {
	source: 'life' | 'policy';
	id: string;
	name: string;
	amount: number | null;
	due: string | null;
	href?: string;
	picture?: string;
};

/** Read-only projections of two separate decisions. Never equate a policy goal and a Life goal by name. */
export function planning(db: Database, finance: FinanceSnapshot | null, age: Freshness, now = Date.now()) {
	const today = localTime(now, ZONE).date;
	const targets: Target[] = goalsOf(db).flatMap(({ id, name, picture, target, by }) => target === null ? [] : [{
		source: 'life' as const, id, name, picture, amount: target, due: by ? by + '-12-31' : null, href: '/life/goals/' + encodeURIComponent(id)
	}]);
	const policy = finance?.policy;
	if (policy?.decided) {
		for (const [i, goal] of policy.decided.goals.entries()) {
			targets.push({ source: 'policy', id: 'policy:' + i, name: goal.name, amount: toNumber(goal.amount_eur), due: goal.needed_by });
		}
	}
	const risk = finance?.risk;
	const worth = finance?.net_worth;
	const broker = worth?.securities;
	const value = toNumber(broker?.value_eur);
	const day = broker?.as_of;
	const scope = verifiedScope(worth ?? null);
	const problem = !day || !broker?.accounts.length || value === null || value < 0 ? 'No dated securities total.'
		: age.state !== 'ok' || day > today ? 'Portfolio dates differ or are out of date.'
		: !scope ? 'The portfolio is incomplete or its account dates differ.'
		: '';
	const crashes = (!problem && risk?.complete && toNumber(risk.securities_eur) === value ? risk.crashes : []).flatMap((c) => {
		const after = toNumber(c.securities_after_eur);
		return after !== null && after >= 0 ? [{ fall: c.fall_pct, after }] : [];
	});
	const report = finance?.broker_returns;
	const latest = report?.points.at(-1);
	const account = worth?.accounts.find((a) => a.id === report?.account && a.kind === 'securities');
	const brokerScope = report?.account && latest ? hashOf({ brokerWithCash: report.account, series: latest.series }) : null;
	const securitiesScope = report?.account ? hashOf([report.account]) : null;
	const tracked = report?.ready && age.state === 'ok' && brokerScope && latest && latest.day <= today
		&& account && !account.stale && account.as_of === latest.day && total(latest) >= 0
		&& Math.round((toNumber(account.value_eur) ?? -1) * 100) === latest.securities
		? { day: latest.day, scope: brokerScope, value: total(latest) / 100 } : null;
	const inputs = {
		brokerScope, securitiesScope, tracked,
		today, targets, problem, day, value, crashes, riskDay: risk?.as_of,
		scope: !problem ? scope : null,
		monthly: policy?.ready && age.state === 'ok' && policy.decided && policy.decided.review_by >= today ? toNumber(policy.decided.monthly_eur) : null
	};
	return { ...inputs, revision: hashOf(inputs) };
}

export type Planning = ReturnType<typeof planning>;
