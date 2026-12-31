/** The folders below ~/Developer, as the owner says them. Another folder keeps its name. */
const FOLDERS: Record<string, string> = {
	own: 'My projects',
	clients: 'Client work',
	collab: 'With others',
	forks: 'Forks'
};
const OTHER = 'Other projects';
/** The group of the projects for clients. */
export const CLIENTS = FOLDERS.clients!;
/** A folder that only sorts projects, such as `own`. It is never a project or a client itself. */
export const isCollection = (path: string): boolean => Object.hasOwn(FOLDERS, path.toLowerCase());
/** The groups of the Mac (`FOLDER_GROUPS` in security/projects_overview.py). A group from its settings keeps its name. */
const GROUPS: Record<string, string> = {
	'Personal & Home': FOLDERS.own!,
	'Sjel & Tools': FOLDERS.own!,
	Clients: FOLDERS.clients!,
	Collaboration: FOLDERS.collab!,
	Forks: FOLDERS.forks!,
	Other: OTHER
};
const ORDER = [...Object.values(FOLDERS), OTHER];
/** What stands after the folders with a name of their own. */
const LAST = ['Templates', 'Devices'];

/** `groups` is what the Mac says. Without it, the first folder decides. */
export function folderOf(name: string, groups: Record<string, string> = {}): string {
	const group = [name, name.split('/')[0]! + '/'].filter((key) => Object.hasOwn(groups, key)).map((key) => groups[key]!)[0];
	if (group) return Object.hasOwn(GROUPS, group) ? GROUPS[group]! : group;
	const folder = name.includes('/') ? name.split('/')[0]! : '';
	if (!folder) return OTHER;
	return Object.hasOwn(FOLDERS, folder) ? FOLDERS[folder]! : folder.charAt(0).toUpperCase() + folder.slice(1);
}
/** The order in which every page shows the groups of projects. */
export const folderRank = (title: string): number =>
	ORDER.includes(title) ? ORDER.indexOf(title) : LAST.includes(title) ? 90 + LAST.indexOf(title) : 50;

/** The client of a project in the group `CLIENTS`: the first folder of its path, without the folder for all clients. */
export function clientIn(name: string): string {
	const [first, second] = name.split('/');
	return second && isCollection(first!) ? second : first!;
}
/** Null when the project is no client work. */
export const clientOf = (name: string, groups?: Record<string, string>): string | null => (folderOf(name, groups) === CLIENTS ? clientIn(name) : null);
export const clientPage = (client: string) => `/projects/client/${encodeURIComponent(client)}`;
