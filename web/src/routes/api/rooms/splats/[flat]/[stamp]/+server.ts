import { getApp } from '#lib/server/app.js';
import { answer, readBytes } from '#lib/server/body.js';
import { MAX_SPLAT_BYTES } from '#lib/server/limits.js';
import { storeSplat } from '#lib/server/rooms/splats.js';
import type { RequestHandler } from './$types.js';

/** The sender names a type, because SvelteKit takes a body without one for a form of another site. */
export const PUT: RequestHandler = ({ params: { flat, stamp }, url, request, locals }) =>
	answer(async () => {
		const bytes = await readBytes(request, MAX_SPLAT_BYTES);
		const { db, dataDir } = getApp();
		const [source, start] = ['source', 'start'].map((name) => url.searchParams.get(name) ?? '') as [string, string];
		storeSplat(db, dataDir, locals.login, { flat, stamp, source, start, bytes });
		return { bytes: bytes.byteLength };
	});
