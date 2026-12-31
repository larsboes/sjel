import { getApp } from '#lib/server/app.js';
import { goalMarks } from '#lib/server/life/views.js';
import { byNext, closedTasks, ideas, recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll } from '#lib/server/overview/views.js';
import { openProjects } from '#lib/server/projects/all.js';
import { taskForm } from '#lib/server/tasks.js';

const CLOSED = 30;

export function load() {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots, recordTasks(db));
	return {
		groups: byNext(all.tasks?.tasks ?? [], Date.now()),
		goals: goalMarks(db).steps,
		ideas: ideas(db),
		closed: closedTasks(db, CLOSED),
		form: taskForm(db, openProjects(db, all.notes?.notes ?? [])),
		age: all.freshness('tasks')
	};
}
