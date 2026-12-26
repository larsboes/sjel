import { getApp } from '#lib/server/app.js';
import { answer, readBytes } from '#lib/server/body.js';
import { MAX_PICTURE_BYTES, storePicture } from '#lib/server/gear/pictures.js';
import type { RequestHandler } from './$types.js';

/** The sender names an image type, because SvelteKit takes a body without a type for a form of another site. */
export const PUT: RequestHandler = ({ params, request }) =>
	answer(async () => {
		const bytes = await readBytes(request, MAX_PICTURE_BYTES);
		const { db, dataDir } = getApp();
		storePicture(db, dataDir, params.id, bytes);
		return { bytes: bytes.byteLength };
	});
