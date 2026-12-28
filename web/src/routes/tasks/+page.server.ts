import { getApp } from '#lib/server/app.js';
import { closedTasks, priorities, recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll } from '#lib/server/overview/views.js';
import { taskForm } from '#lib/server/tasks.js';

const CLOSED = 30;

export function load() {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots, recordTasks(db));
	return {
		tasks: priorities(all.tasks?.tasks ?? [], Date.now()),
		closed: closedTasks(db, CLOSED),
		form: taskForm(db, all.notes?.notes ?? []),
		age: all.freshness('tasks')
	};
}
