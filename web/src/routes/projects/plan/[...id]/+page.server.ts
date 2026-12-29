import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { notePlan } from '#lib/server/overview/notes.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll } from '#lib/server/overview/views.js';
import { stepFor, withSteps } from '#lib/server/projects/next.js';
import { taskForm } from '#lib/server/tasks.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots, recordTasks(db));
	const notes = all.notes?.notes ?? [];
	const plan = notePlan(withSteps(db, notes), all.tasks?.tasks ?? [], params.id, Date.now());
	if (!plan) error(404, 'No open project has this address.');
	const note = notes.find(({ id }) => id === params.id)!;
	return { plan, step: { note: note.id, was: note.next, waiting: stepFor(db, note) }, form: taskForm(db, notes), age: all.freshness('notes') };
};
