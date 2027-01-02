import { error } from '@sveltejs/kit';
import { clientOf } from '#lib/explore/folders.js';
import { activityOf } from '#lib/server/activity/activity.js';
import { getApp } from '#lib/server/app.js';
import { recordContext } from '#lib/server/explore/neighbors.js';
import { goalMarks } from '#lib/server/life/views.js';
import { planRows, tasksOf } from '#lib/server/overview/notes.js';
import { priorities, recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll, project } from '#lib/server/overview/views.js';
import { projectsOf } from '#lib/server/projects/all.js';
import { match } from '#lib/server/projects/match.js';
import { repositoriesIn, workshop } from '#lib/server/projects/workshop.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots, recordTasks(db));
	const activity = activityOf(snapshots);
	const repos = activity.of([params.name]);
	const listed = project(all, params.name);
	/** A repository without a package is only in the activity. */
	const found = listed ?? (repos.length ? { name: params.name, findings: null, technologies: [], packages: [], updates: null } : null);
	if (!found) error(404, `The data has no project "${params.name}".`);
	const repositories = repositoriesIn(all, snapshots);
	const joined = match(projectsOf(db, all.notes?.notes ?? []), repositories);
	const projects = joined.projectsIn(params.name);
	const outer = joined.projectOf(params.name);
	const tasks = all.tasks?.tasks ?? [];
	const now = Date.now();
	return {
		project: found,
		/** The map and Explore know only these. */
		listed: Boolean(listed),
		projects: planRows(projects, tasks, goalMarks(db).pictures, now),
		tasks: priorities([...new Set(projects.flatMap((one) => tasksOf(one, tasks)))], now),
		work: workshop(all, snapshots, [params.name])!,
		/** The project of the folder around this repository. */
		plan: outer && !projects.includes(outer) ? { name: outer.name, href: outer.href } : null,
		client: clientOf(params.name, repositories.groups),
		age: all.freshness('stack'),
		repos,
		live: activity.live,
		ontology: recordContext(db, snapshots, `project:${params.name}`)
	};
};
