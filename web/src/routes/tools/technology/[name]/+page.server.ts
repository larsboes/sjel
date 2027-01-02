import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { recordContext } from '#lib/server/explore/neighbors.js';
import { loadAll, technology } from '#lib/server/overview/views.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots);
	const found = all.stack && technology(all.stack, params.name);
	if (!found) error(404, `The data has no technology "${params.name}".`);
	return {
		technology: found,
		age: all.freshness('stack'),
		ontology: recordContext(db, snapshots, `technology:${params.name}`)
	};
};
