import { between, dayNumber, type Item } from '#lib/calendar/timeline.js';
import type { Schedule, Shown } from '../selection.js';

/** One schedule from the answers of several weeks. A calendar that one of them did not reach is unavailable. */
export function joinWeeks(weeks: Schedule[]): Schedule | undefined {
	if (!weeks.length) return undefined;
	const calendars = new Map<string, NonNullable<Schedule['calendars']>[number]>();
	for (const calendar of weeks.flatMap((week) => week.calendars ?? [])) {
		const known = calendars.get(calendar.key);
		calendars.set(calendar.key, { ...calendar, available: calendar.available && known?.available !== false });
	}
	const days = weeks.flatMap((week) => week.days).sort((a, b) => a.date.localeCompare(b.date));
	return { days, calendars: weeks.some((week) => week.calendars) ? [...calendars.values()] : null };
}

/** The events of some days, each once. An event over several days is in the answer of each day. */
export function calendarItems(days: { date: string; events: Shown[] }[]): Item[] {
	const items = new Map<string, Item>();
	for (const { date, events } of days) {
		const seen = new Map<string, number>();
		for (const { title, from, until, allDay, names, url } of events) {
			const same = [from, until, title, names.join()].join('|');
			// Two events can look the same. On each day, the first is the first.
			const nth = (seen.get(same) ?? 0) + 1;
			seen.set(same, nth);
			const key = `${same}|${nth}`;
			if (!items.has(key)) items.set(key, { key, title, ...between(from, until), timed: !allDay, detail: names.join(' · '), href: url ?? `/calendar?date=${date}&view=day` });
		}
	}
	return [...items.values()];
}

/** The days since 1970 of a schedule. */
export const daysOf = (schedule: Schedule | undefined) => new Set(schedule?.days.map(({ date }) => dayNumber(date)));
