import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { goalMarks } from '#lib/server/life/views.js';
import { row } from '#lib/server/overview/notes.js';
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
	const client = match(projectsOf(db, all.notes?.notes ?? []), repositoriesIn(all, snapshots)).client(params.name, tasks);
	if (!client) error(404, `No repository belongs to the client "${params.name}".`);
	const work = workshop(all, snapshots, client.repositories)!;
	const pictures = goalMarks(db).pictures;
	const projects = client.projects
		.map((project) => ({ ...row(project, client.tasks, now), priority: project.priority ?? 3, picture: pictures[project.href] ?? '' }))
		// What is next comes first, and what waits comes last.
		.sort((a, b) => Number(b.status === 'active') - Number(a.status === 'active') || Number(!a.next) - Number(!b.next) || a.priority - b.priority || a.name.localeCompare(b.name, 'en'));
	return {
		name: client.name,
		projects,
		alone: work.repositories.filter(({ name }) => client.alone.includes(name)),
		tasks: priorities(client.tasks, now),
		work,
		notes: all.freshness('notes').state === 'ok' ? null : all.freshness('notes')
	};
};
