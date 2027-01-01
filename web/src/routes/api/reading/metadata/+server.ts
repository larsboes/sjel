import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { askForDetails, privateKeys, putDetails, requests } from '#lib/server/reading/metadata.js';
import type { RequestHandler } from './$types.js';

function blocked() {
	const stars = getApp().snapshots.get('stars');
	return privateKeys(stars.state === 'ok' ? stars.data : null);
}
export const GET = () => Response.json({ requests: requests(getApp().db, blocked()) });
export const POST: RequestHandler = ({ request }) => answer(async () => askForDetails(getApp().db, parseJson(await readJsonBytes(request, 1024)), blocked()));
export const PUT: RequestHandler = ({ request }) => answer(async () => putDetails(getApp().db, parseJson(await readJsonBytes(request, 16384))));
