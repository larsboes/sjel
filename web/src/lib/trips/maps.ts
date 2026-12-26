/** Links that open a map app. Nothing is sent to a map service before the owner opens one. */
import type { Item, Place } from './model.js';

export type Target = { name: string; lat: number | null; lon: number | null; /** A place ID of Google. */ google?: string | null };

export function targetOf(item: Pick<Item, 'place_id' | 'location' | 'title' | 'google_place_id'>, places: Record<string, Place>): Target | null {
	const place = item.place_id === null ? undefined : places[item.place_id];
	const google = item.google_place_id ?? null;
	if (place) return { name: place.name, lat: place.lat, lon: place.lon, google };
	const name = item.location || (google && item.title);
	return name ? { name, lat: null, lon: null, google } : null;
}

const has = (t: Target): t is Target & { lat: number; lon: number } => t.lat !== null && t.lon !== null;

export function appleMaps(t: Target): string {
	const query = new URLSearchParams({ q: t.name });
	if (has(t)) query.set('ll', `${t.lat},${t.lon}`);
	return `https://maps.apple.com/?${query}`;
}
export function googleMaps(t: Target): string {
	return `https://www.google.com/maps/search/?${new URLSearchParams({ api: '1', query: spot(t), ...(t.google && { query_place_id: t.google }) })}`;
}
const spot = (t: Target) => (has(t) ? `${t.lat},${t.lon}` : t.name);

/** Omit the origin so Maps can offer directions from the user's location. */
export function directionsTo(to: Target) {
	const query = new URLSearchParams({ api: '1', destination: spot(to) });
	if (to.google) query.set('destination_place_id', to.google);
	return { name: to.name, href: `https://www.google.com/maps/dir/?${query}` };
}

/** How many stops a link can have between its ends. A browser on a phone takes fewer. */
export const BETWEEN = { phone: 3, other: 9 };
const MAX_URL = 2048;
/** Links that open the way through these stops. Each next link starts where the one before ends. */
export function directions(stops: Target[], between: number): { url: string; from: number; to: number }[] {
	const links: { url: string; from: number; to: number }[] = [];
	let from = 0;
	while (from < stops.length - 1) {
		let to = Math.min(from + between + 1, stops.length - 1);
		while (to > from + 1 && directionsUrl(stops.slice(from, to + 1)).length > MAX_URL) to--;
		links.push({ url: directionsUrl(stops.slice(from, to + 1)), from, to });
		from = to;
	}
	return links;
}
function directionsUrl(stops: Target[]): string {
	const [first, last, middle] = [stops[0]!, stops.at(-1)!, stops.slice(1, -1)];
	const query = new URLSearchParams({ api: '1', origin: spot(first), destination: spot(last) });
	if (first.google) query.set('origin_place_id', first.google);
	if (last.google) query.set('destination_place_id', last.google);
	if (middle.length) {
		query.set('waypoints', middle.map((t) => spot(t).replaceAll('|', ' ')).join('|'));
		// The two lists must have the same length.
		if (middle.every((t) => t.google)) query.set('waypoint_place_ids', middle.map((t) => t.google).join('|'));
	}
	return `https://www.google.com/maps/dir/?${query}`;
}
