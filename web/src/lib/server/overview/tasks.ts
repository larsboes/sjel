import type { Database } from 'bun:sqlite';
import { addDays, isDate, localTime } from '#lib/trips/time.js';
import { ZONE } from '#lib/overview-time.js';
import { isEvery, type Every } from '#lib/tasks/repeat.js';
import { similarTasks } from '#lib/tasks/similar.js';
import { readAllShared, type SharedRecord } from '../records/store.js';
import { flag, integer, nullable, object, ShapeError, text } from '../shape.js';

/** An open task, from a note of the vault or from the app. */
export type OpenTask = {
	path: string;
	title: string;
	project: string;
	/** The project folder in the vault. Null for a task of the app, which names only its project. */
	folder: string | null;
	href: string;
	priority: number;
	due: string | null;
	doing: boolean;
	repeat: Every | null;
	/** The record, which can change here. Null for a note. */
	record: { id: string; revision: string } | null;
};

const row = object({ path: text, priority: integer, doing: flag, due: nullable(text) });
export function task(value: unknown, path: string): OpenTask {
	const item = row(value, path);
	const parts = item.path.split('/');
	if (parts[0] !== 'Projects' || !parts.slice(2, -1).includes('Tasks') || !item.path.endsWith('.md') ||
		parts.some((part) => !part || part.startsWith('.') || part.includes('\\') || part === 'Credentials') ||
		item.priority < 1 || item.priority > 3 || (item.due !== null && !isDate(item.due)))
		throw new ShapeError(`${path} is not a project task.`);
	return {
		...item,
		title: parts.at(-1)!.slice(0, -3),
		project: projectOf(item.path),
		folder: parts.slice(0, parts.indexOf('Tasks', 2)).join('/'),
		href: 'obsidian://open?vault=Vault&file=' + encodeURIComponent(item.path),
		repeat: null,
		record: null
	};
}

/** The folder that holds `Tasks`. A project can be inside another one, such as `Projects/Home/Garden/Tasks`. */
export function projectOf(path: string): string {
	const parts = path.split('/');
	return parts[parts.indexOf('Tasks', 2) - 1]!;
}

const PRIORITIES = ['now', 'soon', 'later'];
export const taskPage = (id: string) => `/tasks/${encodeURIComponent(id)}`;

/** The open tasks of the app. A native app opens the page from outside, so it needs the `origin`. */
export const recordTasks = (db: Database, origin = ''): OpenTask[] =>
	readAllShared(db, 'tasks').flatMap(({ id, name, revision, fields }) => {
		const { status = 'open', project, priority, due, repeat } = fields;
		if (status !== 'open' && status !== 'doing') return [];
		const owner = typeof project === 'string' ? project : '';
		return [{
			path: `${owner}/${name}`, title: name, project: owner, folder: null, href: origin + taskPage(id),
			priority: PRIORITIES.indexOf(String(priority)) + 1 || 3,
			due: isDate(due) ? due : null, doing: status === 'doing', repeat: isEvery(repeat) ? repeat : null, record: { id, revision }
		}];
	});

/** What a task says beside its name, for the owner who sorts: the summary, else the start of its text. */
export function taskWords(records: SharedRecord[]): Record<string, string> {
	const words = ({ fields, text }: SharedRecord) => (typeof fields.summary === 'string' && fields.summary) || text.trim().slice(0, 400);
	return Object.fromEntries(records.map((record) => [record.id, words(record)] as const).filter(([, said]) => said));
}

/** Written down and not decided. Home, Today and the counts leave them out. */
export const ideas = (db: Database) =>
	readAllShared(db, 'tasks').flatMap(({ id, name, revision, fields }) =>
		fields.status === 'idea' ? [{ id, revision, title: name, project: typeof fields.project === 'string' ? fields.project : '', href: taskPage(id) }] : []
	);

/** Finished and cancelled tasks, the last change first. */
export function closedTasks(db: Database, limit: number) {
	return db
		.query<{ id: string; name: string; project: string | null; status: string }, [number]>(
			`select id, name, fields ->> 'project' as project, fields ->> 'status' as status from tasks
			where fields ->> 'status' in ('done', 'cancelled')
			order by (select max(c.id) from record_changes c where c.kind = 'tasks' and c.record_id = tasks.id) desc limit ?`
		)
		.all(limit)
		.map(({ id, name, project, status }) => ({ title: name, project: project ?? '', status, href: taskPage(id) }));
}

/** Match TodayTask.rank: overdue first, then priority, due date, work in progress and path. */
export function priorities(rows: OpenTask[], now: number) {
	const today = localTime(now, ZONE).date;
	const overdue = (due: string | null) => !!due && due < today;
	return [...rows].sort((a, b) => Number(overdue(b.due)) - Number(overdue(a.due)) || a.priority - b.priority ||
		(a.due ?? '9999-12-31').localeCompare(b.due ?? '9999-12-31') || Number(b.doing) - Number(a.doing) || a.path.localeCompare(b.path))
		.map(({ title, project, href, due, doing, repeat, record }) => ({
			title,
			project,
			href,
			due: due === today ? 'Today' : due,
			/** The same day as a date. */
			day: due,
			overdue: overdue(due),
			doing,
			repeat,
			record
		}));
}
export type TaskRow = ReturnType<typeof priorities>[number];

const SOON = 7;
/** The open tasks by what is next: started, due or marked for now, then the next days, then the rest. */
export function byNext(rows: OpenTask[], now: number) {
	const today = localTime(now, ZONE).date;
	const until = (day: string, due: string | null) => !!due && due <= day;
	const groups = Map.groupBy(rows, ({ doing, priority, due }) =>
		doing || priority === 1 || until(today, due) ? 'Now' : priority === 2 || until(addDays(today, SOON), due) ? 'Next' : 'Later'
	);
	return (['Now', 'Next', 'Later'] as const).map((name) => ({ name, tasks: priorities(groups.get(name) ?? [], now) }));
}

/** The open tasks that may be about the same thing, with their names and addresses for a page. */
export function similarLinks(records: SharedRecord[]): Record<string, { title: string; href: string }[]> {
	const names = new Map(records.map(({ id, name }) => [id, name]));
	return Object.fromEntries(Object.entries(similarTasks(records)).map(([id, others]) => [id, others.map((other) => ({ title: names.get(other)!, href: taskPage(other) }))]));
}
