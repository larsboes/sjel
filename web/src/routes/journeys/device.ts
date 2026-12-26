/** What this browser remembers. Nothing here goes to the server until the owner searches again. */
import type { Result } from '#lib/server/journeys/view.js';

export type Place = { name: string; id?: string };
export type Search = {
	from: Place;
	to: Place;
	mode: 'arrive_by' | 'when';
	/** German wall-clock time, as a `datetime-local` field holds it. */
	at: string;
	maxEur: number | null;
	direct: boolean;
};
export type Last = { search: Search; result: Result };
export type Trip = Pick<Search, 'from' | 'to'>;

/** Raise the version when `Search` or `Result` changes. An older entry is then ignored. */
const RECENT = 'sjel.journeys.recent.1';
const LAST = 'sjel.journeys.last.2';
const KEEP = 4;

function read<T>(name: string): T | undefined {
	try {
		return (JSON.parse(localStorage.getItem(name) ?? 'null') as T | null) ?? undefined;
	} catch {
		return undefined;
	}
}
function write(name: string, value: unknown) {
	try {
		localStorage.setItem(name, JSON.stringify(value));
	} catch {
		// Without storage the page still works. It only forgets.
	}
}

export const recentTrips = () => read<Trip[]>(RECENT) ?? [];
export const lastResult = () => read<Last>(LAST);

export function remember(last: Last): Trip[] {
	const { from, to } = last.search;
	const others = recentTrips().filter((one) => one.from.id !== from.id || one.to.id !== to.id);
	const recent = [{ from, to }, ...others].slice(0, KEEP);
	write(RECENT, recent);
	write(LAST, last);
	return recent;
}
export function forget() {
	try {
		localStorage.removeItem(RECENT);
		localStorage.removeItem(LAST);
	} catch {
		// Nothing was stored.
	}
}

const wall = new Intl.DateTimeFormat('sv-SE', {
	timeZone: 'Europe/Berlin',
	dateStyle: 'short',
	timeStyle: 'short'
});
/** A moment as German wall-clock time, such as `2027-01-12T15:00`. */
export const berlin = (at: number) => wall.format(at).replace(' ', 'T');

export function ago(from: number, now: number): string {
	const minutes = Math.floor((now - from) / 60_000);
	if (minutes < 1) return 'just now';
	if (minutes < 60) return `${minutes} min ago`;
	if (minutes < 48 * 60) return `${Math.floor(minutes / 60)} h ago`;
	return `${Math.floor(minutes / 1440)} days ago`;
}
export function duration(minutes: number): string {
	const [hours, rest] = [Math.floor(minutes / 60), minutes % 60];
	return [hours && `${hours} h`, (rest || !hours) && `${rest} min`].filter(Boolean).join(' ');
}
const money = new Intl.NumberFormat('en-GB', {
	style: 'currency',
	currency: 'EUR',
	trailingZeroDisplay: 'stripIfInteger'
});
export const euro = (amount: number) => money.format(amount);
