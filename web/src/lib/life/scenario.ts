import type { Target } from '#lib/server/finance/planning.js';

export function monthIndex(day: string): number {
	return Number(day.slice(0, 4)) * 12 + Number(day.slice(5, 7)) - 1;
}

export function monthName(month: number): string {
	return Math.floor(month / 12) + '-' + String(month % 12 + 1).padStart(2, '0');
}

/** A policy deadline needs the money before its month begins. Life has only a year and uses its end. */
export function deadline(target: Target, today: string, delayed = false) {
	const { amount, due } = target;
	if (amount === null || amount <= 0 || !due || due < today || !/^\d{4}-\d\d-\d\d$/.test(due)) return null;
	return Math.max(monthIndex(today), monthIndex(due) + (delayed ? 12 : 0) - (target.source === 'life' ? 0 : 1));
}

export type Scenario = {
	start: number;
	end: number;
	initial: number;
	monthly: number;
	annual: number;
	withdrawals: { month: number; amount: number }[];
};

/** Constant effective annual return. The first contribution comes at the end of next month.
 * A shortfall stays on its deadline. Never count future contributions against an earlier gap. */
export function project({ start, end, initial, monthly, annual, withdrawals }: Scenario) {
	if (!Number.isInteger(start) || !Number.isInteger(end) || end < start || end - start > 1200
		|| ![initial, monthly, annual].every(Number.isFinite) || initial < 0 || monthly < 0 || annual <= -100) return null;
	const due = new Map<number, number>();
	for (const { month, amount } of withdrawals) {
		if (!Number.isInteger(month) || month < start || month > end || !Number.isFinite(amount) || amount <= 0) return null;
		due.set(month, (due.get(month) ?? 0) + Math.round(amount * 100));
	}
	const growth = (1 + annual / 100) ** (1 / 12);
	let cents = Math.round(initial * 100);
	let totalGap = 0;
	const points = [];
	for (let month = start; month <= end; month++) {
		if (month > start) cents = cents * growth + Math.round(monthly * 100);
		if (!Number.isSafeInteger(Math.round(cents))) return null;
		const needed = due.get(month) ?? 0;
		const gap = Math.max(0, needed - Math.round(cents));
		totalGap += gap;
		cents = Math.max(0, cents - needed);
		points.push({ month, balance: Math.round(cents) / 100, needed: needed / 100, gap: gap / 100 });
	}
	return { points, gap: totalGap / 100, last: points.at(-1)!.balance, firstGap: points.find((p) => p.gap > 0) };
}

export type Projection = NonNullable<ReturnType<typeof project>>;
