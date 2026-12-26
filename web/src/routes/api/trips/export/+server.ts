import { getApp } from '#lib/server/app.js';
import { answer } from '#lib/server/body.js';
import { exportTotals, exportTrips } from '#lib/server/trips/export.js';
import { exportFiles } from '#lib/server/trips/readable.js';
import type { RequestHandler } from './$types.js';

/** All trips as files: `trips.json` with everything, and one Markdown file for each trip. */
export const GET: RequestHandler = () =>
	answer(async () => {
		const { db } = getApp();
		const all = exportTrips(db);
		return { totals: exportTotals(all), files: exportFiles(db, all) };
	});
