import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { journalTexts } from '#lib/server/journal/edits.js';
import { openNote } from '#lib/server/journal/views.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	const found = snapshots.get('journal');
	const note = found.state === 'ok' ? found.data.notes.find(({ id }) => id === params.id.normalize('NFC')) : undefined;
	if (found.state !== 'ok' || !note) error(404, 'The journal has no note with this address.');
	const waiting = journalTexts.of(db, note.id);
	const shown = waiting && !waiting.problem && waiting.was === note.body ? waiting.body : note.body;
	return { ...openNote(found.data, note.id, shown, db), summary: note.summary, text: { note: note.id, was: note.body, waiting } };
};
