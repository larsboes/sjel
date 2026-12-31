import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { goalPage, yearsAt } from '#lib/server/life/views.js';
import { loadAll } from '#lib/server/overview/views.js';
import { openProjects } from '#lib/server/projects/all.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	const found = goalPage(db, openProjects(db, loadAll(snapshots).notes?.notes ?? []), params.id);
	if (!found) error(404, 'This goal does not exist.');
	return { ...found, years: yearsAt(Date.now()) };
};
