import { getApp } from '#lib/server/app.js';
import { answer } from '#lib/server/body.js';
import { undeleteTrip } from '#lib/server/trips/service.js';
import type { RequestHandler } from './$types.js';

export const POST: RequestHandler = ({ params }) =>
	answer(async () => {
		undeleteTrip(getApp().db, params.id);
		return { id: params.id };
	});
