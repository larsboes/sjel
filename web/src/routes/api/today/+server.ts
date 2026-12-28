import { answerTo } from '#lib/server/answers/answers.js';
import { getApp } from '#lib/server/app.js';
import { calendar } from '#lib/server/overview/calendar.js';
import { health } from '#lib/server/overview/health.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll } from '#lib/server/overview/views.js';
import { readQueue } from '#lib/server/queue/live.js';
import { ZONE } from '#lib/overview-time.js';
import { localTime } from '#lib/trips/time.js';
import { today } from './today.js';

/** The phone waits ten seconds. A slow calendar must not cost it the rest. */
const CALENDAR_WAIT = 6000;

export async function GET({ url }) {
	const [queue, events] = await Promise.all([
		readQueue(),
		Promise.race([calendar(localTime(Date.now(), ZONE).date, 2), Bun.sleep(CALENDAR_WAIT).then(() => null)])
	]);
	const answer = today({ now: Date.now(), snapshots: loadAll(getApp().snapshots, recordTasks(getApp().db, url.origin)), answered: answerTo(getApp().db), queue, health: health(), calendar: events });
	return Response.json(answer, { headers: { 'cache-control': 'private, no-store' } });
}
