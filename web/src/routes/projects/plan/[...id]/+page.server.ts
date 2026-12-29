import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { notePlan } from '#lib/server/overview/notes.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll } from '#lib/server/overview/views.js';
import { stepFor, textFor, withSteps } from '#lib/server/projects/next.js';
import { taskForm } from '#lib/server/tasks.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots, recordTasks(db));
	const notes = all.notes?.notes ?? [];
	const note = notes.find(({ id }) => id === params.id);
	if (!note) error(404, 'No open project has this address.');
	const waiting = note.vault ? null : textFor(db, note.id);
	const shown = waiting && !waiting.problem && waiting.was === note.body
		? notes.map((one) => one === note ? { ...one, body: waiting.body } : one)
		: notes;
	const plan = notePlan(withSteps(db, shown), all.tasks?.tasks ?? [], params.id, Date.now())!;
	return {
		plan,
		text: note.vault ? null : { note: note.id, was: note.body, waiting },
		step: { note: note.id, was: note.next, waiting: stepFor(db, note) },
		form: taskForm(db, notes),
		age: all.freshness('notes')
	};
};
