import type { ExploreData, ExploreLink, ExploreNode } from './types.js';

export const SCOPES = ['Life', 'Technology', 'All'] as const;
export type Scope = (typeof SCOPES)[number];
/** What the server found out about both graphs. `same` leads from one name of a project to the other. */
export type Bridge = { same: Record<string, string>; nodes: ExploreNode[]; links: ExploreLink[] };

/** One graph of both. A project that both know is one record, so a path leads from a finding to a goal. */
export function join(life: ExploreData, technology: ExploreData, { same, nodes: more, links: extra }: Bridge, scope: Scope): { nodes: ExploreNode[]; links: ExploreLink[] } {
	const to = (id: string) => same[id] ?? id;
	const all = new Map<string, ExploreNode>();
	const members = new Set<string>();
	// The first one that knows a record describes it. A repository says more than the name in a task.
	const add = (nodes: ExploreNode[], shown: boolean) => {
		for (const n of nodes) {
			const id = to(n.id);
			if (id === n.id && !all.has(id)) all.set(id, n);
			if (shown) members.add(id);
		}
	};
	add(technology.nodes, scope !== 'Life');
	add(life.nodes, scope !== 'Technology');
	add(more, scope !== 'Technology');
	const seen = new Set<string>();
	const links = [...life.links, ...extra, ...technology.links].flatMap((link) => {
		const found = { ...link, from: to(link.from), to: to(link.to) };
		const key = [found.from, found.to, found.relation, found.order, found.day].join('\n');
		if (found.from === found.to || !members.has(found.from) || !members.has(found.to) || seen.has(key)) return [];
		seen.add(key);
		return [found];
	});
	return { nodes: [...all.values()].filter((n) => members.has(n.id)), links };
}
