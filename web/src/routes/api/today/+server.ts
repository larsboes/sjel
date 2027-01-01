import { answerTo } from '#lib/server/answers/answers.js';
import { getApp } from '#lib/server/app.js';
import { jsonWithETag } from '#lib/server/body.js';
import { calendar } from '#lib/server/overview/calendar.js';
import { health } from '#lib/server/overview/health.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll } from '#lib/server/overview/views.js';
import { ZONE } from '#lib/overview-time.js';
import { localTime } from '#lib/trips/time.js';
import { today } from './today.js';

/** The phone waits ten seconds. A slow calendar must not cost it the rest. */
const CALENDAR_WAIT = 6000;
const CALENDAR_TTL = 60_000;
const CALENDAR_STALE = 10 * 60_000;
let cachedCalendar: { key: string; at: number; value: Awaited<ReturnType<typeof calendar>> } | null = null;

async function todayCalendar(date: string) {
	const now = Date.now();
	const key = `${process.env.SJEL_CALENDAR_SOCKET ?? ''}\n${date}`;
	if (cachedCalendar?.key === key && now - cachedCalendar.at < CALENDAR_TTL) return cachedCalendar.value;
	let timer: ReturnType<typeof setTimeout> | undefined;
	const fresh = await Promise.race([
		calendar(date, 7),
		new Promise<null>((resolve) => (timer = setTimeout(() => resolve(null), CALENDAR_WAIT)))
	]).finally(() => clearTimeout(timer));
	if (fresh && fresh.status === 200) {
		const twoDays = fresh.days ? { ...fresh, days: fresh.days.slice(0, 2) } : fresh;
		cachedCalendar = { key, at: now, value: twoDays };
		return twoDays;
	}
	if (cachedCalendar?.key === key && now - cachedCalendar.at < CALENDAR_STALE) return cachedCalendar.value;
	return fresh;
}

export async function GET({ url, request }) {
	const events = await todayCalendar(localTime(Date.now(), ZONE).date);
	const answer = today({ now: Date.now(), snapshots: loadAll(getApp().snapshots, recordTasks(getApp().db, url.origin), ['decisions', 'tasks', 'nightly']), answered: answerTo(getApp().db), health: health(), calendar: events });
	const key = { ...answer, saved_at: 0, jobs: { ...answer.jobs, at: 0 }, calendar: { ...answer.calendar, at: answer.calendar.at === null ? null : 0 } };
	return jsonWithETag(request, answer, key);
}
