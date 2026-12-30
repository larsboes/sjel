import type { ExploreNode, ExploreLink, Suggestion } from '#lib/explore/types.js';

export const key = (name: string) =>
	name
		.normalize('NFKD')
		.replace(/\p{M}/gu, '')
		.toLowerCase()
		.replace(/[^\p{L}\p{N}]+/gu, ' ')
		.trim();
const contains = (a: string, b: string) => b.length >= 4 && (' ' + a + ' ').includes(' ' + b + ' ');

/** Return review candidates separately. A title, month or distance never establishes a visit. */
export function proposals(nodes: ExploreNode[], links: ExploreLink[]): Suggestion[] {
	const out: Suggestion[] = [];
	const adjacent = new Map<string, ExploreLink[]>();
	for (const link of links) {
		const group = adjacent.get(link.from) ?? [];
		group.push(link);
		adjacent.set(link.from, group);
	}
	const targets = (id: string, ...kinds: string[]) =>
		(adjacent.get(id) ?? []).filter((e) => kinds.includes(e.relation)).map((e) => e.to);
	const trips = nodes.filter((t) => t.kind === 'trip' && !t.sample && t.status !== 'cancelled');
	const places = nodes.filter((p) => p.kind === 'place');
	for (const film of nodes.filter((n) => n.kind === 'film')) {
		const confirmed = new Set(targets(film.id, 'film'));
		const areas = targets(film.id, 'footage', 'mapArea');
		const cities = new Set([...targets(film.id, 'destination'), ...areas.flatMap((id) => targets(id, 'nearCity'))]);
		const nearby = new Set(areas.flatMap((id) => targets(id, 'near')));
		const title = key(film.label);
		const suggest = (to: string, reasons: string[]) => {
			if (reasons.length && !confirmed.has(to))
				out.push({ from: film.id, to, relation: 'film', reason: reasons.join(' · ') });
		};
		for (const trip of trips) {
			const reasons = [];
			if (film.start && trip.start) {
				if (trip.start.slice(0, 7) > film.start || (trip.end ?? trip.start).slice(0, 7) < film.start) continue;
				reasons.push('Same month');
			}
			const name = key(trip.label);
			if (contains(title, name) || contains(name, title)) reasons.push('Similar title');
			const destinations = targets(trip.id, 'destination');
			const shared = destinations.some((id) => cities.has(id));
			if (shared) reasons.push('Same destination');
			if (targets(trip.id, 'stop', 'visit').some((id) => nearby.has(id))) reasons.push('Film area near a stop');
			if (!shared && destinations.length && cities.size && reasons.length === 1 && reasons[0] === 'Same month') continue;
			suggest(trip.id, reasons);
		}
		for (const place of places) {
			const explicit =
				contains(title, key(place.label)) && !places.some((p) => p.id !== place.id && key(p.label) === key(place.label));
			if (explicit || (nearby.size === 1 && nearby.has(place.id)))
				suggest(
					place.id,
					explicit ? ['Place named in film title'] : ['Only saved place within 10 km of a rounded area centre']
				);
		}
	}
	return out;
}
