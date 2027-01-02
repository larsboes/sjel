import type { Database } from 'bun:sqlite';
import type { ExploreData, ExploreLink, ExploreNode } from '#lib/explore/types.js';
import { repository } from '../../../routes/api/projects/projects.js';
import type { SnapshotStore } from '../overview/snapshots.js';
import { loadAll } from '../overview/views.js';
import { openProjects } from '../projects/all.js';

const PROJECT = 'project:';
/**
 * What joins the records of life with the technology: explicit project repository links,
 * unambiguous folder matches for unrecorded vault projects, and the open tasks of the vault.
 * `same` leads from the name of a project in a task or a note to its repository, or to its note when it has none.
 */
export function bridge(life: ExploreData, technology: ExploreData, snapshots: SnapshotStore, db?: Database) {
	const names = ({ nodes }: ExploreData) => nodes.filter((n) => n.kind === 'project').map((n) => n.id.slice(PROJECT.length));
	const repositories = names(technology);
	const repoSet = new Set(repositories);
	const notes = names(life).filter((name) => name.includes('/'));
	const all = loadAll(snapshots);
	const nodes: ExploreNode[] = [];
	const links: ExploreLink[] = [];
	const projects = new Set(names(life));
	for (const { path, title, project, href, due, doing, record } of all.tasks?.tasks ?? []) {
		if (record) continue;
		const id = 'task:note:' + path;
		nodes.push({ id, kind: 'task', label: title, detail: [doing ? 'In progress' : 'Open', due ?? ''].filter(Boolean).join(' · '), href });
		links.push({ from: id, to: PROJECT + project, relation: 'project', label: 'Part of', source: 'Vault note' });
		if (!projects.has(project)) nodes.push({ id: PROJECT + project, kind: 'project', label: project, detail: 'Project of the vault' });
		projects.add(project);
	}
	const same: Record<string, string> = {};
	const explicit = new Set<string>();
	const unlinked = new Set<string>();
	if (db) {
		for (const project of openProjects(db, all.notes?.notes ?? [])) {
			if (!project.stored) continue;
			const keys = [...new Set([project.hasNote ? project.id : project.name, project.name])];
			if (project.repository && repoSet.has(project.repository)) {
				for (const name of keys) {
					if (name !== project.repository) same[PROJECT + name] = PROJECT + project.repository;
					explicit.add(name);
				}
			} else if (!project.repository) {
				// A project record with no repository chosen must not join a repository by name alone.
				for (const name of keys) unlinked.add(name);
			}
		}
	}
	for (const name of projects) {
		if (explicit.has(name) || unlinked.has(name)) continue;
		const folder = name.split('/').at(-1)!;
		const found = repository(folder, repositories) ?? repository(folder, notes);
		if (found && found !== name) same[PROJECT + name] = PROJECT + found;
	}
	return { same, nodes, links };
}
