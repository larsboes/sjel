import { isDate, localTime } from '#lib/trips/time.js';
import { flag, integer, nullable, object, ShapeError, text } from '../shape.js';
import { ZONE } from '#lib/overview-time.js';

const row = object({ path: text, priority: integer, doing: flag, due: nullable(text) });
export function task(value: unknown, path: string) {
	const item = row(value, path);
	const parts = item.path.split('/');
	if (parts[0] !== 'Projects' || !parts.slice(2, -1).includes('Tasks') || !item.path.endsWith('.md') ||
		parts.some((part) => !part || part.startsWith('.') || part.includes('\\') || part === 'Credentials') ||
		item.priority < 1 || item.priority > 3 || (item.due !== null && !isDate(item.due)))
		throw new ShapeError(`${path} is not a project task.`);
	return item;
}

/** The folder that holds `Tasks`. A project can be inside another one, such as `Projects/Home/Garden/Tasks`. */
export function projectOf(path: string): string {
	const parts = path.split('/');
	return parts[parts.indexOf('Tasks', 2) - 1]!;
}

/** Match TodayTask.rank: overdue first, then priority, due date, work in progress and path. */
export function priorities(rows: ReturnType<typeof task>[], now: number) {
	const today = localTime(now, ZONE).date;
	const overdue = (due: string | null) => !!due && due < today;
	return [...rows].sort((a, b) => Number(overdue(b.due)) - Number(overdue(a.due)) || a.priority - b.priority ||
		(a.due ?? '9999-12-31').localeCompare(b.due ?? '9999-12-31') || Number(b.doing) - Number(a.doing) || a.path.localeCompare(b.path))
		.map(({ path, due, doing }) => ({
			title: path.split('/').at(-1)!.slice(0, -3),
			project: projectOf(path),
			href: 'obsidian://open?vault=Vault&file=' + encodeURIComponent(path),
			due: due === today ? 'Today' : due,
			overdue: overdue(due),
			doing
		}));
}
