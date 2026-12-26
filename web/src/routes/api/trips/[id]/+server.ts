import { getApp } from '#lib/server/app.js';
import { answer } from '#lib/server/body.js';
import { deleteTrip, readTrip } from '#lib/server/trips/service.js';
import type { RequestHandler } from './$types.js';

export const GET: RequestHandler = ({ params }) => answer(async () => readTrip(getApp().db, params.id));

export const DELETE: RequestHandler = ({ params }) =>
	answer(async () => {
		deleteTrip(getApp().db, params.id);
		return { id: params.id };
	});
