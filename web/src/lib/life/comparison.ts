import type { SavedScenario } from '#lib/server/finance/scenarios.js';
import type { Target } from '#lib/server/finance/planning.js';
import type { ValueDay } from '#lib/server/finance/history.js';
import { formatEur, formatMonth, toNumber } from '#lib/finance-format.js';
import { monthIndex, monthName } from './scenario.js';

/** Match by calendar month. Refuse to substitute an earlier reading for an incomplete latest one. */
export function observed(plan: Series & { today: string }, history: ValueDay[], scope: string, today: string) {
	const byMonth = new Map<number, ValueDay>();
	for (const point of history) {
		if (point.day <= plan.today || point.day > today) continue;
		const month = monthIndex(point.day);
		if (month < plan.start || month > plan.end || !Number.isInteger(month)) continue;
		if ((byMonth.get(month)?.day ?? '') < point.day) byMonth.set(month, point);
	}
	const end = Math.min(monthIndex(today), plan.end);
	return Array.from({ length: Math.max(0, end - plan.start + 1) }, (_, index) => {
		const month = plan.start + index;
		const point = byMonth.get(month);
		const value = toNumber(point?.value_eur);
		const issue = !point ? 'No later reading' : !point.scope ? 'Coverage unknown'
			: point.scope !== scope ? 'Different accounts' : value === null ? 'Missing value' : '';
		const actual = issue || value === null ? null : Math.round(value * 100);
		const expected = plan.balances[index]!;
		return { month, day: point?.day, issue, actual, expected, difference: actual === null ? null : actual - expected };
	});
}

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

/** Each scenario once, in its last version, the last saved one first. Nothing deletes a scenario, so an older list only lacks some. */
export function newest<S extends Pick<SavedScenario, 'id' | 'revision' | 'savedAt'>>(...lists: S[][]): S[] {
	const byId = new Map<string, S>();
	for (const one of lists.flat()) if (one.revision >= (byId.get(one.id)?.revision ?? 0)) byId.set(one.id, one);
	return [...byId.values()].toSorted((a, b) => b.savedAt.localeCompare(a.savedAt));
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
