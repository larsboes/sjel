import { getApp } from '#lib/server/app.js';
import { goalMarks } from '#lib/server/life/views.js';
import { noteGroups, tasksOf } from '#lib/server/overview/notes.js';
import { projectForm, projectsOf } from '#lib/server/projects/all.js';
import { match } from '#lib/server/projects/match.js';
import { repositoriesIn } from '#lib/server/projects/workshop.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll, projectRows } from '#lib/server/overview/views.js';
import { counted } from '#lib/ui/text.js';

/** Every project. The page filters them, so this never reads the address. */
export function load() {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots, recordTasks(db));
	const projects = projectsOf(db, all.notes?.notes ?? []);
	const open = all.tasks?.tasks ?? [];
	const repositories = repositoriesIn(all, snapshots);
	return {
		plans: noteGroups(projects.filter(({ closed }) => !closed), open, Date.now()),
		/** The active ones that are records, for the sorting. */
		sort: projects
			.filter(({ stored, status }) => stored && status === 'active')
			.map((one) => ({
				id: one.stored!.id, revision: one.stored!.revision, title: one.name, href: one.href, day: one.due || null, doing: false,
				facts: [one.priority ? `Priority ${one.priority}` : 'No priority', ...[tasksOf(one, open).length].filter(Boolean).map((n) => counted(n, 'task'))],
				text: one.next || one.summary
			})),
		closed: projects.filter(({ closed }) => closed).map(({ name, href, status }) => ({ name, href, status })),
		clients: match(projects, repositories).clients,
		form: projectForm(db, undefined, repositories.names),
		pictures: goalMarks(db).pictures,
		notes: all.freshness('notes'),
		projects: projectRows(all),
		data: [all.freshness('stack'), all.freshness('stars'), all.freshness('decisions')]
	};
}
