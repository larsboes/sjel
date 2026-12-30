import { located } from './geo.js';
import { other } from './relations.js';
import type { ExploreNode, ExploreLink } from './types.js';

/** Map membership depends on recorded links, never on a matching name or a past date. */
export function journey(nodes: ExploreNode[], links: ExploreLink[], route: string, year: string, layer: string, day: string) {
	const journeys = nodes.filter((n) => n.kind === 'trip' || n.kind === 'film');
	const years = [
		...new Set(
			journeys
				.flatMap((n) => [n.start, n.end])
				.filter(Boolean)
				.map((s) => s!.slice(0, 4))
		)
	]
		.sort()
		.reverse();
	const matching = journeys.filter(
		(n) => !year || (n.start && n.start.slice(0, 4) <= year && (n.end ?? n.start).slice(0, 4) >= year)
	);
	const selected = matching.find((n) => n.id === route);
	const ids = new Set((selected ? [selected] : matching).map((n) => n.id));
	// A film can span trips. Show a numbered itinerary only when its owner is unambiguous.
	if (selected?.kind === 'film') {
		const trips = links.filter(
			(e) => e.from === selected.id && e.relation === 'film' && !e.inferred && e.to.startsWith('trip:')
		);
		if (trips.length === 1) ids.add(trips[0]!.to);
	}
	if (selected?.kind === 'trip' && !day) {
		for (const e of links) if (e.to === selected.id && e.relation === 'film' && !e.inferred) ids.add(e.from);
	}
	const dates = new Set<string>(),
		stops = new Map<string, ExploreLink[]>(),
		included = new Set<string>();
	for (const e of links) {
		if (layer === 'meeting' && e.relation === 'meeting') included.add(e.to);
		if (!ids.has(e.from)) continue;
		if (e.day && e.relation === 'stop') dates.add(e.day);
		if (day && day !== e.day) continue;
		if (layer && e.relation !== layer) continue;
		if (e.relation === 'stop') {
			const list = stops.get(e.to) ?? [];
			list.push(e);
			stops.set(e.to, list);
		}
		if (['stop', 'saved', 'visit', 'film', 'footage', 'alternative'].includes(e.relation)) included.add(e.to);
	}
	const places = nodes.filter(located).filter((n) => {
		if (layer === 'places') return n.kind === 'place';
		return route || year || layer ? included.has(n.id) : true;
	});
	const line = selected
		? places
				.flatMap((point) => (stops.get(point.id) ?? []).map((e) => ({ point, order: e.order! })))
				.sort((a, b) => a.order - b.order)
		: [];
	return { years, matching, dates: [...dates].sort(), places, line };
}

export const neighbours = (links: ExploreLink[], id: string) =>
	links.filter((e) => e.from === id || e.to === id).map((e) => ({ edge: e, id: other(e, id) }));

/** Suggestions are shown only for review. They never enter a path, a map or an export as facts. */
export function suggestions(node: ExploreNode, nodes: ExploreNode[], links: ExploreLink[]) {
	if (node.kind !== 'film' && node.kind !== 'trip') return [];
	const linked = new Set(neighbours(links, node.id).map((n) => n.id));
	const adjacency = new Map<string, Set<string>>();
	for (const e of links) {
		if (!['near', 'stop', 'footage'].includes(e.relation)) continue;
		const set = adjacency.get(e.from) ?? new Set<string>();
		set.add(e.to);
		adjacency.set(e.from, set);
	}
	const title = (n: ExploreNode) => n.label.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
	const contains = (a: string, b: string) => b.length >= 4 && (' ' + a + ' ').includes(' ' + b + ' ');
	return nodes.flatMap((n) => {
		if (n.kind !== (node.kind === 'film' ? 'trip' : 'film') || linked.has(n.id)) return [];
		const [film, trip] = node.kind === 'film' ? [node, n] : [n, node];
		if (trip.status === 'cancelled') return [];
		const reasons = [];
		if (film.start && trip.start) {
			if (trip.start.slice(0, 7) > film.start || (trip.end ?? trip.start).slice(0, 7) < film.start) return [];
			reasons.push('Same month');
		}
		if (contains(title(film), title(trip)) || contains(title(trip), title(film))) reasons.push('Similar title');
		const stops = adjacency.get(trip.id);
		if (stops && [...(adjacency.get(film.id) ?? [])].some(area =>
			[...(adjacency.get(area) ?? [])].some(id => stops.has(id)))) reasons.push('Footage near a stop');
		return reasons.length ? [{ node: n, reason: reasons.join(' · ') }] : [];
	});
}
