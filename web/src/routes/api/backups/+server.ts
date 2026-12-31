import { getApp } from '#lib/server/app.js';
import { answer } from '#lib/server/body.js';
import { backupDatabase, backupPath } from '#lib/server/database.js';
import type { RequestHandler } from './$types.js';

/** A checked copy of the database, for a command on the Mac that is about to write many records. */
export const POST: RequestHandler = () =>
	answer(async () => {
		const { db, dataDir } = getApp();
		const path = backupPath(dataDir, 'before-command');
		backupDatabase(db, path);
		return { backup: path.split('/').at(-1) };
	});
