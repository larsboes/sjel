import { hoursOn, readHours } from '#lib/hours.js';
import { ZONE } from '#lib/overview-time.js';
import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { saveHours } from '#lib/server/records/edit.js';
import { MAX_EDIT_BYTES, parseHours } from '#lib/server/records/requests.js';
import { readAllShared } from '#lib/server/records/store.js';
import { addDays, localTime } from '#lib/trips/time.js';
import type { RequestHandler } from './$types.js';

/** As many days as the apps plan ahead. */
const DAYS = 28;

/** The next days with the hours that count, in minutes after midnight. The apps keep the answer, so they need no rule of their own. */
export const GET: RequestHandler = () => {
	const hours = readHours(readAllShared(getApp().db, 'hours'));
	const now = Date.now();
	const today = localTime(now, ZONE).date;
	const days = Array.from({ length: DAYS }, (_, i) => addDays(today, i)).map((date) => ({ date, ...hoursOn(hours, date) }));
	return Response.json({ schema: 1, saved_at: now, days }, { headers: { 'cache-control': 'private, no-store' } });
};

export const PUT: RequestHandler = ({ request, locals }) =>
	answer(async () => saveHours(getApp().db, locals.login, parseHours(parseJson(await readJsonBytes(request, MAX_EDIT_BYTES)))));
