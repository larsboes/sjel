import { getApp } from '#lib/server/app.js';
import { goalMarks } from '#lib/server/life/views.js';
import { byNext, closedTasks, ideas, recordTasks, similarLinks, taskWords } from '#lib/server/overview/tasks.js';
import { loadAll } from '#lib/server/overview/views.js';
import { openProjects } from '#lib/server/projects/all.js';
import { readAllShared } from '#lib/server/records/store.js';
import { taskForm } from '#lib/server/tasks.js';

/** The browser searches in them, so no typed text leaves it. */
const CLOSED = 1000;

export function load() {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots, recordTasks(db));
	const groups = byNext(all.tasks?.tasks ?? [], Date.now());
	const records = readAllShared(db, 'tasks');
	const open = new Set(groups.flatMap(({ tasks }) => tasks.map(({ record }) => record?.id)));
	return {
		groups,
		words: taskWords(records.filter(({ id }) => open.has(id))),
		similar: similarLinks(records),
		goals: goalMarks(db).steps,
		ideas: ideas(db),
		closed: closedTasks(db, CLOSED),
		form: taskForm(db, openProjects(db, all.notes?.notes ?? [])),
		age: all.freshness('tasks')
	};
}
