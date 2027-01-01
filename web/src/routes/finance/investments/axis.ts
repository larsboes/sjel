import { formatEur, formatWholeEur } from '#lib/finance-format.js';

const DAY = 86_400_000;

/** Whole steps that hold all values, so a reader can name each line. `low` and `high` are in euros. */
export function valueAxis(low: number, high: number) {
	const raw = (high - low || Math.abs(high) * 0.1 || 1) / 3;
	const size = 10 ** Math.floor(Math.log10(raw));
	const step = [1, 2, 2.5, 5, 10].find((n) => n * size >= raw * 0.999)! * size;
	const first = Math.floor(low / step + 1e-9);
	const last = Math.max(first + 1, Math.ceil(high / step - 1e-9));
	const lines = Array.from({ length: last - first + 1 }, (_, i) => (first + i) * step);
	const text = step < 1 || step % 1 ? formatEur : formatWholeEur;
	return {
		from: lines[0]!,
		to: lines.at(-1)!,
		// The unit stands once, at the top.
		ticks: lines.map((value, i) => ({ value, label: i === lines.length - 1 ? text(value) : text(value).replace(/\s*€/, '') }))
	};
}

const words = (at: number, options: Intl.DateTimeFormatOptions) => new Date(at).toLocaleDateString('en-GB', { timeZone: 'UTC', ...options });

/** At most six dates: days in a short range, then the first days of months, then years. */
export function dateAxis(from: number, to: number) {
	const days = (to - from) / DAY;
	if (days <= 75) {
		const step = [1, 2, 7, 14, 21].find((n) => days / n <= 4)!;
		const count = Math.floor(days / step);
		return Array.from({ length: count + 1 }, (_, i) => {
			const at = to - (count - i) * step * DAY;
			return { at, label: words(at, { day: 'numeric', month: 'short' }) };
		});
	}
	const months = days / 30.4;
	const step = [1, 3, 6, 12, 24, 60, 120, 240].find((n) => months / n <= 5) ?? 600;
	const ticks = [];
	const start = new Date(from);
	const index = start.getUTCFullYear() * 12 + start.getUTCMonth();
	for (let month = Math.ceil(index / step) * step; ; month += step) {
		const at = Date.UTC(Math.floor(month / 12), month % 12, 1);
		if (at > to) return ticks;
		if (at < from) continue;
		const year = step >= 12 || month % 12 === 0;
		ticks.push({ at, label: year ? String(Math.floor(month / 12)) : words(at, { month: 'short' }) });
	}
}

const RANGES = [
	{ name: '3 months', days: 92 },
	{ name: '1 year', days: 366 }
];

/** The ranges that leave something out, with all of it at the end. */
export function rangesOf(days: string[]): { name: string; since: string }[] {
	const last = days.at(-1);
	if (!last) return [];
	const cut = RANGES.map(({ name, days: length }) => ({ name, since: new Date(Date.parse(last) - length * DAY).toISOString().slice(0, 10) }));
	return [...cut.filter(({ since }) => since > days[0]!), { name: 'All', since: '' }];
}

/** The position in `at` that is closest to a point in time. `at` is in order. */
export function nearest(at: number[], time: number): number {
	let best = 0;
	for (const [i, one] of at.entries()) if (Math.abs(one - time) < Math.abs(at[best]! - time)) best = i;
	return best;
}
