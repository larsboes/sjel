/** What the search and the filters of Explore let through. Every view asks here, so all of them show the same records. */
import { categoryOf } from './graph.js';
import { SOURCES, sourceOf } from './relations.js';
import type { ExploreLink, ExploreNode } from './types.js';

export const EVERY_SOURCE = (1 << SOURCES.length) - 1;
export type Filter = {
	/** The kinds that somebody hid, as `categoryOf` names them. */
	hidden: ReadonlySet<string>;
	/** One bit for each of the `SOURCES` whose links count. */
	sources: number;
	linkedOnly: boolean;
};
export function filtered(nodes: ExploreNode[], links: ExploreLink[], { hidden, sources, linkedOnly }: Filter): { shown: Set<string>; links: ExploreLink[] } {
	const allowed = new Set(nodes.filter((n) => !hidden.has(categoryOf(n.kind))).map((n) => n.id));
	const kept = links.filter((l) => allowed.has(l.from) && allowed.has(l.to) && sources & (1 << SOURCES.indexOf(sourceOf(l))));
	return { shown: linkedOnly ? new Set(kept.flatMap((l) => [l.from, l.to])) : allowed, links: kept };
}

/** The records with every word of the text, the best names first. */
export function search(nodes: ExploreNode[], text: string): ExploreNode[] {
	const words = text.toLowerCase().split(/\s+/).filter(Boolean);
	if (!words.length) return [];
	const rank = (label: string) => (label.startsWith(words[0]!) ? 0 : words.every((w) => label.includes(w)) ? 1 : 2);
	return nodes
		.filter((n) => {
			const content = [n.label, n.detail, n.kind, n.status, n.group].join(' ').toLowerCase();
			return words.every((word) => content.includes(word));
		})
		.map((n) => ({ n, rank: rank(n.label.toLowerCase()) }))
		.sort((a, b) => a.rank - b.rank || a.n.label.localeCompare(b.n.label))
		.map(({ n }) => n);
}
