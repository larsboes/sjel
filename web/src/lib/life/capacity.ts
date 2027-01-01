import { clock, DAY_MINUTES, hoursOn, type Hours } from '#lib/hours.js';
import { ZONE } from '#lib/overview-time.js';
import { addDays, localTime, moment } from '#lib/trips/time.js';
import type { Schedule } from '../../routes/calendar/selection.js';

const minute = 60_000;
/** 24:00 is the next midnight. */
const at = (date: string, minutes: number) => (minutes < DAY_MINUTES ? moment(date, clock(minutes), ZONE) : moment(addDays(date, 1), '00:00', ZONE));
const quarter = (time: number) => Math.ceil(time / (15 * minute)) * 15 * minute;

/** The free time of the hours that no event takes, as in the native FreeTime. Counts each gap once across all calendars, including hidden ones. */
export function capacity(schedule: Schedule | undefined, today: string, now: number,
	tasks: { due: string | null; minutes: number | null }[], hours: Hours[] = []) {
	if (!schedule?.calendars?.length || schedule.calendars.some((c) => !c.available) ||
		localTime(now, ZONE).date !== today || schedule.days.length !== 7 ||
		schedule.days.some((day, i) => day.date !== addDays(today, i))) return null;
	let available = 0;
	return schedule.days.map(({ date, events }) => {
		let free = 0;
		for (const [from, until] of hoursOn(hours, date).free) {
			const opens = at(date, from);
			const closes = at(date, until);
			let start = Math.max(opens, quarter(now));
			const gap = (end: number) => {
				if (end - start >= 30 * minute) free += Math.floor((end - start) / minute);
			};
			for (const event of events.toSorted((a, b) => a.from - b.from)) {
				if (event.allDay || event.until <= event.from || event.until <= opens || event.from >= closes) continue;
				gap(Math.min(closes, event.from - 10 * minute));
				start = Math.max(start, quarter(event.until + 10 * minute));
			}
			gap(closes);
		}
		available += free;
		const due = tasks.filter((t) => t.due && t.due <= date);
		const planned = due.reduce((total, task) => total + (task.minutes ?? 0), 0);
		return { date, free, available, planned, missing: due.filter((t) => t.minutes === null).length,
			short: Math.max(0, planned - available) };
	});
}
