import { located } from './geo.js';
import { other } from './relations.js';
import type { ExploreNode, ExploreLink } from './types.js';

/** Only scheduled stops have an order. Approximate destinations fill gaps in map coverage. */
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
	const pins = new Set(nodes.filter(located).map((n) => n.id));
	const specific = new Set(
		links.filter((e) => ['stop', 'footage', 'mapArea'].includes(e.relation) && pins.has(e.to)).map((e) => e.from)
	);
	for (const e of links) {
		if (layer === 'meeting' && e.relation === 'meeting') included.add(e.to);
		if (!ids.has(e.from)) continue;
		if (e.day && e.relation === 'stop') dates.add(e.day);
		if (day && day !== e.day) continue;
		if (e.relation === 'destination' && !layer && specific.has(e.from)) continue;
		if (layer && e.relation !== layer && !(layer === 'footage' && e.relation === 'mapArea')) continue;
		if (e.relation === 'stop') {
			const list = stops.get(e.to) ?? [];
			list.push(e);
			stops.set(e.to, list);
		}
		if (
			[
				'stop',
				'saved',
				'savedPlace',
				'visit',
				'film',
				'footage',
				'mapArea',
				'destination',
				'mentions',
				'alternative'
			].includes(e.relation)
		)
			included.add(e.to);
	}
	const places = nodes.filter(located).filter((n) => {
		if (!route && !year && !layer && n.kind === 'destination' && !included.has(n.id)) return false;
		if (layer === 'places') return n.kind === 'place';
		if (layer === 'events') return n.kind === 'event' && n.status !== 'not';
		if (layer === 'people') return n.kind === 'person';
		if (layer === 'hosts') return n.kind === 'person' && (n.status === 'yes' || n.status === 'ask');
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
