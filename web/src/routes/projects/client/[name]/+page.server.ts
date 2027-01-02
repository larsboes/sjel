import { error } from '@sveltejs/kit';
import { activityOf } from '#lib/server/activity/activity.js';
import { getApp } from '#lib/server/app.js';
import { goalMarks } from '#lib/server/life/views.js';
import { planRows } from '#lib/server/overview/notes.js';
import { priorities, recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll } from '#lib/server/overview/views.js';
import { projectsOf } from '#lib/server/projects/all.js';
import { match } from '#lib/server/projects/match.js';
import { repositoriesIn, workshop } from '#lib/server/projects/workshop.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots, recordTasks(db));
	const tasks = all.tasks?.tasks ?? [];
	const now = Date.now();
	const joined = match(projectsOf(db, all.notes?.notes ?? []), repositoriesIn(all, snapshots));
	const client = joined.client(params.name, tasks);
	if (!client) error(404, `No repository belongs to the client "${params.name}".`);
	const work = workshop(all, snapshots, client.repositories)!;
	const projects = planRows(client.projects, client.tasks, goalMarks(db).pictures, now);
	const activity = activityOf(snapshots);
	return {
		name: client.name,
		projects,
		alone: work.repositories.filter(({ name }) => client.alone.includes(name)),
		live: activity.live,
		/** By the address of a project or the name of a repository. */
		glances: Object.fromEntries(
			[...client.projects.map((one) => [one.href, joined.repositoriesOf(one)] as const), ...client.alone.map((one) => [one, [one]] as const)].flatMap(([key, paths]) => {
				const glance = activity.glance(paths);
				return glance ? [[key, glance] as const] : [];
			})
		),
		tasks: priorities(client.tasks, now),
		work,
		notes: all.freshness('notes').state === 'ok' ? null : all.freshness('notes')
	};
};
