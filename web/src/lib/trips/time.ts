/** Dates are `YYYY-MM-DD` and times `HH:MM`, on the clock of a named zone. */

const DAY = 86_400_000;
const utc = (date: string) => Date.parse(`${date}T00:00:00Z`);
const iso = (time: number) => new Date(time).toISOString().slice(0, 10);

export function isDate(value: unknown): value is string {
	return (
		typeof value === 'string' &&
		/^\d{4}-\d{2}-\d{2}$/.test(value) &&
		!Number.isNaN(utc(value)) &&
		iso(utc(value)) === value
	);
}
export const isTime = (value: unknown): value is string =>
	typeof value === 'string' && /^([01]\d|2[0-3]):[0-5]\d$/.test(value);

export function isZone(value: unknown): value is string {
	if (typeof value !== 'string' || !value) return false;
	try {
		new Intl.DateTimeFormat('en', { timeZone: value });
		return true;
	} catch {
		return false;
	}
}

export const addDays = (date: string, days: number) => iso(utc(date) + days * DAY);
/** The days from `a` to `b`. */
export const daysBetween = (a: string, b: string) => Math.round((utc(b) - utc(a)) / DAY);

const clocks = new Map<string, Intl.DateTimeFormat>();
function clock(zone: string): Intl.DateTimeFormat {
	let found = clocks.get(zone);
	if (!found) {
		found = new Intl.DateTimeFormat('en-CA', {
			timeZone: zone,
			hourCycle: 'h23',
			year: 'numeric',
			month: '2-digit',
			day: '2-digit',
			hour: '2-digit',
			minute: '2-digit'
		});
		clocks.set(zone, found);
	}
	return found;
}

/** The date and the time on the clock of a zone. */
export function localTime(now: number, zone: string): { date: string; time: string } {
	const p = Object.fromEntries(clock(zone).formatToParts(now).map((x) => [x.type, x.value]));
	return { date: `${p.year}-${p.month}-${p.day}`, time: `${p.hour}:${p.minute}` };
}

/** The moment when the clock of a zone shows this. In the hour that a clock change skips, the later one. */
export function moment(date: string, time: string, zone: string): number {
	const wall = Date.parse(`${date}T${time}:00Z`);
	const offset = (at: number) => {
		const local = localTime(at, zone);
		return Date.parse(`${local.date}T${local.time}:00Z`) - Math.floor(at / 60_000) * 60_000;
	};
	// The second step is right on the days when the clock changes.
	return wall - offset(wall - offset(wall));
}

export function formatDuration(ms: number): string {
	const minutes = Math.round(ms / 60_000);
	const hours = Math.floor(minutes / 60);
	const rest = minutes % 60;
	return [hours && `${hours} h`, (rest || !hours) && `${rest} min`].filter(Boolean).join(' ');
}

const formatter = (options: Intl.DateTimeFormatOptions) => {
	const format = new Intl.DateTimeFormat('en-GB', { timeZone: 'UTC', ...options });
	return (date: string) => format.format(utc(date));
};
export const weekday = formatter({ weekday: 'short' });
export const dayOfMonth = formatter({ day: 'numeric' });
export const shortDay = formatter({ weekday: 'short', day: 'numeric', month: 'short' });
/** The year shows only when it is not the one of `today`. */
export const dayInYear = (date: string, today: string) => shortDay(date) + (date.slice(0, 4) === today.slice(0, 4) ? '' : ` ${date.slice(0, 4)}`);
export const longDay = formatter({ weekday: 'long', day: 'numeric', month: 'long' });
const dayMonth = formatter({ day: 'numeric', month: 'short' });
const month = formatter({ month: 'short' });
const year = (date: string) => date.slice(0, 4);

/** `3–9 May 2027`, `28 Apr – 3 May 2027`, or `No dates yet`. */
export function formatRange(start: string | null, end: string | null): string {
	if (!start && !end) return 'No dates yet';
	if (!start || !end || start === end) {
		const only = `${dayMonth((start ?? end)!)} ${year((start ?? end)!)}`;
		return start === end ? only : start ? `From ${only}` : `Until ${only}`;
	}
	if (year(start) !== year(end))
		return `${dayMonth(start)} ${year(start)} – ${dayMonth(end)} ${year(end)}`;
	if (start.slice(0, 7) === end.slice(0, 7))
		return `${dayOfMonth(start)}–${dayOfMonth(end)} ${month(end)} ${year(end)}`;
	return `${dayMonth(start)} – ${dayMonth(end)} ${year(end)}`;
}

/** `Europe/Lisbon` becomes `Lisbon`, and `Etc/GMT-9` becomes `GMT+9`, because the name of that zone has the opposite sign. */
export const zoneName = (zone: string) =>
	zone.startsWith('Etc/GMT') ? zone.slice(4).replace(/[+-]/, (sign) => (sign === '+' ? '-' : '+')) : zone.split('/').at(-1)!.replaceAll('_', ' ');
