import { blocksOf, spansOf, type Resolve } from '#lib/note/note.js';
import { integer, nullable, object, ShapeError, text, type Of } from '../shape.js';
import { priorities, type task } from './tasks.js';

/** The note of an open project. `id` is its path, such as `Projects/Home/Garden/Garden`. */
const shape = object({ id: text, vault: text, status: text, priority: nullable(integer), next: text, summary: text, body: text });
export type Note = Of<typeof shape>;
export function note(value: unknown, path: string): Note {
	const found = shape(value, path);
	const parts = found.id.split('/');
	if (parts.length < 2 || parts.some((part) => !part || part.startsWith('.') || part === 'Credentials'))
		throw new ShapeError(`${path} is not a project note.`);
	return found;
}
type Task = ReturnType<typeof task>;

const nameOf = (id: string) => id.split('/').at(-1)!;
/** A note with the name of its folder is the main note of that folder, which can also hold `Tasks` and other projects. */
const folderOf = (id: string) => (id.split('/').at(-2) === nameOf(id) ? id.slice(0, id.lastIndexOf('/')) : null);
/** A main note comes before the notes in its folder. */
const place = ({ id }: Note) => folderOf(id) ?? id;
export const notePage = (id: string) => `/projects/plan/${id.split('/').map(encodeURIComponent).join('/')}`;
const inVault = (vault: string, file: string) => `obsidian://open?vault=${encodeURIComponent(vault)}&file=${encodeURIComponent(file)}`;

const tasksOf = (id: string, tasks: Task[]) => {
	const folder = folderOf(id);
	return folder ? tasks.filter((t) => t.path.startsWith(`${folder}/Tasks/`)) : [];
};

function row(found: Note, tasks: Task[], now: number) {
	const own = priorities(tasksOf(found.id, tasks), now);
	return {
		name: nameOf(found.id),
		href: notePage(found.id),
		status: found.status,
		next: spansOf(found.next, () => null).map((span) => span.text).join(''),
		tasks: own.length,
		overdue: own.filter((t) => t.overdue).length
	};
}
export type NoteRow = ReturnType<typeof row>;

/** The projects by their outer folder, the most important group first. In a group, the main note leads. */
export function noteGroups(notes: Note[], tasks: Task[], now: number) {
	const groups = Map.groupBy(notes, ({ id }) => (id.split('/').length > 2 ? id.split('/').slice(0, 2).join('/') : id.split('/')[0]!));
	return [...groups]
		.map(([folder, members]) => {
			const main = members.find((n) => folderOf(n.id) === folder);
			const rank = (n: Note) => n.priority ?? main?.priority ?? 3;
			const rest = members.filter((n) => n !== main).sort((a, b) => rank(a) - rank(b) || place(a).localeCompare(place(b), 'en'));
			const rows = (list: Note[]) => list.map((n) => row(n, tasks, now));
			return {
				name: nameOf(folder),
				rank: Math.min(...members.filter((n) => n.status === 'active').map(rank), 4),
				main: main ? row(main, tasks, now) : null,
				active: rows(rest.filter((n) => n.status === 'active')),
				later: rows(rest.filter((n) => n.status !== 'active'))
			};
		})
		.sort((a, b) => a.rank - b.rank || a.name.localeCompare(b.name, 'en'));
}

/** What only Obsidian can show, and the title, which the page has already. */
const readable = (body: string) =>
	body
		.replace(/^(```|~~~)(?:dataview|dataviewjs|base|button)\b[\s\S]*?^\1[ \t]*$/gm, '')
		.replace(/<!--[\s\S]*?-->|%%[\s\S]*?%%/g, '')
		.replace(/^\s*# .*\n?/, '');

/** A link to another project opens it here. One to another note of the vault opens Obsidian, and any other stays text. */
function resolver(from: Note, notes: Note[]): Resolve {
	return (target) => {
		if (/^obsidian:\/\//.test(target)) return target;
		if (/^[a-z][a-z\d+.-]*:/i.test(target)) return null;
		let path: string;
		try {
			path = decodeURIComponent(target.split('#')[0]!).replace(/\.md$/, '').normalize('NFC');
		} catch {
			return null;
		}
		if (!path) return null;
		const known = notes.find((n) => n.id === path) ?? notes.find((n) => n.vault === from.vault && nameOf(n.id) === nameOf(path));
		if (known) return notePage(known.id);
		return from.vault && !path.startsWith('.') ? inVault(from.vault, path) : null;
	};
}

export function notePlan(notes: Note[], tasks: Task[], id: string, now: number) {
	const found = notes.find((n) => n.id === id);
	if (!found) return null;
	const folder = folderOf(id);
	const resolve = resolver(found, notes);
	return {
		...row(found, tasks, now),
		summary: found.summary,
		next: spansOf(found.next, resolve),
		tasks: priorities(tasksOf(id, tasks), now),
		inside: folder ? notes.filter((n) => n !== found && n.id.startsWith(`${folder}/`)).map((n) => row(n, tasks, now)).sort((a, b) => a.name.localeCompare(b.name, 'en')) : [],
		blocks: blocksOf(readable(found.body), resolve),
		obsidian: found.vault ? inVault(found.vault, id) : ''
	};
}
