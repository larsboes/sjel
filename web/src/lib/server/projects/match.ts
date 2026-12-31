/**
 * Which repositories belong to a project, which projects are a part of one repository, and which projects and tasks belong
 * to a client. A project can name its repository. Otherwise the names and the folders say it. A match that is not certain
 * is no match.
 */
import { clientOf, isCollection } from '#lib/explore/folders.js';
import { key } from '../../../routes/api/projects/projects.js';
import { nameOf, tasksOf, type Project } from '../overview/notes.js';
import type { OpenTask } from '../overview/tasks.js';

/** `names` are the paths of the repositories below ~/Developer, and `groups` is what the Mac says about them. */
export type Repositories = { names: string[]; groups: Record<string, string> };

const isIn = (path: string, folder: string) => path === folder || path.startsWith(`${folder}/`);
const same = (a: string, b: string) => key(a) !== '' && key(a) === key(b);

/** The folders around a note. The folder that has its name belongs to the note itself. */
function around(id: string): string[] {
	const folders = id.split('/').slice(0, -1);
	return folders.at(-1) === nameOf(id) ? folders.slice(0, -1) : folders;
}

/**
 * Finds the one repository, or the one folder of repositories, with one of the `labels`. `parents` are the folders
 * around the note. When a folder of repositories has the name of one, a repository in it wins. In the notes of one
 * client, a repository of somebody else never counts.
 */
function finder({ names, groups }: Repositories) {
	const paths = [...new Set(names.flatMap((name) => name.split('/').map((_, i, parts) => parts.slice(0, i + 1).join('/'))))].filter((path) => !isCollection(path));
	const named = (label: string) => paths.filter((path) => same(nameOf(path), label));
	const isClient = (folder: string) => names.some((name) => isIn(name, folder) && clientOf(name, groups));
	return (labels: string[], parents: string[]): string | null => {
		const exact = labels.find((label) => label.includes('/') && names.includes(label));
		if (exact) return exact;
		const all = [...new Set(labels.flatMap(named))];
		const found = all.filter((path) => !all.some((outer) => outer !== path && isIn(path, outer)));
		const folders = parents.flatMap(named);
		const near = found.filter((path) => folders.some((folder) => isIn(path, folder)));
		const left = near.length || folders.some(isClient) ? near : found;
		return left.length === 1 ? left[0]! : null;
	};
}

export type Client = {
	name: string;
	repositories: string[];
	/** The open projects. */
	projects: Project[];
	/** The repositories that have no project of their own. The main project of the client does not count. */
	alone: string[];
	tasks: OpenTask[];
};

export function match(projects: Project[], known: Repositories) {
	const { names, groups } = known;
	const find = finder(known);
	const isKnown = ({ repository }: Project) => names.includes(repository);
	const claims = Map.groupBy(projects, (project) => {
		const { id, name, hasNote, repository } = project;
		if (isKnown(project)) return repository;
		return hasNote ? find([name, nameOf(id)], around(id)) : find([name], []);
	});
	/**
	 * The project of each path. A closed project steps back for an open one, and two open ones leave it to neither.
	 * A project that only names the repository steps back for the one that has its name.
	 */
	const owners = new Map<string, Project>();
	for (const [path, all] of claims) {
		const open = all.filter(({ closed }) => !closed);
		const left = open.length ? open : all;
		const named = left.filter((project) => !isKnown(project));
		const [first, second] = named.length ? named : left;
		if (path && first && !second) owners.set(path, first);
	}
	const paths = new Map([...owners].map(([path, { id }]) => [id, path]));
	const repositoriesOf = ({ id }: Project): string[] => {
		const path = paths.get(id);
		return path === undefined ? [] : names.filter((name) => isIn(name, path)).sort((a, b) => a.localeCompare(b, 'en'));
	};
	/** The repository that a project shares with others: the one that it names, or the closest folder around its note with the name of one. */
	const partOf = (project: Project): string | null => {
		if (paths.has(project.id)) return null;
		if (isKnown(project)) return project.repository;
		const folders = project.hasNote ? around(project.id).reverse() : [];
		return folders.map((folder) => find([folder], [])).find((path) => path !== null && names.includes(path)) ?? null;
	};
	/** The closest project around a repository. */
	const ownerPath = (repository: string) => [...owners.keys()].filter((path) => isIn(repository, path)).sort((a, b) => b.length - a.length)[0];

	const clientNames = [...new Set(names.flatMap((name) => clientOf(name, groups) ?? []))].sort((a, b) => a.localeCompare(b, 'en'));
	/** The client whose repositories these are, or whose name a folder around the note has. */
	const clientFor = (repositories: string[], folders: string[]): string | null => {
		const found = new Set(repositories.length ? repositories.map((name) => clientOf(name, groups)) : clientNames.filter((client) => folders.some((folder) => same(folder, client))));
		return found.size === 1 ? [...found][0]! : null;
	};
	const clientOfProject = (project: Project) => {
		const part = partOf(project);
		return clientFor(part === null ? repositoriesOf(project) : [part], project.hasNote ? around(project.id) : []);
	};

	function client(name: string, tasks: OpenTask[]): Client | null {
		const repositories = names.filter((one) => clientOf(one, groups) === name).sort((a, b) => a.localeCompare(b, 'en'));
		if (!repositories.length) return null;
		const mine = projects.filter((project) => !project.closed && clientOfProject(project) === name);
		const alone = repositories.filter((one) => {
			const path = ownerPath(one);
			return path === undefined || (path !== one && nameOf(path) === name);
		});
		const others = projects.filter((project) => !project.closed && !mine.includes(project));
		const owned = new Set(projects.flatMap((project) => tasksOf(project, tasks)));
		const own = new Set([
			// A task of the app has only the name of its project, and a project of somebody else can have the same name.
			...mine.flatMap((project) => tasksOf(project, tasks)).filter((task) => task.folder !== null || !others.some((project) => project.name === task.project)),
			// A task can name a repository that no project has.
			...tasks.filter((task) => {
				if (owned.has(task)) return false;
				const folders = task.folder?.split('/').slice(0, -1) ?? [];
				const path = find([task.project], folders);
				return clientFor(path === null ? [] : names.filter((one) => isIn(one, path)), folders) === name;
			})
		]);
		return { name, repositories, projects: mine, alone, tasks: [...own] };
	}

	return {
		repositoriesOf,
		partOf,
		/** The open projects of one repository: its own first, then the ones that are a part of it. */
		projectsIn: (repository: string): Project[] => {
			const own = owners.get(repository);
			return [...(own && !own.closed ? [own] : []), ...projects.filter((project) => !project.closed && partOf(project) === repository)];
		},
		projectOf: (repository: string): Project | null => owners.get(ownerPath(repository) ?? '') ?? null,
		clientOfProject,
		clients: clientNames,
		client
	};
}
