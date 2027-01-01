import { blocksOf, spansOf, type Resolve } from '#lib/note/note.js';
import type { SharedRecord } from '../records/store.js';
import { integer, nullable, object, optional, ShapeError, text, type Of } from '../shape.js';
import { priorities, type OpenTask as Task } from './tasks.js';

/** The note of an open project. `id` is its path, such as `Projects/Home/Garden/Garden`. `record` is the ID of its record. */
const shape = object({ id: text, record: optional(text, ''), vault: text, status: text, priority: nullable(integer), next: text, summary: text, body: text });
export type Note = Of<typeof shape>;
export function note(value: unknown, path: string): Note {
	const found = shape(value, path);
	const parts = found.id.split('/');
	if (parts.length < 2 || parts.some((part) => !part || part.startsWith('.') || part === 'Credentials'))
		throw new ShapeError(`${path} is not a project note.`);
	return found;
}

export const nameOf = (id: string) => id.split('/').at(-1)!;
/** A note with the name of its folder is the main note of that folder, which can also hold `Tasks` and other projects. */
const folderOf = (id: string) => (id.split('/').at(-2) === nameOf(id) ? id.slice(0, id.lastIndexOf('/')) : null);
/** A main note comes before the notes in its folder. */
const place = ({ id, name, hasNote }: Project) => folderOf(id) ?? (hasNote ? id : name);
export const notePage = (id: string) => `/projects/plan/${id.split('/').map(encodeURIComponent).join('/')}`;

/** A project from its note, its record or both. `projects/all.ts` puts them together. */
export type Project = Note & {
	name: string;
	/** A record keeps its address when its note moves. */
	href: string;
	hasNote: boolean;
	closed: boolean;
	due: string;
	/** The ID of a goal. */
	goal: string;
	/** The path of a repository below ~/Developer that the owner chose. */
	repository: string;
	stored: SharedRecord | null;
};
/** The group of the projects that are only records. */
export const WITHOUT_NOTE = 'Without a note';
export const projectOf = (note: Note): Project => ({
	...note, name: nameOf(note.id), href: notePage(note.record || note.id), hasNote: true, closed: false, due: '', goal: '', repository: '', stored: null
});
export const inVault = (vault: string, file: string) => `obsidian://open?vault=${encodeURIComponent(vault)}&file=${encodeURIComponent(file)}`;

export const tasksOf = ({ id, name }: Project, tasks: Task[]) => {
	const folder = folderOf(id);
	return tasks.filter((t) => (t.folder === null ? t.project === name : t.folder === folder));
};

export function row(found: Project, tasks: Task[], now: number) {
	const own = priorities(tasksOf(found, tasks), now);
	return {
		name: found.name,
		href: found.href,
		status: found.status,
		next: spansOf(found.next, () => null).map((span) => span.text).join(''),
		tasks: own.length,
		overdue: own.filter((t) => t.overdue).length
	};
}
export type NoteRow = ReturnType<typeof row>;

/** The projects of one client or one repository: what is next comes first, and what waits comes last. */
export const planRows = (projects: Project[], tasks: Task[], pictures: Record<string, string>, now: number) =>
	projects
		.map((project) => ({ ...row(project, tasks, now), priority: project.priority ?? 3, picture: pictures[project.href] ?? '' }))
		.sort((a, b) => Number(b.status === 'active') - Number(a.status === 'active') || Number(!a.next) - Number(!b.next) || a.priority - b.priority || a.name.localeCompare(b.name, 'en'));

/** The projects by their outer folder, the most important group first. In a group, the main note leads. */
export function noteGroups(notes: Project[], tasks: Task[], now: number) {
	const groups = Map.groupBy(notes, ({ id }) => (id.split('/').length > 2 ? id.split('/').slice(0, 2).join('/') : id.split('/')[0]!));
	return [...groups]
		.map(([folder, members]) => {
			const main = members.find((n) => folderOf(n.id) === folder);
			const rank = (n: Project) => n.priority ?? main?.priority ?? 3;
			const rest = members.filter((n) => n !== main).sort((a, b) => rank(a) - rank(b) || place(a).localeCompare(place(b), 'en'));
			const rows = (list: Project[]) => list.map((n) => row(n, tasks, now));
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
export const readable = (body: string) =>
	body
		.replace(/^(```|~~~)(?:dataview|dataviewjs|base|button)\b[\s\S]*?^\1[ \t]*$/gm, '')
		.replace(/<!--[\s\S]*?-->|%%[\s\S]*?%%/g, '')
		.replace(/^\s*# .*\n?/, '');

/** A link to another project opens it here. One to another note of the vault opens Obsidian, and any other stays text. */
export function resolver(vault: string, notes: Pick<Project, 'id' | 'vault' | 'href'>[]): Resolve {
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
		const known = notes.find((n) => n.id === path) ?? notes.find((n) => n.vault === vault && nameOf(n.id) === nameOf(path));
		if (known) return known.href;
		return vault && !path.startsWith('.') ? inVault(vault, path) : null;
	};
}

export function notePlan(notes: Project[], tasks: Task[], found: Project, now: number) {
	const folder = folderOf(found.id);
	const resolve = resolver(found.vault, notes);
	return {
		...row(found, tasks, now),
		summary: found.summary,
		next: spansOf(found.next, resolve),
		tasks: priorities(tasksOf(found, tasks), now),
		inside: folder ? notes.filter((n) => n.id !== found.id && !n.closed && n.id.startsWith(`${folder}/`)).map((n) => row(n, tasks, now)).sort((a, b) => a.name.localeCompare(b.name, 'en')) : [],
		blocks: blocksOf(readable(found.body), resolve),
		obsidian: found.vault ? inVault(found.vault, found.id) : ''
	};
}
