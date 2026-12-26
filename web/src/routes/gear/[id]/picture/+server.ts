import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { readPicture } from '#lib/server/gear/pictures.js';
import type { RequestHandler } from './$types.js';

export const GET: RequestHandler = async ({ params }) => {
	const picture = await readPicture(getApp().dataDir, params.id);
	if (!picture) error(404, 'This item has no picture.');
	return new Response(picture.bytes, { headers: { 'Content-Type': picture.type } });
};
