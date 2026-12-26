import { getApp } from '#lib/server/app.js';
import { loadAll } from '#lib/server/overview/views.js';
import { searchIndex } from '#lib/server/search.js';

export function GET() {
	const { db, snapshots } = getApp();
	// The browser reads only `entries`. The phone keeps the answer, so it needs the format and the age.
	return Response.json({ schema: 1, saved_at: Date.now(), entries: searchIndex(db, loadAll(snapshots)) });
}
