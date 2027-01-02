/** The data of the pages of tasks. */
import type { Database } from 'bun:sqlite';
import type { Fields } from './gear/items.js';
import { readAllShared } from './records/store.js';
import { formOf, type FormField } from './records/pages.js';

/** The form of a task. The project suggests the open projects and the ones that have tasks. */
export function taskForm(db: Database, projects: { name: string }[], fields: Fields = {}) {
	const used = readAllShared(db, 'tasks').map((t) => t.fields.project).filter((p): p is string => typeof p === 'string');
	const suggest = [...new Set([...projects.map(({ name }) => name), ...used])].sort((a, b) => a.localeCompare(b, 'en'));
	// The page of a goal sets the goal. Here it would show as a bare ID.
	return formOf('tasks', fields).filter(({ name }) => name !== 'goal' && name !== 'closed_on').map((field): FormField & { suggest?: string[]; options?: { value: string; label: string }[] } => {
		if (field.name === 'project') return { ...field, suggest };
		return field.name === 'remind_place' ? { ...field, options: placeOptions(db, field.value) } : field;
	});
}

/** The places that the iPhone can watch. The one of the task stays in the list, also when its position is gone. */
function placeOptions(db: Database, chosen: string) {
	const places = readAllShared(db, 'places').filter(({ id, fields }) => id === chosen || (Array.isArray(fields.coordinates) && fields.coordinates.length === 2));
	return [{ value: '', label: 'Not set' }, ...places.map(({ id, name }) => ({ value: id, label: name })).sort((a, b) => a.label.localeCompare(b.label, 'en'))];
}
