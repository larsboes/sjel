/** When a repeating task comes again. Days are texts such as `2027-01-31`, so no time zone changes them. */
import { ZONE } from '#lib/overview-time.js';
import { addDays, dayInYear, daysBetween, isDate, localTime } from '#lib/trips/time.js';

export const EVERY = { daily: 'Every day', weekly: 'Every week', monthly: 'Every month', yearly: 'Every year' } as const;
export type Every = keyof typeof EVERY;
export const isEvery = (value: unknown): value is Every => typeof value === 'string' && Object.hasOwn(EVERY, value);
const DAYS: Partial<Record<Every, number>> = { daily: 1, weekly: 7 };

const pad = (n: number, length = 2) => String(n).padStart(length, '0');
const lastOf = (year: number, month: number) => new Date(Date.UTC(year, month, 0)).getUTCDate();
const parts = (day: string) => day.split('-').map(Number) as [number, number, number];

/**
 * The first day of the series after `day` and after `today`, so a missed week does not pile up. A month without the
 * 31st takes its last day. `wanted` then keeps the 31st for the month after it. Undefined after the year 9999.
 */
export function nextDay(day: string, every: Every, today: string, wanted?: number): { day: string; wanted?: number } | undefined {
	const after = day > today ? day : today;
	const step = DAYS[every];
	if (step) {
		const next = addDays(day, step * (Math.floor(daysBetween(day, after) / step) + 1));
		return isDate(next) ? { day: next } : undefined;
	}
	const [year, month, date] = parts(day);
	// A kept day counts only while the task still stands on the shortened one.
	const on = wanted && wanted > date && date === lastOf(year, month) ? wanted : date;
	const jump = every === 'yearly' ? 12 : 1;
	const [toYear, toMonth] = parts(after);
	const passed = Math.floor(((toYear - year) * 12 + toMonth - month) / jump);
	for (const n of [passed, passed + 1, passed + 2]) {
		const at = month - 1 + n * jump;
		const [y, m] = [year + Math.floor(at / 12), (at % 12) + 1];
		const d = Math.min(on, lastOf(y, m));
		const next = `${pad(y, 4)}-${pad(m)}-${pad(d)}`;
		if (next > after) return isDate(next) ? { day: next, ...(d < on ? { wanted: on } : {}) } : undefined;
	}
	return undefined;
}

/** The steps of a note, all open again. */
export const openSteps = (text: string) => text.replace(/^((?:\s*>)*\s*(?:[-*+]|\d+[.)])\s+)\[[xX]\]/gm, '$1[ ]');

/** What a message adds after a repeating task is done, such as ` Next: 9 Jan.` */
export const nextText = (next: { due: string }[] = [], today = localTime(Date.now(), ZONE).date) =>
	next.length === 1 ? ` Next: ${dayInYear(next[0]!.due, today)}.` : next.length ? ` ${next.length} of them come again.` : '';
