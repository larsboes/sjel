import type { Planning, Target } from '#lib/server/finance/planning.js';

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
	const date = new Date(due);
	if (!Number.isFinite(date.getTime()) || date.toISOString().slice(0, 10) !== due) return null;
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

export function wholeCents(euros: number) {
	const cents = Math.round(euros * 100);
	return Number.isSafeInteger(cents) && cents / 100 === euros;
}

export type Choices = {
	tracked?: boolean;
	cash: number | null;
	monthly: number;
	annual: number;
	until: number;
	shock: string;
	selected: string[];
	later: string[];
};

/** Rebuild the same comparison on save. Only the server supplies broker values, stress tests and goals. */
export function evaluate(plan: Planning, input: Choices) {
	const { cash, monthly, annual, until, shock, selected, later } = input;
	const start = monthIndex(plan.today);
	const year = Math.floor(start / 12);
	if (input.tracked && (cash !== null || shock || !plan.tracked)) return null;
	const initial = input.tracked ? plan.tracked!.value : cash ?? (plan.problem ? null : plan.value);
	if ((cash !== null && !wholeCents(cash)) || !wholeCents(monthly)) return null;
	const fall = cash === null && shock ? plan.crashes.find((c) => c.fall === shock) : null;
	if (initial === null || (shock && !fall) || until <= year || until > year + 99 || !Number.isInteger(until)) return null;
	const targets = new Map(plan.targets.map((t) => [t.id, t]));
	const ids = new Set(selected);
	if (ids.size !== selected.length || later.some((id) => !ids.has(id))) return null;
	const delayed = new Set(later);
	const withdrawals = [];
	for (const id of ids) {
		const target = targets.get(id);
		if (!target || target.amount === null) return null;
		const month = deadline(target, plan.today, delayed.has(id));
		if (month === null) return null;
		withdrawals.push({ id, name: target.name, source: target.source, due: target.due, amount: target.amount, month, delayed: delayed.has(id) });
	}
	const assumptions = { start, end: until * 12 + 11, initial, monthly, annual, withdrawals };
	const scenario = project(assumptions);
	const flat = annual === 0 ? scenario : project({ ...assumptions, annual: 0 });
	const stress = fall ? project({ ...assumptions, initial: fall.after }) : null;
	if (!scenario || !flat || (fall && !stress)) return null;
	return { scenario, flat, stress, annual, assumptions, fall };
}
