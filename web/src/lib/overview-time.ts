/** Some writers on the Mac leave out the time zone, and the node can run in another one. */
export const ZONE = 'Europe/Berlin';

const HOUR = 3600_000;
const DAY = 24 * HOUR;

const parts = new Intl.DateTimeFormat('en-CA', {
	timeZone: ZONE,
	hourCycle: 'h23',
	year: 'numeric',
	month: '2-digit',
	day: '2-digit',
	hour: '2-digit',
	minute: '2-digit',
	second: '2-digit'
});

/** How far the local time is ahead of UTC at this moment. */
function offset(time: number): number {
	const p = Object.fromEntries(parts.formatToParts(time).map((x) => [x.type, Number(x.value)]));
	const local = Date.UTC(p.year!, p.month! - 1, p.day!, p.hour!, p.minute!, p.second!);
	return local - Math.floor(time / 1000) * 1000;
}

/** An ISO time in milliseconds. Without a zone it is a time in `ZONE`. Null when it is not a time. */
export function parseTime(iso: string | null): number | null {
	if (!iso) return null;
	if (/(?:Z|[+-]\d\d:?\d\d)$/i.test(iso)) {
		const time = Date.parse(iso);
		return Number.isNaN(time) ? null : time;
	}
	const wall = Date.parse(`${iso}Z`);
	if (Number.isNaN(wall)) return null;
	// The second step is right on the days when the clock changes.
	return wall - offset(wall - offset(wall));
}

const absolute = new Intl.DateTimeFormat('en-GB', {
	timeZone: ZONE,
	day: 'numeric',
	month: 'short',
	year: 'numeric',
	hour: '2-digit',
	minute: '2-digit'
});

export function formatTime(time: number): string {
	return absolute.format(time);
}

export function formatAge(time: number, now: number): string {
	const age = now - time;
	const count = (n: number, unit: string) => `${n} ${unit}${n === 1 ? '' : 's'} ago`;
	if (age < 60_000) return 'just now';
	if (age < HOUR) return count(Math.floor(age / 60_000), 'minute');
	if (age < 2 * DAY) return count(Math.floor(age / HOUR), 'hour');
	return count(Math.floor(age / DAY), 'day');
}

const clock = new Intl.DateTimeFormat('en-GB', { timeZone: ZONE, hour: '2-digit', minute: '2-digit' });
/** Only the time of the day, for something that happened a short time ago. */
export const formatClock = (time: number) => clock.format(time);
