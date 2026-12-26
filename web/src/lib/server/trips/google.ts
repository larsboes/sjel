/**
 * The Google map of a trip. It is off without a key. Only its own page loads anything from Google, so only that
 * page gets the wider policy, and every other page keeps the strict one.
 */
import { continuingStays } from '#lib/trips/insights.js';
import { itemKindName, optionKindName } from '#lib/trips/custom.js';
import { mainItems } from '#lib/trips/apply.js';
import { nameOf, type TripView } from '#lib/trips/model.js';

export const MAP_ROUTE = '/trips/[id]/map';

/** The strict policy that Google documents, for the nonce of this answer. `worker-src` keeps the service worker. */
export function mapPolicy(policy: string): string {
	const nonce = /'nonce-[^']+'/.exec(policy)?.[0];
	if (!nonce) return policy;
	const google = 'https://*.googleapis.com https://*.gstatic.com https://*.google.com';
	const wider: Record<string, string> = {
		'script-src': `'self' ${nonce} 'strict-dynamic' 'unsafe-eval' blob:`,
		'style-src': `'self' ${nonce} https://fonts.googleapis.com`,
		'img-src': `'self' ${google} https://*.googleusercontent.com data:`,
		'connect-src': `'self' ${google} data: blob:`,
		'font-src': 'https://fonts.gstatic.com',
		'frame-src': 'https://*.google.com',
		'worker-src': "'self' blob:"
	};
	const kept = policy.split(';').map((d) => d.trim()).filter((d) => d && !Object.hasOwn(wider, d.split(' ')[0]!));
	return [...kept, ...Object.entries(wider).map(([name, value]) => `${name} ${value}`)].join('; ');
}

export type Point = { id: string; lat: number; lon: number };
/**
 * Google allows to keep coordinates for 30 days. They are only in the memory of this process: never in the
 * database, so never in a backup, and a restart forgets them.
 */
export class PointStore {
	#points = new Map<string, Point & { until: number }>();
	static readonly LIFE = 29 * 24 * 3600_000;
	static readonly MOST = 5000;

	put(points: Point[], now = Date.now()): void {
		this.drop(now);
		for (const { id, lat, lon } of points) {
			this.#points.delete(id);
			this.#points.set(id, { id, lat, lon, until: now + PointStore.LIFE });
		}
		for (const id of this.#points.keys()) {
			if (this.#points.size <= PointStore.MOST) break;
			this.#points.delete(id);
		}
	}
	get(ids: string[], now = Date.now()): Point[] {
		this.drop(now);
		return ids.flatMap((id) => {
			const point = this.#points.get(id);
			return point ? [{ id, lat: point.lat, lon: point.lon }] : [];
		});
	}
	drop(now = Date.now()): void {
		for (const [id, { until }] of this.#points) if (until <= now) this.#points.delete(id);
	}
}
export const points = new PointStore();
// Also when nobody opens a map.
setInterval(() => points.drop(), 3600_000).unref();

/** What the map page gets of a trip. Booking codes, notes and prices stay out, because Google's script runs on it. */
export type Outline = ReturnType<typeof outlineOf>;
export function outlineOf(view: TripView) {
	const { plan, places } = view;
	const spot = (entry: { google_place_id?: string | null; place_id?: string | null }) => {
		const place = entry.place_id ? places[entry.place_id] : undefined;
		const own = place && place.lat !== null && place.lon !== null ? { lat: place.lat, lon: place.lon } : null;
		return { google: own ? null : (entry.google_place_id ?? null), own };
	};
	return {
		id: view.id,
		title: plan.title,
		revision: view.revision,
		locked: view.locked,
		currency: plan.currency,
		days: plan.days.map((day, index) => ({
			id: day.id,
			date: day.date,
			title: day.title,
			/** Where the day starts. */
			stays: continuingStays(plan, index).map(({ item }) => item.id)
		})),
		stops: plan.days.flatMap((day) =>
			mainItems(day)
				.filter((item) => item.kind !== 'note')
				.map((item) => ({ id: item.id, day: day.id, name: nameOf(item, places), time: item.time, kind: itemKindName(plan, item), location: item.location, ...spot(item) }))
		),
		ideas: plan.shortlist
			.filter((o) => o.status !== 'out' && o.item_id === null && o.kind !== 'route')
			.map((o) => ({ id: o.id, name: o.title, kind: optionKindName(plan, o), travels: o.kind === 'flight' || o.kind === 'train', location: o.location, ...spot(o) }))
	};
}
