import { getApp } from '#lib/server/app.js';
import { loadAtlas, loadLive } from '#lib/server/atlas/content.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = () => {
	const { snapshots } = getApp();
	const found = loadAtlas(snapshots);
	return { ...found, live: loadLive(snapshots, found.atlas) };
};
