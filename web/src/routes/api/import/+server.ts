import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes, RequestError } from '#lib/server/body.js';
import { backupDatabase, backupPath } from '#lib/server/database.js';
import { MAX_IMPORT_BYTES } from '#lib/server/limits.js';
import { importBundle, parseBundle } from '#lib/server/records/import.js';
import { refuseAppTrips } from '#lib/server/trips/service.js';
import type { RequestHandler } from './$types.js';

export const POST: RequestHandler = ({ request }) =>
	answer(async () => {
		try {
			const bundle = parseBundle(parseJson(await readJsonBytes(request, MAX_IMPORT_BYTES)));
			const { db, dataDir } = getApp();
			refuseAppTrips(db, bundle.trips.map((trip) => trip.id));
			const counts = importBundle(db, bundle, () =>
				backupDatabase(db, backupPath(dataDir, 'before-import'))
			);
			console.log(`Import: ${JSON.stringify(counts)}`);
			return { counts };
		} catch (error) {
			if (error instanceof RequestError) console.warn(`Import refused: ${error.message}`);
			throw error;
		}
	});
