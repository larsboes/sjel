import { formatClock, ZONE } from '#lib/overview-time.js';
import { localTime } from '#lib/trips/time.js';
import { minutes, DAY } from './calendar/week.js';
import type { Shown } from './calendar/selection.js';

export type Entry = { name: string; start: number; end: number | null; detail: string; url: string | null };
/** All positions are in percent of the shown hours. */
export type Bar = Entry & { left: number; width: number; row: number; label: { left: number } | { right: number }; past: boolean };
export type Lane = { name: string; bars: Bar[]; rows: number };

/** Without an end, an entry is drawn this long, and a shorter one too. */
const SHORTEST = 20;
/** A little space between the labels of a row, in pixels. */
const GAP = 10;
/** Wide enough for the semibold text of the labels. */
export const labelWidth = ({ name }: Entry) => 60 + 7.4 * name.length;

/** The hours of a waking day, and more when an entry or the present time needs it. */
export function hours(lanes: Entry[][], date: string, now: number): { first: number; last: number } {
	const all = lanes.flat();
	const present = minutes(now, date) / 60;
	return {
		first: Math.floor(Math.min(7, present, ...all.map(({ start }) => minutes(start, date) / 60))),
		last: Math.ceil(Math.max(22, present, ...all.map(({ start, end }) => Math.min(DAY, end === null ? minutes(start, date) + SHORTEST : minutes(end, date)) / 60)))
	};
}

/**
 * Puts the entries of one lane on a scale of `width` pixels. A label stands in its bar, or after it when it does not fit,
 * or before it at the end of the day. Entries share a row while neither bars nor labels touch.
 */
export function lane(name: string, entries: Entry[], date: string, now: number, { first, last }: { first: number; last: number }, width: number): Lane {
	const span = (last - first) * 60;
	const at = (minute: number) => ((minute - first * 60) / span) * 100;
	const ends: number[] = [];
	const bars = entries
		.toSorted((a, b) => a.start - b.start)
		.map((entry): Bar => {
			const from = Math.min(minutes(entry.start, date), DAY - SHORTEST);
			const until = Math.max(entry.end === null ? 0 : minutes(entry.end, date), from + SHORTEST);
			const [left, right] = [at(from), at(until)];
			const needed = (labelWidth(entry) / width) * 100;
			const inside = right - left >= needed;
			const after = right + needed <= 100;
			const label = inside ? { left } : after ? { left: right } : { right: 100 - left };
			const start = inside || after ? left : left - needed;
			let row = ends.findIndex((end) => end <= start);
			if (row < 0) row = ends.length;
			ends[row] = (inside || !after ? right : right + needed) + (GAP / width) * 100;
			return { ...entry, left, width: right - left, row, label, past: (entry.end ?? entry.start) <= now };
		});
	return { name, bars, rows: Math.max(1, ends.length) };
}

/** What is left of the calendar today, in a sentence. */
export function restOfDay(events: Shown[], now: number): string {
	const left = events.filter(({ allDay, until }) => !allDay && until > now);
	if (!left.length) return 'The rest of the day is free in the calendar.';
	const end = Math.max(...left.map(({ until }) => until));
	const when = localTime(end, ZONE).date === localTime(now, ZONE).date ? formatClock(end) : 'midnight';
	return `${left.length === 1 ? 'One event' : `${left.length} events`} left today, free from ${when}.`;
}
