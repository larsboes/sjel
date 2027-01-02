import { activityOf } from '#lib/server/activity/activity.js';
import { getApp } from '#lib/server/app.js';
import { goalMarks } from '#lib/server/life/views.js';
import { noteGroups, tasksOf } from '#lib/server/overview/notes.js';
import { projectForm, projectsOf } from '#lib/server/projects/all.js';
import { match } from '#lib/server/projects/match.js';
import { repositoriesIn } from '#lib/server/projects/workshop.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll, projectRows, repositoryPage } from '#lib/server/overview/views.js';
import { counted } from '#lib/ui/text.js';

/** Every project. The page filters them, so this never reads the address. */
export function load() {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots, recordTasks(db));
	const projects = projectsOf(db, all.notes?.notes ?? []);
	const open = all.tasks?.tasks ?? [];
	const repositories = repositoriesIn(all, snapshots);
	const joined = match(projects, repositories);
	const activity = activityOf(snapshots);
	/** The only active repository of a project shows with the name of the project. */
	const placeOf = (path: string) => {
		const owner = joined.projectOf(path);
		return owner && !owner.closed && activity.of(joined.repositoriesOf(owner)).length === 1 ? { name: owner.name, href: owner.href } : { name: path, href: repositoryPage(path) };
	};
	const glances = Object.fromEntries(
		[...projects.map((one) => [one.href, joined.repositoriesOf(one)] as const), ...repositories.names.map((name) => [`/projects/${name}`, [name]] as const)].flatMap(([href, paths]) => {
			const glance = activity.glance(paths);
			return glance ? [[href, glance] as const] : [];
		})
	);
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
		clients: joined.clients,
		form: projectForm(db, undefined, repositories.names),
		pictures: goalMarks(db).pictures,
		notes: all.freshness('notes'),
		live: activity.live,
		/** By the address of a project or a repository. */
		glances,
		now: (activity.data?.repos ?? []).map(({ path }) => ({ ...placeOf(path), glance: activity.glance([path])! })),
		projects: projectRows(all),
		data: [all.freshness('stack'), all.freshness('stars'), all.freshness('decisions')]
	};
}
