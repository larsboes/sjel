/**
 * What the timeline of the calendar shows, and where. A place in time is a number of days since 1970 on the clock of
 * Berlin, so 0.5 is noon. Each day is equally wide, also the two of 23 and 25 hours.
 */
import { ZONE } from '#lib/overview-time.js';
import { addDays, daysBetween, formatRange, localTime, shortDay } from '#lib/trips/time.js';

const EPOCH = '1970-01-01';
const MINUTES = 24 * 60;

export type Item = {
	/** Unique in its lane. */
	key: string;
	title: string;
	from: number;
	/** The end is not part of it. It equals `from` when only one time is known. */
	until: number;
	/** False for something that belongs to whole days. */
	timed: boolean;
	/** One more fact, such as the project or the calendar. */
	detail: string;
	href: string;
	/** `open` is not decided yet. The others need the owner. */
	state?: 'open' | 'late' | 'missed' | 'failed';
	/** The row of its lane that it always stands in. */
	row?: string;
	/** Part of another item, for the zooms that show single days. */
	part?: boolean;
};
/** What one source knows. With `known: false` it has no items because nobody knows them. */
export type Source = { items: Item[]; known: boolean; /** What is missing or old. */ note: string };

export const dayNumber = (date: string) => daysBetween(EPOCH, date);
export const dateOf = (day: number) => addDays(EPOCH, Math.floor(day));
export function point(time: number): number {
	const { date, time: clock } = localTime(time, ZONE);
	const [hour, minute] = clock.split(':').map(Number);
	return dayNumber(date) + (hour! * 60 + minute!) / MINUTES;
}
/** An hour comes twice when summer time ends. So an end can be before its start on the clock. */
export const between = (start: number, end: number) => {
	const from = point(start);
	return { from, until: Math.max(from, point(end)) };
};
/** 1970-01-01 was a Thursday. */
export const mondayOf = (day: number) => Math.floor(day) - ((Math.floor(day) + 3) % 7);

const clockOf = (at: number) => {
	const minutes = Math.round((at - Math.floor(at)) * MINUTES);
	return `${String(Math.floor(minutes / 60)).padStart(2, '0')}:${String(minutes % 60).padStart(2, '0')}`;
};
/** The end of an item on a day, where midnight is the end of the day before. */
const endOf = (day: number, until: number) => (until === day + 1 ? '24:00' : clockOf(until));

/** `Tue 6 Jan, 14:15 – 14:45`, or the days of something without a time. */
export function whenOf({ from, until, timed }: Pick<Item, 'from' | 'until' | 'timed'>): string {
	const day = Math.floor(from);
	if (!timed) return until - day > 1 ? formatRange(dateOf(day), dateOf(until - 1)) : shortDay(dateOf(day));
	const start = `${shortDay(dateOf(day))}, ${clockOf(from)}`;
	if (until === from) return start;
	return until <= day + 1 ? `${start} – ${endOf(day, until)}` : `${start} – ${shortDay(dateOf(until))}, ${clockOf(until)}`;
}
/** The time of an item in the list of one day. Empty when it has none on that day. */
export function timeOn(day: number, { from, until, timed }: Item): string {
	if (!timed) return '';
	const [starts, ends] = [from >= day, until <= day + 1];
	if (starts && ends) return from === until ? clockOf(from) : `${clockOf(from)} – ${endOf(day, until)}`;
	return starts ? `${clockOf(from)} →` : ends ? `Until ${endOf(day, until)}` : 'All day';
}

// --- Zoom ------------------------------------------------------------------------------------------

export const ZOOMS = [
	{ days: 3, label: '3 days' },
	{ days: 14, label: '2 weeks' },
	{ days: 42, label: '6 weeks' },
	{ days: 91, label: 'Quarter' }
];
export const USUAL = 14;
/** Up to this many days, each day has room for its own hours or names. */
export const NEAR = 14;
/** The days before today that the timeline starts with, so that what just happened stays in sight. */
export const leadOf = (days: number) => Math.floor(days / 7);
/** Another zoom keeps today at its place on the screen. Without today in sight, it keeps the first day. */
export function zoomStart(first: number, days: number, next: number, today: number): number {
	const offset = today - first;
	return offset >= 0 && offset < days ? today - Math.floor((offset / days) * next) : first;
}

// --- Places on the scale ---------------------------------------------------------------------------

export type Mark = {
	item: Item;
	/** In pixels from the first day. */
	left: number;
	/** The part that shows the time. */
	bar: number;
	/** The bar with its text. No other mark of the track is in here. */
	width: number;
	/** Where the text starts, from `left`. Null when there is no room for it. */
	text: number | null;
	track: number;
};
export type Placed = { marks: Mark[]; tracks: number; /** The height of a track. */ height: number; rows: { name: string; track: number }[] };
/** `bar` shows how long, `ring` is a day with a name, `dot` is one moment in a named row. */
export type Shape = 'bar' | 'ring' | 'dot';
export type Scale = { first: number; last: number; /** The width of a day. */ day: number; /** Items stand at their time, not at their day. */ exact: boolean };

/** Up to this many tracks, each text can be as long as it needs. A fuller lane cuts the texts at the end of their day. */
const ROOMY = 8;
const GAP = 2;
const SHORTEST = 6;
const RING = 14;
const DOT = 24;
const LONGEST_TEXT = 200;
/** A shorter piece of a name says nothing. */
const SHORTEST_TEXT = 56;
const textWidth = (title: string) => Math.min(LONGEST_TEXT, 14 + title.length * 7);

function markOf(item: Item, shape: Shape, { first, last, day, exact }: Scale, roomy: boolean): Omit<Mark, 'track'> {
	const from = exact ? item.from : Math.floor(item.from);
	const until = exact ? item.until : Math.max(Math.ceil(item.until), from + 1);
	const left = (Math.max(from, first) - first) * day;
	const cell = Math.max(SHORTEST, (Math.min(until, last) - first) * day - left - GAP);
	if (shape === 'dot') {
		const width = Math.min(DOT, exact ? DOT : cell);
		const middle = exact && item.timed ? left : left + cell / 2;
		return { item, left: middle - width / 2, bar: width, width, text: null };
	}
	const bar = shape === 'ring' ? (roomy ? RING : Math.min(RING, cell)) : cell;
	const text = shape === 'ring' ? bar + 5 : bar >= 24 ? 7 : bar + 4;
	if (roomy) return { item, left, bar, width: Math.max(cell, text + textWidth(item.title)), text };
	return { item, left, bar, width: cell, text: cell >= SHORTEST_TEXT ? text : null };
}

/** Puts each mark into the first track with room. So marks and texts never cover each other. */
function pack(marks: Omit<Mark, 'track'>[]): { marks: Mark[]; tracks: number } {
	const ends: number[] = [];
	const placed = marks.map((mark) => {
		let track = ends.findIndex((end) => end <= mark.left + 0.01);
		if (track < 0) track = ends.length;
		ends[track] = mark.left + mark.width + GAP;
		return { ...mark, track };
	});
	return { marks: placed, tracks: ends.length };
}

export function layLane(items: Item[], shape: Shape, scale: Scale, rows: string[] = []): Placed {
	const { first, last, exact } = scale;
	const start = ({ from }: Item) => Math.max(first, exact ? from : Math.floor(from));
	const shown = items
		.filter(({ from, until }) => from < last && (until > first || from >= first))
		// Longer ones first, so a trip stands above its parts.
		.sort((a, b) => start(a) - start(b) || Number(a.timed) - Number(b.timed) || (a.timed ? a.from - b.from : 0) || b.until - a.until || a.title.localeCompare(b.title));
	const place = (some: Item[], roomy: boolean) => pack(some.map((item) => markOf(item, shape, scale, roomy)));
	if (rows.length) {
		let track = 0;
		const placed = rows.map((name) => {
			const { marks, tracks } = place(shown.filter(({ row }) => row === name), false);
			const begin = track;
			track += Math.max(1, tracks);
			return { name, track: begin, marks: marks.map((mark) => ({ ...mark, track: mark.track + begin })) };
		});
		return { marks: placed.flatMap(({ marks }) => marks), tracks: track, height: 22, rows: placed.map(({ name, track }) => ({ name, track })) };
	}
	const roomy = place(shown, true);
	if (exact || roomy.tracks <= ROOMY) return { ...roomy, height: 28, rows: [] };
	const tight = place(shown, false);
	return { ...tight, height: tight.marks.some(({ text }) => text !== null) ? 26 : 18, rows: [] };
}

// --- The same as a list ----------------------------------------------------------------------------

export type Entry = Item & { kind: string };
export type Group =
	| { day: number; items: Entry[] }
	/** Days without an entry of their own. `under` names what goes on over them. `known` is false when a source is missing. */
	| { day: number; until: number; under: string; known: boolean };

/** The days with their entries. Something longer stands on its first day here, and the days below it say its name. */
export function groupDays(items: Entry[], first: number, days: number, knows: (day: number) => boolean): Group[] {
	const groups: Group[] = [];
	const long = (item: Item) => !item.timed && item.until - item.from > 1;
	for (let day = first; day < first + days; day++) {
		const here = items.filter(({ from, until }) => from < day + 1 && (until > day || from >= day));
		const own = here.filter((item) => !long(item) || day === first || item.from >= day);
		if (own.length) {
			groups.push({ day, items: own.sort((a, b) => Number(a.timed) - Number(b.timed) || a.from - b.from || b.until - a.until) });
			continue;
		}
		const under = here.map(({ title }) => title).join(', ');
		const known = knows(day);
		const before = groups.at(-1);
		if (before && 'under' in before && before.under === under && before.known === known) before.until = day + 1;
		else groups.push({ day, until: day + 1, under, known });
	}
	return groups;
}
