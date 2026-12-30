import type { BrokerReturns } from '#lib/server/overview/finance.js';
import type { SavedScenario } from '#lib/server/finance/scenarios.js';
import type { ValueDay } from '#lib/server/finance/history.js';

type Point = BrokerReturns['points'][number];
export type Activity = Omit<BrokerReturns['books'][number]['months'][number], 'month'>;

export function timeline(report: BrokerReturns) {
	const series = report.points.at(-1)?.series;
	const snapshots = new Map(report.points.filter((p) => p.series === series).map((p) => [p.day, p]));
	const estimates = new Map(report.estimates?.values.map((p) => [p.day, p]));
	const broker = new Map(report.portfolio.map((p) => [p.day, p.broker]));
	const dates = new Set([...broker.keys(), ...snapshots.keys(), ...estimates.keys()]);
	let previous: number | undefined;
	return [...dates].sort().map((day) => {
		const actual = broker.get(day);
		const snapshot = snapshots.get(day);
		const model = estimates.get(day);
		const estimate = model ? total(model) : null;
		const adjustments = model?.verified_adjustments ?? [];
		const original = estimate !== null && adjustments.length
			? estimate - adjustments.reduce((sum, item) => sum + item.extra, 0) : null;
		const difference = actual !== undefined && estimate !== null ? estimate - actual : null;
		const repeated = actual !== undefined && previous === actual;
		if (actual !== undefined) previous = actual;
		return {
			day, actual, snapshot, estimate, difference, repeated, model, adjustments, original,
			value: actual ?? (snapshot ? total(snapshot) : estimate!),
			source: actual !== undefined ? 'Scalable' : snapshot ? 'Snapshot' : 'Estimate'
		};
	});
}

export const total = (p: Pick<Point, 'cash' | 'securities'>) => p.cash + p.securities;
export const funding = (p: Activity) => p.deposits - p.withdrawals + p.moved_in - p.moved_out;

export function sumActivity(rows: Activity[]) {
	const sum = (key: keyof Activity) => rows.reduce((acc, p) => acc + p[key], 0);
	return {
		deposits: sum('deposits'), withdrawals: sum('withdrawals'), moved_in: sum('moved_in'), moved_out: sum('moved_out'),
		dividends: sum('dividends'), interest: sum('interest'), fees: sum('fees'), taxes: sum('taxes'),
		trades: sum('trades'), other: sum('other')
	};
}

/** Subtract cumulative bookings at the two closes. A new delivery breaks comparability. */
export function period(points: Point[], from: number, to: number) {
	const end = points[to];
	const start = points[from];
	if (!end || from < -1 || from >= to || (from !== -1 && !start)) return null;
	if (start && points.slice(from + 1, to + 1).some((p, i) => !p.continuous || p.series !== start.series || p.day <= points[from + i]!.day)) return null;
	const diff = (key: keyof Activity) => end[key] - (start?.[key] ?? 0);
	const deposits = diff('deposits');
	const withdrawals = diff('withdrawals');
	const overnight = diff('moved_in') - diff('moved_out');
	const net = deposits - withdrawals + overnight;
	const change = total(end) - (start ? total(start) : 0);
	const gain = start ? change - net : end.gain === change - net && !end.unresolved ? end.gain : null;
	return {
		deposits, withdrawals, overnight, net, gain, change, cashChange: end.cash - (start?.cash ?? 0),
		dividends: diff('dividends'), interest: diff('interest'), fees: diff('fees'), taxes: diff('taxes')
	};
}

export function brokerHistory(points: Point[], scope: string | null, rejected: string[] = []): ValueDay[] {
	const valid = points.filter((p) => p.series === points.at(-1)?.series).map((p) => ({
		day: p.day, value_eur: (total(p) / 100).toFixed(2), scope, accounts: '[]', cost_eur: null
	}));
	// Preserve the latest failed reading so a month cannot quietly fall back to an older close.
	const missing = rejected.map((day) => ({ day, value_eur: '', scope, accounts: '[]', cost_eur: null }));
	return [...valid, ...missing];
}

/** A missed cost never left the account. Only the funded portion counts as a planned withdrawal. */
export function plannedFunding(s: Pick<SavedScenario, 'monthly' | 'start' | 'withdrawals' | 'gaps'>, month: number) {
	const deposits = (month - s.start) * Math.round(s.monthly * 100);
	const due = s.withdrawals.reduce((sum, w) => sum + (w.month <= month ? Math.round(w.amount * 100) : 0), 0);
	const missing = s.gaps.reduce((sum, g) => sum + (g.month <= month ? Math.round(g.gap * 100) : 0), 0);
	return deposits - due + missing;
}

export function attribution(s: Pick<SavedScenario, 'broker' | 'initial'>, points: Point[], scope: string | null,
	day: string | undefined, actual: number) {
	if (!s.broker || !scope || s.broker.scope !== scope || !day) return null;
	const value = s.broker.tracked ? total : (p: Point) => p.securities;
	const from = points.findIndex((p) => p.day === s.broker!.day && value(p) === Math.round(s.initial * 100));
	const to = points.findIndex((p) => p.day === day && value(p) === actual);
	return from < 0 ? null : period(points, from, to);
}
