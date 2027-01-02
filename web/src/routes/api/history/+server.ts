import { getApp } from '#lib/server/app.js';
import { historyOf } from '#lib/server/records/history.js';
import type { RequestHandler } from './$types.js';

/** Authenticated unified activity feed across record changes, confirmed links, and trip revisions. */
export const GET: RequestHandler = ({ url }) => {
	const kind = url.searchParams.get('kind') ?? undefined;
	const id = url.searchParams.get('id') ?? undefined;
	const rawLimit = Number(url.searchParams.get('limit') ?? '25');
	const limit = Number.isFinite(rawLimit) ? rawLimit : 25;
	// Global feeds never expose people; only an explicit single-record query may view its own history.
	const includePeople = Boolean(kind === 'people' && id);
	const items = historyOf(getApp().db, { kind, id, limit, includePeople });
	return Response.json({ items });
};
