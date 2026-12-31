import { getApp } from '#lib/server/app.js';
import { goalMarks } from '#lib/server/life/views.js';
import { noteGroups } from '#lib/server/overview/notes.js';
import { projectForm, projectsOf } from '#lib/server/projects/all.js';
import { match } from '#lib/server/projects/match.js';
import { repositoriesIn } from '#lib/server/projects/workshop.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll, projectRows } from '#lib/server/overview/views.js';

/** Every project. The page filters them, so this never reads the address. */
export function load() {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots, recordTasks(db));
	const projects = projectsOf(db, all.notes?.notes ?? []);
	const repositories = repositoriesIn(all, snapshots);
	return {
		plans: noteGroups(projects.filter(({ closed }) => !closed), all.tasks?.tasks ?? [], Date.now()),
		closed: projects.filter(({ closed }) => closed).map(({ name, href, status }) => ({ name, href, status })),
		clients: match(projects, repositories).clients,
		form: projectForm(db, undefined, repositories.names),
		pictures: goalMarks(db).pictures,
		notes: all.freshness('notes'),
		projects: projectRows(all),
		data: [all.freshness('stack'), all.freshness('stars'), all.freshness('decisions')]
	};
}
