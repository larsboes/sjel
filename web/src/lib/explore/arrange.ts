/** How the graph and the list of the technology put the records together: by kind, by the area of a tool, or by the folder of the projects. */
import { folderRank } from './folders.js';
import { categoryOf } from './graph.js';
import { PACKAGES, survey } from './reach.js';
import type { ExploreLink, ExploreNode } from './types.js';

export const ARRANGEMENTS = ['kind', 'area', 'folder'] as const;
export type Arrangement = (typeof ARRANGEMENTS)[number];
/** The kinds that the technology view leaves out at the start. The filter brings them back. */
export const ASIDE: ReadonlySet<string> = new Set(['Devices', 'Findings']);

/** The soft area where a record stands, and the smaller group inside of it. */
export type Region = { title: string; part: string };
const SHARED = 'Shared tools';
const UNUSED = 'Not in a project';

/** Nothing for `kind`, because the graph does that by itself. */
export function arrange(nodes: ExploreNode[], links: ExploreLink[], by: Arrangement): Map<string, Region> | undefined {
	if (by === 'kind') return undefined;
	const s = survey(nodes, links);
	const ends = (id: string, side: 'from' | 'to', relation: string) =>
		(s[side === 'from' ? 'to' : 'from'].get(id) ?? []).filter((l) => l.relation === relation).flatMap((l) => s.byId.get(l[side]) ?? []);
	const place = (n: ExploreNode): Region => {
		const category = categoryOf(n.kind);
		if (n.kind === 'project') return by === 'area' ? { title: category, part: n.group ?? '' } : { title: n.group ?? category, part: '' };
		if (n.kind !== 'technology' && n.kind !== 'package') return { title: category, part: '' };
		if (by === 'area') {
			const area = n.kind === 'technology' ? n : ends(n.id, 'from', 'includes')[0];
			return area?.group ? { title: area.group, part: '' } : { title: PACKAGES, part: n.group ?? '' };
		}
		const folders = new Set(ends(n.id, 'from', 'uses').filter((user) => user.kind === 'project').map((user) => user.group ?? ''));
		// Without groups inside, because the name of the folder counts here and the colour says the kind.
		return { title: folders.size === 1 ? [...folders][0]! : folders.size ? SHARED : UNUSED, part: '' };
	};
	return new Map(nodes.map((n) => [n.id, place(n)]));
}

const FIRST = ['Projects', 'Templates'];
const LAST = [SHARED, PACKAGES, UNUSED, 'Devices', 'Findings'];
/** The records of a list under the names of their areas, projects first. */
export function sections(nodes: ExploreNode[], regions: ReadonlyMap<string, Region>): { title: string; nodes: ExploreNode[] }[] {
	const rank = (title: string) => (FIRST.includes(title) ? FIRST.indexOf(title) - 2 : LAST.includes(title) ? 100 + LAST.indexOf(title) : folderRank(title));
	return [...Map.groupBy(nodes, (n) => regions.get(n.id)?.title ?? '')]
		.map(([title, list]) => ({ title, nodes: list }))
		.sort((a, b) => rank(a.title) - rank(b.title) || a.title.localeCompare(b.title));
}
