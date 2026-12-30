import type { Database } from 'bun:sqlite';
import { toNumber } from '#lib/finance-format.js';
import { ZONE } from '#lib/overview-time.js';
import { localTime } from '#lib/trips/time.js';
import { goalsOf } from '../life/views.js';
import { hashOf } from '../records/import.js';
import type { FinanceSnapshot } from '../overview/finance.js';
import type { Freshness } from '../overview/views.js';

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
	const accounts = worth?.accounts.filter((a) => a.kind === 'securities') ?? [];
	const problem = !day || !broker?.accounts.length || value === null || value < 0 ? 'No dated securities total.'
		: age.state !== 'ok' || day > today || accounts.some((a) => a.stale || a.as_of !== day) ? 'Portfolio dates differ or are out of date.'
		: broker.missing.length || accounts.some((a) => a.value_eur === null) ? 'The portfolio is incomplete.'
		: '';
	const crashes = (!problem && risk?.complete && toNumber(risk.securities_eur) === value ? risk.crashes : []).flatMap((c) => {
		const after = toNumber(c.securities_after_eur);
		return after !== null && after >= 0 ? [{ fall: c.fall_pct, after }] : [];
	});
	const inputs = {
		today, targets, problem, day, value, crashes, riskDay: risk?.as_of,
		scope: !problem && broker ? hashOf(broker.accounts.toSorted()) : null,
		monthly: policy?.ready && age.state === 'ok' && policy.decided && policy.decided.review_by >= today ? toNumber(policy.decided.monthly_eur) : null
	};
	return { ...inputs, revision: hashOf(inputs) };
}

export type Planning = ReturnType<typeof planning>;
