import { getApp } from '#lib/server/app.js';
import { goalMarks } from '#lib/server/life/views.js';
import { noteGroups } from '#lib/server/overview/notes.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll, projectRows } from '#lib/server/overview/views.js';
import { withSteps } from '#lib/server/projects/next.js';

/** Every project. The page filters them, so this never reads the address. */
export function load() {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots, recordTasks(db));
	return {
		plans: noteGroups(withSteps(db, all.notes?.notes ?? []), all.tasks?.tasks ?? [], Date.now()),
		pictures: goalMarks(db).pictures,
		notes: all.freshness('notes'),
		projects: projectRows(all),
		data: [all.freshness('stack'), all.freshness('stars'), all.freshness('decisions')]
	};
}
