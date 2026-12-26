import { addDays, isDate, localTime, moment } from '#lib/trips/time.js';
import { exactly, filled, flag, integer, list, nullable, object, optional, text } from '../shape.js';
import { ZONE } from '#lib/overview-time.js';

const response = object({
	schema: exactly(1),
	calendars: optional(nullable(list(object({ key: filled, name: filled, primary: flag, available: flag }))), null),
	events: list(object({
		title: text, start: text, end: text, url: nullable(text),
		source: optional(nullable(filled), null), occurrence: optional(nullable(integer), null)
	}))
});

function eventLink(value: string | null) {
	if (!value) return null;
	try {
		const url = new URL(value);
		if (url.origin === 'https://calendar.google.com' ||
			(url.origin === 'https://www.google.com' && url.pathname.startsWith('/calendar/'))) return url.href;
	} catch { /* An event without a usable link is still readable. */ }
	return null;
}

function instant(value: string): number {
	if (value.length === 10 && isDate(value)) return moment(value, '00:00', ZONE);
	if (!/^\d{4}-\d\d-\d\dT\d\d:\d\d(:\d\d(\.\d+)?)?(Z|[+-]\d\d:\d\d)$/.test(value) || !isDate(value.slice(0, 10)))
		throw new Error('Expected a calendar timestamp with an offset.');
	return Date.parse(value);
}

function interval(from: number, until: number, first: number, next: number) {
	if (from < first) return until >= next ? 'All day' : 'Until ' + localTime(until, ZONE).time;
	const start = localTime(from, ZONE).time;
	if (from === until) return start;
	if (until > next) return start + ' →';
	return start + ' – ' + (until === next ? '24:00' : localTime(until, ZONE).time);
}

/** Google uses exclusive ends for both all-day and timed events. Never add 24 hours to local midnight. */
export function agenda(value: unknown, start: string, count: number) {
	const { calendars, events } = response(value, '');
	const sources = new Map(calendars?.map((c) => [c.key, c]));
	if (calendars && (sources.size !== calendars.length || calendars.filter((c) => c.primary).length !== 1 ||
		!calendars.some((c) => c.available))) throw new Error('Invalid calendar list.');
	const entries = events.map(({ title, start, end, url, source, occurrence }) => {
		if (calendars ? !source || !sources.get(source)?.available : source !== null)
			throw new Error('Unknown event source.');
		const from = instant(start);
		const until = instant(end);
		if (!Number.isFinite(until) || !Number.isFinite(from) || until < from || isDate(start) !== isDate(end)) throw new Error('Invalid event interval.');
		return { title: title.trim() || 'Busy', from, until, allDay: isDate(start), url: eventLink(url), source, occurrence };
	}).sort((a, b) => Number(b.allDay) - Number(a.allDay) || a.from - b.from);
	const days = Array.from({ length: count }, (_, index) => {
		const date = addDays(start, index);
		const first = moment(date, '00:00', ZONE);
		const next = moment(addDays(date, 1), '00:00', ZONE);
		const events = entries.filter(({ from, until }) => from < next && (until > first || from === first))
			.map(({ from, until, title, url, allDay, source, occurrence }) => ({
				title, url, from, until, allDay, source, occurrence,
				when: allDay ? 'All day' : interval(from, until, first, next)
			}));
		return { date, events };
	});
	return { days, calendars };
}

export async function calendar(start: string, count: number, socket = process.env.SJEL_CALENDAR_SOCKET):
	Promise<{ status: number } & Partial<ReturnType<typeof agenda>>> {
	if (!isDate(start) || start < '2000-01-01' || start > '2100-12-31' || ![1, 7].includes(count)) return { status: 400 };
	if (!socket) return { status: 503 };
	try {
		const result = await fetch(`http://calendar/events?start=${start}&days=${count}`, {
			unix: socket, redirect: 'error', signal: AbortSignal.timeout(16_000)
		});
		if (result.status === 503) return { status: 503 };
		if (result.ok) return { status: 200, ...agenda(await result.json(), start, count) };
	} catch { /* Never log the response or event text. */ }
	return { status: 502 };
}
