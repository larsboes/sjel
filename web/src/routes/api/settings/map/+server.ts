import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { saveMapKey } from '#lib/server/settings/map.js';
import type { RequestHandler } from './$types.js';

/** Saves the key of the Google map as `{ "value": "…" }`, or removes it with `{ "value": null }`. */
export const PUT: RequestHandler = ({ request }) =>
	answer(async () => saveMapKey(getApp().db, parseJson(await readJsonBytes(request, 2_000))));
