import { error } from '@sveltejs/kit';
import { clientOf } from '#lib/explore/folders.js';
import { getApp } from '#lib/server/app.js';
import { loadAll, project } from '#lib/server/overview/views.js';
import { projectsOf } from '#lib/server/projects/all.js';
import { match } from '#lib/server/projects/match.js';
import { repositoriesIn } from '#lib/server/projects/workshop.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots);
	const found = project(all, params.name);
	if (!found) error(404, `The data has no project "${params.name}".`);
	const repositories = repositoriesIn(all, snapshots);
	const plan = match(projectsOf(db, all.notes?.notes ?? []), repositories).projectOf(params.name);
	return {
		project: found,
		plan: plan && { name: plan.name, href: plan.href },
		client: clientOf(params.name, repositories.groups),
		age: all.freshness('stack')
	};
};
