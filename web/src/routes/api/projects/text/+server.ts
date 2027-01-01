import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { projectTexts } from '#lib/server/projects/next.js';
import type { RequestHandler } from './$types.js';
export const POST: RequestHandler = ({ request }) =>
	answer(async () => {
		const body = parseJson(await readJsonBytes(request, 1024 * 1024));
		const { db, snapshots } = getApp();
		const found = snapshots.get('notes');
		// A note in a vault is edited in Obsidian.
		const notes = found.state === 'ok' ? found.data.notes.filter(({ vault }) => !vault) : [];
		return projectTexts.give(db, notes, body);
	});
