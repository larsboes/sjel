import { getApp } from '#lib/server/app.js';
import type { RequestHandler } from './$types.js';

/** The ID comes from the content, so a browser can keep the picture. */
export const GET: RequestHandler = ({ params }) => {
	const found = getApp().snapshots.get('studio');
	const picture = found.state === 'ok' ? found.data.pictures.find(({ id }) => id === params.id) : undefined;
	if (!picture) return Response.json({ error: 'This picture does not exist.' }, { status: 404 });
	return new Response(Buffer.from(picture.base64, 'base64'), { headers: { 'Content-Type': picture.type } });
};
