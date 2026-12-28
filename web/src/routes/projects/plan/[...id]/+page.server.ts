import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { notePlan } from '#lib/server/overview/notes.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll } from '#lib/server/overview/views.js';
import { taskForm } from '#lib/server/tasks.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const all = loadAll(getApp().snapshots, recordTasks(getApp().db));
	const plan = notePlan(all.notes?.notes ?? [], all.tasks?.tasks ?? [], params.id, Date.now());
	if (!plan) error(404, 'No open project has this address.');
	return { plan, form: taskForm(getApp().db, all.notes?.notes ?? []), age: all.freshness('notes') };
};
