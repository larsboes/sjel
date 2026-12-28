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
	return formOf('tasks', fields).map((field) => (field.name === 'project' ? { ...field, suggest } : field));
}
