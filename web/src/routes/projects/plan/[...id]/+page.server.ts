import { error, redirect } from '@sveltejs/kit';
import { blocksOf, inApp } from '#lib/note/note.js';
import { activityOf } from '#lib/server/activity/activity.js';
import { getApp } from '#lib/server/app.js';
import { goalsOf } from '#lib/server/life/views.js';
import { notePlan } from '#lib/server/overview/notes.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll } from '#lib/server/overview/views.js';
import { projectForm, projectsOf } from '#lib/server/projects/all.js';
import { match } from '#lib/server/projects/match.js';
import { projectTexts, stepFor } from '#lib/server/projects/next.js';
import { repositoriesIn, workshop } from '#lib/server/projects/workshop.js';
import { taskForm } from '#lib/server/tasks.js';
import type { PageServerLoad } from './$types.js';

/** The address has the ID of the record, or the path of a note without one. */
export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots, recordTasks(db));
	const notes = all.notes?.notes ?? [];
	const projects = projectsOf(db, notes);
	const found = projects.find(({ id, record }) => (record || id) === params.id) ?? projects.find(({ id }) => id === params.id);
	if (!found) error(404, 'No open project has this address.');
	// A link to the note stays good after the project became a record.
	if (found.record && found.record !== params.id) redirect(307, found.href);
	const { stored, hasNote } = found;
	const note = hasNote ? notes.find(({ id }) => id === found.id)! : null;
	const waiting = note && !note.vault ? projectTexts.of(db, note.id) : null;
	const body = waiting && !waiting.problem && waiting.was === note!.body ? waiting.body : found.body;
	const plan = notePlan(projects, all.tasks?.tasks ?? [], { ...found, body }, Date.now());
	const goal = found.goal ? goalsOf(db).find(({ id }) => id === found.goal) : undefined;
	const repositories = repositoriesIn(all, snapshots);
	const joined = match(projects, repositories);
	const part = joined.partOf(found);
	const activity = activityOf(snapshots);
	const own = joined.repositoriesOf(found);
	return {
		plan: hasNote ? plan : { ...plan, blocks: blocksOf(body, inApp) },
		text: note && !note.vault ? { note: note.id, was: note.body, waiting } : null,
		/** The step of a note waits for the Mac. The one of a record is saved at once. */
		step: { note: found.id, was: stored ? found.next : note!.next, waiting: stored || !note ? null : stepFor(db, note) },
		stored,
		hasNote,
		priority: found.priority,
		due: found.due,
		goal: goal ? { name: goal.name, href: `/life/goals/${goal.id}` } : null,
		client: joined.clientOfProject(found),
		work: workshop(all, snapshots, own),
		repos: activity.of(own),
		live: activity.live,
		/** The repository that this project shares with others. Its own page has the findings and tools. */
		part: part && { ...workshop(all, snapshots, [part])!.repositories[0]!, live: activity.glance([part]) },
		edit: stored ? projectForm(db, stored, repositories.names) : null,
		form: taskForm(db, projects.filter(({ closed }) => !closed)),
		age: hasNote || all.freshness('notes').state !== 'ok' ? all.freshness('notes') : null
	};
};
