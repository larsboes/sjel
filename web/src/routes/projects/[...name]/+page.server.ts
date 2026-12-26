import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { loadAll, project } from '#lib/server/overview/views.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const all = loadAll(getApp().snapshots);
	const found = project(all, params.name);
	if (!found) error(404, `The data has no project "${params.name}".`);
	return { project: found, age: all.freshness('stack') };
};
