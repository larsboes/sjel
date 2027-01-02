import { toNumber } from '#lib/finance-format.js';

/** Months around a past fall, so that the way in and the way out show. */
const BEFORE = 2;
const AFTER = 6;

/** Monthly changes as fractions, such as -0.05. */
type Changes = readonly number[];
/** A stretch of the monthly figures. `to` is the first month after it. */
export type Span = { from: number; to: number };

/** The last months without a gap in any list, in hundredths of a percent. Null when there are none. */
export function known(...lists: (readonly (number | null)[])[]): Span | null {
	const open = lists[0]!.map((_, i) => lists.some((list) => list[i] == null));
	const to = open.lastIndexOf(false) + 1;
	return to ? { from: open.slice(0, to).lastIndexOf(true) + 1, to } : null;
}

/** Hundredths of a percent as fractions. */
export const changes = (returns: readonly (number | null)[], { from, to }: Span): number[] => returns.slice(from, to).map((value) => (value ?? 0) / 10_000);

/** World shares with a share of the theme in percent, set back to this share each month. */
export const blend = (world: Changes, theme: Changes, share: number): number[] =>
	world.map((value, i) => value + (share / 100) * (theme[i]! - value));

/** What 100 € became: one value more than there are months, because the start counts. */
export function levels(returns: Changes): number[] {
	const values = [100];
	for (const value of returns) values.push(values.at(-1)! * (1 + value));
	return values;
}

/** One decimal, and no "-0.0". */
const percent = (value: number) => value.toFixed(1).replace(/^-(0\.0)$/, '$1');

export type Figures = { year: string; swing: string; worst: string };

/** Return a year, yearly swing and deepest fall between month ends, in percent. It must agree with `_path` of finance/themes.py. */
export function figures(returns: Changes): Figures | null {
	if (returns.length < 2) return null;
	let level = 1;
	let high = 1;
	let worst = 0;
	let sum = 0;
	for (const value of returns) {
		level *= 1 + value;
		high = Math.max(high, level);
		worst = Math.min(worst, level / high - 1);
		sum += value;
	}
	const mean = sum / returns.length;
	const spread = returns.reduce((total, value) => total + (value - mean) ** 2, 0) / (returns.length - 1);
	return {
		year: percent((level ** (12 / returns.length) - 1) * 100),
		swing: percent(Math.sqrt(spread * 12) * 100),
		worst: percent(worst * 100)
	};
}

/** A mix made at the high and left alone until the low. Null when the theme did not exist. */
export function inFall(world: string | undefined, theme: string | null | undefined, share: number): string | null {
	const a = toNumber(world);
	const b = toNumber(theme);
	return a === null || b === null ? null : percent(((100 - share) * a + share * b) / 100);
}

/** The end of a month as a time. 0 is the end of the month before `first` ('YYYY-MM'), where the first change starts. */
export function monthEnd(first: string, after: number): number {
	const [year, month] = first.split('-').map(Number);
	return Date.UTC(year!, month! - 1 + after, 0);
}

/** The months of a past fall and some around it, as far as `all` has them. Null when that leaves no month of the fall. */
export function around(first: string, fall: { from: string; to: string }, all: Span): Span | null {
	const month = (day: string) => Number(day.slice(0, 4)) * 12 + Number(day.slice(5, 7));
	const high = month(fall.from) - month(first);
	const low = month(fall.to) - month(first);
	if (low < all.from || high >= all.to) return null;
	return { from: Math.max(all.from, high - BEFORE), to: Math.min(all.to, low + AFTER + 1) };
}
