/**
 * The projects as every page shows them. A project is a record, a note of the Mac, or both: then the record has the
 * state and the next step, and the note has the text. A note without a record still has all of it in its header.
 */
import type { Database } from 'bun:sqlite';
import { asText } from '../gear/items.js';
import { projectOf, WITHOUT_NOTE, type Note, type Project } from '../overview/notes.js';
import { formOf } from '../records/pages.js';
import { readAllShared, type SharedRecord } from '../records/store.js';
import { withSteps } from './next.js';

const CLOSED = ['done', 'dropped'];

function withRecord(record: SharedRecord, note: Note | undefined): Project {
	const { id, name, fields, text } = record;
	const status = asText(fields.status) || 'open';
	return {
		...projectOf({
			id: note?.id ?? `${WITHOUT_NOTE}/${id}`,
			record: id,
			vault: note?.vault ?? '',
			// The notes say `active`, and the pages sort by it.
			status: status === 'open' ? 'active' : status,
			priority: Number(asText(fields.priority)) || null,
			next: asText(fields.next),
			summary: asText(fields.summary),
			body: note?.body ?? text
		}),
		name,
		hasNote: Boolean(note),
		closed: CLOSED.includes(status),
		due: asText(fields.due),
		goal: asText(fields.goal),
		repository: asText(fields.repository),
		stored: record
	};
}

/** The closed ones are here too, so that their page can open them again. A note never leads to a record that is gone. */
export function projectsOf(db: Database, notes: Note[]): Project[] {
	const records = new Map(readAllShared(db, 'projects').map((record) => [record.id, record]));
	const found = withSteps(db, notes).map((note) => {
		const record = records.get(note.record);
		records.delete(note.record);
		return record ? withRecord(record, note) : projectOf({ ...note, record: '' });
	});
	return [...found, ...[...records.values()].map((record) => withRecord(record, undefined))];
}
export const openProjects = (db: Database, notes: Note[]) => projectsOf(db, notes).filter(({ closed }) => !closed);

/** The form of a project. It offers the open goals and the `repositories`, and the ones that the project has. */
export function projectForm(db: Database, record?: SharedRecord, repositories: string[] = []) {
	const goals = readAllShared(db, 'goals').filter(({ id, fields }) => !fields.status || fields.status === 'open' || id === record?.fields.goal);
	const none = { value: '', label: 'None' };
	const paths = [...new Set([...repositories, asText(record?.fields.repository)])].filter(Boolean).sort((a, b) => a.localeCompare(b, 'en'));
	const options: Record<string, { value: string; label: string }[]> = {
		goal: [none, ...goals.map(({ id, name }) => ({ value: id, label: name }))],
		repository: [none, ...paths.map((path) => ({ value: path, label: path }))]
	};
	return formOf('projects', record?.fields, ['status', 'priority', 'next', 'due', 'goal', 'repository', 'summary']).map((field) => (options[field.name] ? { ...field, options: options[field.name] } : field));
}
