import type { ExploreLink, ExploreNode } from '#lib/explore/types.js';
import { located, type Point } from '#lib/explore/geo.js';
import type { Snapshot } from '../overview/schemas.js';
import { key } from './proposals.js';

type Location = Snapshot<'films'>['destinations'][number];
export type TripText = { names: string[]; notes: string[] };
const radians = Math.PI / 180;
function distance(p: Point, q: { lat: number; lon: number }) {
	const a =
		Math.sin(((p.lat - q.lat) * radians) / 2) ** 2 +
		Math.cos(p.lat * radians) * Math.cos(q.lat * radians) * Math.sin(((p.lon - q.lon) * radians) / 2) ** 2;
	return 12742 * Math.asin(Math.sqrt(Math.min(1, a)));
}
const proximity = (km: number) => (km < 1 ? 'Under 1 km' : 'About ' + Math.round(km) + ' km');
const contains = (text: string, term: string) => term.length >= 4 && (' ' + text + ' ').includes(' ' + term + ' ');

/** Recompute evidence from current records. Only the link and its source label leave the server. */
export function geography(
	nodes: Map<string, ExploreNode>,
	edges: ExploreLink[],
	trips: Map<string, TripText>,
	directory: Location[],
	/** Where people live, by the ID of the person. */
	homes = new Map<string, string>()
) {
	const all = [...nodes.values()];
	const places = all.filter((n) => n.kind === 'place');
	const saved = places.filter(located);
	const locations = directory.filter((d) => Math.abs(d.lat) <= 90 && Math.abs(d.lon) <= 180);
	const cities = locations.filter((d) => d.level === 'city');
	const linked = new Set(edges.map((e) => `${e.from}\0${e.to}`));
	const byCity = new Map<string, Set<string>>();
	for (const e of edges) {
		if (e.relation !== 'city') continue;
		let ids = byCity.get(e.to);
		if (!ids) byCity.set(e.to, (ids = new Set()));
		ids.add(e.from);
	}
	const names = new Map<string, string[]>();
	for (const place of places) {
		const term = key(place.label);
		const list = names.get(term);
		if (list) list.push(place.id);
		else names.set(term, [place.id]);
	}
	function destination(d: Location) {
		const id = 'destination:' + d.id;
		if (!nodes.has(id))
			nodes.set(id, {
				id,
				kind: 'destination',
				label: d.name,
				detail: 'Approximate ' + d.level + ' centre' + (d.country ? ' · ' + d.country : ''),
				lat: d.lat,
				lon: d.lon
			});
		return id;
	}
	// Somebody without a position goes to the centre of the home city, when only one city has that name.
	for (const [id, home] of homes) {
		const person = nodes.get(id)!;
		const name = key(home);
		if (located(person) || !name) continue;
		const place = saved.filter((p) => key(p.label) === name);
		const found = place.length === 1 ? place : cities.filter((d) => key(d.name) === name || d.terms.includes(name));
		if (found.length !== 1) continue;
		Object.assign(person, { lat: found[0]!.lat, lon: found[0]!.lon, detail: [person.detail, 'Lives near here'].filter(Boolean).join(' · ') });
	}
	for (const n of all) {
		if (n.kind === 'city') {
			// Require geographic agreement as well as a name before joining saved records to a city.
			const ids = byCity.get(n.id);
			const cityKey = key(n.label);
			const matches = ids
				? cities.filter(
						(d) =>
							(key(d.name) === cityKey || d.terms.includes(cityKey)) &&
							saved.some((p) => ids.has(p.id) && distance(p, d) < 30)
					)
				: [];
			if (matches.length === 1)
				edges.push({
					from: n.id,
					to: destination(matches[0]!),
					relation: 'nearCity',
					label: 'City on map',
					source: 'Saved city and coordinates'
				});
			continue;
		}
		if (n.kind === 'footage' && located(n)) {
			let best: Location | undefined;
			let nearest = 15;
			for (const d of cities) {
				if (Math.abs(n.lat - d.lat) > 0.15) continue;
				const km = distance(n, d);
				if (km < nearest) {
					nearest = km;
					best = d;
				}
			}
			if (best) {
				n.label = 'Near ' + best.name + ' · ' + n.lat + ', ' + n.lon;
				edges.push({
					from: n.id,
					to: destination(best),
					relation: 'nearCity',
					label: 'Near city centre',
					source: proximity(nearest)
				});
			}
			for (const place of saved) {
				if (Math.abs(place.lat - n.lat) > 0.1) continue;
				const km = distance(n, place);
				if (km <= 10)
					edges.push({ from: n.id, to: place.id, relation: 'near', label: 'Near area centre', source: proximity(km) });
			}
			continue;
		}
		if (n.kind !== 'trip' && n.kind !== 'film') continue;
		const title = key(n.label);
		const text = trips.get(n.id);
		const labels = (text?.names ?? []).filter(Boolean).map(key).filter(Boolean);
		const notes = (text?.notes ?? []).filter(Boolean).map(key).filter(Boolean);
		const matches = locations.flatMap((d) => d.terms.filter((t) => contains(title, t)).map((t) => ({ d, t })));
		for (const { d, t } of matches) {
			if (matches.some((m) => m.t !== t && contains(m.t, t))) continue;
			if (matches.some((m) => m.t === t && m.d.id !== d.id)) continue;
			edges.push({
				from: n.id,
				to: destination(d),
				relation: 'destination',
				label: 'Named destination',
				source: n.sample ? 'Example title' : n.kind === 'trip' ? 'Trip title' : 'Film title'
			});
		}
		if (n.sample) continue;
		for (const [name, ids] of names) {
			if (ids.length !== 1 || name.length < 4 || linked.has(`${n.id}\0${ids[0]}`)) continue;
			const source = labels.includes(name)
				? 'Itinerary field'
				: name.length >= 7 && name.includes(' ') && notes.some((t) => contains(t, name))
					? 'Itinerary text'
					: '';
			if (source) edges.push({ from: n.id, to: ids[0]!, relation: 'mentions', label: 'Place mentioned', source });
		}
	}
}
