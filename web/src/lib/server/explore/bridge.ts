import type { ExploreData, ExploreLink, ExploreNode } from '#lib/explore/types.js';
import { repository } from '../../../routes/api/projects/projects.js';
import type { SnapshotStore } from '../overview/snapshots.js';
import { loadAll } from '../overview/views.js';

const PROJECT = 'project:';
/**
 * What joins the records of life with the technology: the projects that both name, and the open tasks of the vault.
 * `same` leads from the name of a project in a task or a note to its repository, or to its note when it has none.
 */
export function bridge(life: ExploreData, technology: ExploreData, snapshots: SnapshotStore) {
	const names = ({ nodes }: ExploreData) => nodes.filter((n) => n.kind === 'project').map((n) => n.id.slice(PROJECT.length));
	const repositories = names(technology);
	const notes = names(life).filter((name) => name.includes('/'));
	const nodes: ExploreNode[] = [];
	const links: ExploreLink[] = [];
	const projects = new Set(names(life));
	for (const { path, title, project, href, due, doing, record } of loadAll(snapshots).tasks?.tasks ?? []) {
		if (record) continue;
		const id = 'task:note:' + path;
		nodes.push({ id, kind: 'task', label: title, detail: [doing ? 'In progress' : 'Open', due ?? ''].filter(Boolean).join(' · '), href });
		links.push({ from: id, to: PROJECT + project, relation: 'project', label: 'Part of', source: 'Vault note' });
		if (!projects.has(project)) nodes.push({ id: PROJECT + project, kind: 'project', label: project, detail: 'Project of the vault' });
		projects.add(project);
	}
	const same: Record<string, string> = {};
	for (const name of projects) {
		const folder = name.split('/').at(-1)!;
		const found = repository(folder, repositories) ?? repository(folder, notes);
		if (found && found !== name) same[PROJECT + name] = PROJECT + found;
	}
	return { same, nodes, links };
}
