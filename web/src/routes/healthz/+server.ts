import { version } from '$app/env';
import { getApp } from '#lib/server/app.js';

export function GET() {
	getApp().db.query('select 1').get();
	return Response.json({ status: 'ok', commit: version });
}
