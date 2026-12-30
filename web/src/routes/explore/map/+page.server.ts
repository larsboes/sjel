import { getApp } from '#lib/server/app.js';
import { life } from '#lib/server/explore/data.js';
import { offered } from '#lib/server/records/model.js';
import { sources } from '#lib/server/explore/sources.js';
import type { PageServerLoad } from './$types.js';

/** People are never in this answer. The page asks for them on their own, after a tap. */
export const load: PageServerLoad = () => {
	const { db, snapshots, mapsDir } = getApp();
	return { dataset: life(db, snapshots), offered: offered(), ...sources(snapshots, mapsDir) };
};
