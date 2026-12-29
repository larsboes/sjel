import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { giveText } from '#lib/server/projects/next.js';
import type { RequestHandler } from './$types.js';
export const POST: RequestHandler = ({ request }) =>
	answer(async () => {
		const body = parseJson(await readJsonBytes(request, 1024 * 1024));
		const { db, snapshots } = getApp();
		const found = snapshots.get('notes');
		return giveText(db, found.state === 'ok' ? found.data.notes : [], body);
	});
