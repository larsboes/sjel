import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { readPicture } from '#lib/server/gear/pictures.js';
import type { RequestHandler } from './$types.js';

export const GET: RequestHandler = async ({ params, request }) => {
	const picture = await readPicture(getApp().dataDir, params.id);
	if (!picture) error(404, 'This item has no picture.');
	const etag = `"${new Bun.CryptoHasher('sha256').update(picture.bytes).digest('hex').slice(0, 32)}"`;
	const headers = { ETag: etag, 'Cache-Control': 'private, no-cache' };
	if (request.headers.get('If-None-Match') === etag) return new Response(null, { status: 304, headers });
	return new Response(picture.bytes, { headers: { ...headers, 'Content-Type': picture.type } });
};
