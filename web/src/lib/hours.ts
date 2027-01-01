/**
 * When I work and when I have time. A weekday has its usual parts, and a single date can differ. The pages, the week
 * review and the native apps all take the answer of `hoursOn`, so this is the only place with the rule.
 */
import { weekday } from '#lib/trips/time.js';

/** Minutes after midnight. */
export type Range = [from: number, until: number];
export type Part = 'work' | 'free';
export type DayHours = Record<Part, Range[]>;
type Stored = { id: string; revision: string; fields: Record<string, unknown> };
export type Hours = { id: string; revision: string; weekday: string; date: string } & DayHours;

export const WEEKDAYS = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'] as const;
export const DAY_MINUTES = 24 * 60;
/** A weekday without a record: every hour of a day is free. */
export const USUAL: DayHours = { work: [], free: [[8 * 60, 21 * 60]] };

const two = (n: number) => String(n).padStart(2, '0');
export const clock = (minute: number) => `${two(Math.floor(minute / 60))}:${two(minute % 60)}`;
export const rangeText = ([from, until]: Range) => `${clock(from)}-${clock(until)}`;
export function minuteOf(text: string): number | null {
	const [, hour, minute] = /^([01]\d|2[0-4]):([0-5]\d)$/.exec(text) ?? [];
	const total = Number(hour) * 60 + Number(minute);
	return total <= DAY_MINUTES ? total : null;
}

/** In order, and without an overlap or a gap of nothing. */
export function joined(ranges: Range[]): Range[] {
	const result: Range[] = [];
	for (const [from, until] of ranges.toSorted((a, b) => a[0] - b[0])) {
		if (until <= from) continue;
		const last = result.at(-1);
		if (last && from <= last[1]) last[1] = Math.max(last[1], until);
		else result.push([from, until]);
	}
	return result;
}

/** What stays of `ranges` outside of `cut`. */
export const without = (ranges: Range[], cut: Range[]): Range[] =>
	cut.reduce<Range[]>((left, [from, until]) =>
		left.flatMap(([a, b]): Range[] => [[a, Math.min(b, from)], [Math.max(a, until), b]]).filter(([a, b]) => b > a), ranges);

/** Null when the value is no list of times. */
export function parseRanges(value: unknown): Range[] | null {
	if (!Array.isArray(value) || value.length > 48) return null;
	const ranges: Range[] = [];
	for (const text of value) {
		const [from, until, ...rest] = typeof text === 'string' ? text.trim().split('-').map(minuteOf) : [];
		if (from == null || until == null || rest.length || until <= from) return null;
		ranges.push([from, until]);
	}
	return joined(ranges);
}

export const readHours = (records: Stored[]): Hours[] =>
	records.map(({ id, revision, fields: { weekday, date, work, free } }) => ({
		id,
		revision,
		weekday: String(weekday ?? ''),
		date: String(date ?? ''),
		work: parseRanges(work ?? []) ?? [],
		free: parseRanges(free ?? []) ?? []
	}));

/** The record that counts on a date: its own one, else the one of its weekday. Undefined means `USUAL`. */
export const recordOn = (hours: Hours[], date: string) => hours.find((h) => h.date === date) ?? hours.find((h) => h.weekday === weekday(date).toLowerCase());
/** Work wins where both say something. */
export function hoursOn(hours: Hours[], date: string): DayHours {
	const { work, free } = recordOn(hours, date) ?? USUAL;
	return { work, free: without(free, work) };
}

/** The day after one stroke: the painted part replaces what was there. */
export function painted(day: DayHours, [from, until]: Range, part: Part | null): DayHours {
	const cut: Range[] = [[from, until]];
	const next: DayHours = { work: without(day.work, cut), free: without(day.free, cut) };
	if (part) next[part] = joined([...next[part], [from, until]]);
	return next;
}

export const minutesOf = (ranges: Range[]) => ranges.reduce((sum, [from, until]) => sum + until - from, 0);
export const valuesOf = ({ work, free }: DayHours) => ({ work: work.map(rangeText), free: free.map(rangeText) });
