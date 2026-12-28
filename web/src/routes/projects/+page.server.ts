import { getApp } from '#lib/server/app.js';
import { noteGroups } from '#lib/server/overview/notes.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll, projectRows } from '#lib/server/overview/views.js';

/** Every project. The page filters them, so this never reads the address. */
export function load() {
	const all = loadAll(getApp().snapshots, recordTasks(getApp().db));
	return {
		plans: noteGroups(all.notes?.notes ?? [], all.tasks?.tasks ?? [], Date.now()),
		notes: all.freshness('notes'),
		projects: projectRows(all),
		data: [all.freshness('stack'), all.freshness('stars'), all.freshness('decisions')]
	};
}
