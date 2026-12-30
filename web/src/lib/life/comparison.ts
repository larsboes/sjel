import type { SavedScenario } from '#lib/server/finance/scenarios.js';
import type { Target } from '#lib/server/finance/planning.js';
import { formatEur, formatMonth } from '#lib/finance-format.js';
import { monthName } from './scenario.js';

type Series = Pick<SavedScenario, 'start' | 'end' | 'balances'>;

/** Sample both frozen series in calendar time, even when they started in different years. */
export function overlap(a: Series, b: Series | undefined) {
	const start = Math.max(a.start, b?.start ?? a.start);
	const end = Math.min(a.end, b?.end ?? a.end);
	if (end < start) return null;
	const slice = (s: Series) => s.balances.slice(start - s.start, end - s.start + 1);
	const first = slice(a);
	const second = b ? slice(b) : [];
	return { start, end, first, second, peak: Math.max(1, ...first, ...second) };
}

type Cost = SavedScenario['withdrawals'][number];

/** Life IDs survive renames. A policy position can be reassigned to another goal. */
export function sameGoal(cost: Cost, target: Target) {
	return target.id === cost.id && target.source === cost.source && (cost.source === 'life' ||
		(target.name === cost.name && target.due === cost.due && target.amount === cost.amount));
}

/** Describe the inputs, without attributing a balance change to any one of them. */
export function differences(a: SavedScenario, b: SavedScenario) {
	const lines: string[] = [];
	const change = (label: string, before: string, after: string) => {
		if (before !== after) lines.push(label + ' · ' + before + ' → ' + after);
	};
	const month = (m: number) => formatMonth(monthName(m));
	const period = (s: SavedScenario) => month(s.start) + ' – ' + month(s.end);
	const starting = (s: SavedScenario) => formatEur(s.initial) + (s.broker ? ' on ' + s.broker.day : ' manual');
	change('Period', period(b), period(a));
	change('Starting amount', starting(b), starting(a));
	change('Monthly contribution', formatEur(b.monthly), formatEur(a.monthly));
	change('Annual return', b.annual + '%', a.annual + '%');
	const stress = (s: SavedScenario) => s.stress ? s.stress.fall + '% fall to ' + formatEur(s.stress.after) : 'None';
	change('Stress test', stress(b), stress(a));
	const describe = (cost: Cost) => formatEur(cost.amount) + ' in ' + month(cost.month);
	const previous = new Map(b.withdrawals.map((cost) => [cost.id, cost]));
	for (const cost of a.withdrawals) {
		const was = previous.get(cost.id);
		if (was && sameGoal(cost, was)) {
			previous.delete(cost.id);
			change('Goal name', was.name, cost.name);
			change(cost.name, describe(was), describe(cost));
		} else lines.push('Only in A · ' + cost.name + ' · ' + describe(cost));
	}
	for (const cost of previous.values()) lines.push('Only in B · ' + cost.name + ' · ' + describe(cost));
	return lines;
}
