import { getApp } from '#lib/server/app.js';
import { readSplat, splatOf } from '#lib/server/rooms/splats.js';
import type { RequestHandler } from './$types.js';

export const GET: RequestHandler = async ({ params: { flat, stamp } }) => {
	const { db, dataDir } = getApp();
	const file = await readSplat(db, dataDir, flat, stamp);
	if (!file) return new Response('This room has no photoreal view.\n', { status: 404 });
	return new Response(file, { headers: { 'Content-Type': 'application/octet-stream', ETag: `"${splatOf(db, flat, stamp)!.source}"` } });
};
