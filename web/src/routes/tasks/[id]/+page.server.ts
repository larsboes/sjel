import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { recordContext } from '#lib/server/explore/neighbors.js';
import { similarLinks } from '#lib/server/overview/similar.js';
import { projectsOf } from '#lib/server/projects/all.js';
import { readAllShared, readShared } from '#lib/server/records/store.js';
import { taskForm } from '#lib/server/tasks.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	const record = readShared(db, 'tasks', params.id);
	if (!record) error(404, 'This task does not exist.');
	const notes = snapshots.get('notes');
	const projects = projectsOf(db, notes.state === 'ok' ? notes.data.notes : []);
	const project = projects.find(({ name }) => name === record.fields.project);
	return {
		record,
		form: taskForm(db, projects.filter(({ closed }) => !closed), record.fields),
		project: project?.href ?? null,
		similar: similarLinks(readAllShared(db, 'tasks'))[record.id] ?? [],
		ontology: recordContext(db, snapshots, `task:${record.id}`, { recordKind: 'tasks', recordId: record.id })
	};
};
