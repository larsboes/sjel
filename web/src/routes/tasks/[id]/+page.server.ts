import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { notePage } from '#lib/server/overview/notes.js';
import { loadAll } from '#lib/server/overview/views.js';
import { readShared } from '#lib/server/records/store.js';
import { taskForm } from '#lib/server/tasks.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	const record = readShared(db, 'tasks', params.id);
	if (!record) error(404, 'This task does not exist.');
	const notes = loadAll(snapshots).notes?.notes ?? [];
	const project = notes.find(({ id }) => id.split('/').at(-1) === record.fields.project);
	return { record, form: taskForm(db, notes, record.fields), project: project ? notePage(project.id) : null };
};
