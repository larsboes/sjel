import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { commitments } from '#lib/server/life/commitments.js';
import { markWeek, week } from '#lib/server/life/week.js';
import type { RequestHandler } from './$types.js';

export const GET: RequestHandler = ({ locals }) => {
	const { db, snapshots } = getApp();
	return Response.json({ review: week(db, locals.login), plan: commitments(db, snapshots) });
};

export const POST: RequestHandler = ({ request, locals }) => answer(async () => {
	const body = parseJson(await readJsonBytes(request, 2048));
	return markWeek(getApp().db, locals.login, body);
});
