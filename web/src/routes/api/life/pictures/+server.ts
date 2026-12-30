import { getApp } from '#lib/server/app.js';
import { answer, readBytes } from '#lib/server/body.js';
import { MAX_PICTURE_BYTES, storePicture } from '#lib/server/life/pictures.js';
import type { RequestHandler } from './$types.js';

/** The large copy. The answer has its ID, for the field `picture` of a pin. */
export const POST: RequestHandler = ({ request }) =>
	answer(async () => storePicture(getApp().dataDir, await readBytes(request, MAX_PICTURE_BYTES)));
