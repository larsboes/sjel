import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { recordContext } from '#lib/server/explore/neighbors.js';
import { priorities, recordTasks, taskPage } from '#lib/server/overview/tasks.js';
import { projectsOf } from '#lib/server/projects/all.js';
import { readAllShared, readShared } from '#lib/server/records/store.js';
import { taskForm } from '#lib/server/tasks.js';
import { similarOf } from '#lib/tasks/similar.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	const record = readShared(db, 'tasks', params.id);
	if (!record) error(404, 'This task does not exist.');
	const notes = snapshots.get('notes');
	const projects = projectsOf(db, notes.state === 'ok' ? notes.data.notes : []);
	const project = projects.find(({ name }) => name === record.fields.project);
	const goal = typeof record.fields.goal === 'string' ? readShared(db, 'goals', record.fields.goal) : null;
	const tasks = readAllShared(db, 'tasks');
	const names = new Map(tasks.map(({ id, name }) => [id, name]));
	return {
		record,
		/** What the quick changes need. Null for an idea and a finished task. */
		row: priorities(recordTasks(db).filter((task) => task.record?.id === record.id), Date.now())[0] ?? null,
		goal: goal && { name: goal.name, href: `/life/goals/${encodeURIComponent(goal.id)}` },
		form: taskForm(db, projects.filter(({ closed }) => !closed), record.fields),
		project: project?.href ?? null,
		similar: similarOf(record.id, tasks).map((id) => ({ title: names.get(id)!, href: taskPage(id) })),
		ontology: recordContext(db, snapshots, `task:${record.id}`, { recordKind: 'tasks', recordId: record.id })
	};
};
