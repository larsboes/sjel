import { getApp } from '#lib/server/app.js';
import { loadAtlas, loadLive } from '#lib/server/atlas/content.js';
import { dataModel } from '#lib/server/atlas/data.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = () => {
	const { db, snapshots } = getApp();
	const found = loadAtlas(snapshots);
	const wanted = new Set(found.atlas.overview?.data.flatMap(({ tables }) => tables));
	return {
		...found,
		live: loadLive(snapshots, found.atlas),
		rows: Object.fromEntries(dataModel(db).tables.filter(({ id }) => wanted.has(id)).map(({ id, rows }) => [id, rows]))
	};
};
