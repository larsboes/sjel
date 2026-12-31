/** The folders below ~/Developer, as the owner says them. Another folder keeps its name. */
const FOLDERS: Record<string, string> = {
	own: 'My projects',
	clients: 'Client work',
	collab: 'With others',
	forks: 'Forks'
};
const OTHER = 'Other projects';
const ORDER = [...Object.values(FOLDERS), OTHER];
/** What stands after the folders with a name of their own. */
const LAST = ['Templates', 'Devices'];

export function folderOf(name: string): string {
	const folder = name.includes('/') ? name.split('/')[0]! : '';
	if (!folder) return OTHER;
	return Object.hasOwn(FOLDERS, folder) ? FOLDERS[folder]! : folder.charAt(0).toUpperCase() + folder.slice(1);
}
/** The order in which every page shows the groups of projects. */
export const folderRank = (title: string): number =>
	ORDER.includes(title) ? ORDER.indexOf(title) : LAST.includes(title) ? 90 + LAST.indexOf(title) : 50;
