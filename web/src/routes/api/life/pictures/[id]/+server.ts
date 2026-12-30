import { getApp } from '#lib/server/app.js';
import { answer, readBytes } from '#lib/server/body.js';
import { MAX_PICTURE_BYTES, readPicture, storeSmall } from '#lib/server/life/pictures.js';
import type { RequestHandler } from './$types.js';

/** `?size=small` gives the copy for a list or the board. */
export const GET: RequestHandler = async ({ params, url }) => {
	const bytes = await readPicture(getApp().dataDir, params.id, url.searchParams.get('size') === 'small' ? 'small' : 'large');
	if (!bytes) return Response.json({ error: 'This picture does not exist.' }, { status: 404 });
	return new Response(bytes, { headers: { 'Content-Type': 'image/jpeg' } });
};

/** Adds the small copy. */
export const PUT: RequestHandler = ({ params, request }) =>
	answer(async () => storeSmall(getApp().dataDir, params.id, await readBytes(request, MAX_PICTURE_BYTES)));
