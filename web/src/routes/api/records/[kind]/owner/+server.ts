import { basename } from 'node:path';
import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { backupDatabase, backupPath } from '#lib/server/database.js';
import { MAX_IMPORT_BYTES } from '#lib/server/limits.js';
import { moveRecords, parseRecordMove, recordReport } from '#lib/server/records/owner.js';
import { parseKind } from '#lib/server/records/requests.js';
import type { RequestHandler } from './$types.js';

export const GET: RequestHandler = ({ params }) => answer(async () => recordReport(getApp().db, parseKind(params.kind)));

/** Moves a kind to the vault or to the app. Without `write: true` it only says what would happen. */
export const POST: RequestHandler = ({ params, request }) =>
	answer(async () => {
		const kind = parseKind(params.kind);
		const move = parseRecordMove(parseJson(await readJsonBytes(request, MAX_IMPORT_BYTES)));
		const { db, dataDir } = getApp();
		const report = moveRecords(db, kind, move, () => {
			const target = backupPath(dataDir, `before-${kind}-to-${move.owner}`);
			backupDatabase(db, target);
			return basename(target);
		});
		if (report.written) console.log(`Moved ${kind}: ${JSON.stringify(report)}`);
		return report;
	});
