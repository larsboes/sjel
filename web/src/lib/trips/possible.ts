/** Dates that are only partly known: a year, a month or a day. */
import type { Length, Window } from './model.js';
import { addDays, formatRange, isDate } from './time.js';

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

export function isPartial(value: unknown): value is string {
	if (typeof value !== 'string') return false;
	return /^\d{4}$/.test(value) || /^\d{4}-(0[1-9]|1[0-2])$/.test(value) || isDate(value);
}
/** `2027` starts on 1 January and ends on 31 December. */
export const firstDay = (partial: string) => `${partial}${'-01-01'.slice(partial.length === 4 ? 0 : partial.length === 7 ? 3 : 6)}`;
export function lastDay(partial: string): string {
	if (partial.length === 10) return partial;
	const [year, month] = partial.length === 4 ? [Number(partial), 12] : partial.split('-').map(Number);
	const next = month === 12 ? `${year! + 1}-01-01` : `${year}-${String(month! + 1).padStart(2, '0')}-01`;
	return addDays(next, -1);
}
export const isOrdered = (from: string, to: string) => firstDay(from) <= lastDay(to);

/** `2027`, `Apr – May 2027`, `Nov 2027 – Feb 2028` or `14–28 May 2027`. */
export function windowText({ from, to }: Pick<Window, 'from' | 'to'>): string {
	if (from.length === 10 || to.length === 10) return formatRange(firstDay(from), lastDay(to));
	const name = (p: string) => (p.length === 7 ? MONTHS[Number(p.slice(5)) - 1]! : '');
	const [a, b] = [from.slice(0, 4), to.slice(0, 4)];
	const [start, end] = [name(from), name(to)];
	if (from === to) return [start, a].filter(Boolean).join(' ');
	if (a !== b || !start || !end) return `${[start, a].filter(Boolean).join(' ')} – ${[end, b].filter(Boolean).join(' ')}`;
	return `${start} – ${end} ${b}`;
}
export function windowsText(windows: Window[]): string {
	const sorted = [...windows].sort((a, b) => firstDay(a.from).localeCompare(firstDay(b.from)));
	const texts = sorted.map((window, i) => {
		const text = windowText(window);
		// The last one names the year, when all are months of the same year.
		const year = ` ${sorted.at(-1)!.to.slice(0, 4)}`;
		const same = sorted.every((w) => w.from.length === 7 && w.from.slice(0, 4) === year.slice(1) && w.to.slice(0, 4) === year.slice(1));
		return same && i < sorted.length - 1 ? text.replace(year, '') : text;
	});
	return texts.length ? new Intl.ListFormat('en-GB', { type: 'disjunction' }).format(texts) : '';
}
export const lengthText = (length: Length | null) =>
	!length ? '' : length.min === length.max ? `${length.min} ${length.min === 1 ? 'day' : 'days'}` : `${length.min} to ${length.max} days`;

/** The dates that a choice of this first day gives: as many days as the plan has, and at least the shortest length. */
export const endFrom = (start: string, days: number, length: Length | null) => addDays(start, Math.max(days, length?.min ?? 1) - 1);
