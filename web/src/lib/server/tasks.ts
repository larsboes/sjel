/** The data of the pages of tasks. */
import type { Database } from 'bun:sqlite';
import type { Note } from './overview/notes.js';
import type { Fields } from './gear/items.js';
import { readAllShared } from './records/store.js';
import { formOf } from './records/pages.js';

/** The form of a task. The project suggests the open projects and the ones that have tasks. */
export function taskForm(db: Database, notes: Note[], fields: Fields = {}) {
	const used = readAllShared(db, 'tasks').map((t) => t.fields.project).filter((p): p is string => typeof p === 'string');
	const suggest = [...new Set([...notes.map(({ id }) => id.split('/').at(-1)!), ...used])].sort((a, b) => a.localeCompare(b, 'en'));
	// The page of a goal sets the goal. Here it would show as a bare ID.
	return formOf('tasks', fields).filter(({ name, type }) => type !== 'record' && name !== 'closed_on').map((field) => (field.name === 'project' ? { ...field, suggest } : field));
}
