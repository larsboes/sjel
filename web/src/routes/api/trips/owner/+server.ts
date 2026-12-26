import { basename } from 'node:path';
import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { backupDatabase, backupPath } from '#lib/server/database.js';
import { MAX_IMPORT_BYTES } from '#lib/server/limits.js';
import { moveTrips, ownerReport, parseMove } from '#lib/server/trips/owner.js';
import type { RequestHandler } from './$types.js';

export const GET: RequestHandler = () => answer(async () => ownerReport(getApp().db));

/** Moves the trips to the vault or to the app. Without `write: true` it only says what would happen. */
export const POST: RequestHandler = ({ request }) =>
	answer(async () => {
		const move = parseMove(parseJson(await readJsonBytes(request, MAX_IMPORT_BYTES)));
		const { db, dataDir } = getApp();
		const report = moveTrips(db, move, () => {
			const target = backupPath(dataDir, `before-trips-to-${move.owner}`);
			backupDatabase(db, target);
			return basename(target);
		});
		if (report.written) console.log(`Trips moved: ${JSON.stringify(report)}`);
		return report;
	});
