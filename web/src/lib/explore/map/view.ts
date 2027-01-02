import { layers, usual, type LayerId } from './layers.js';

/** The part of the page that its address keeps, so a reload and a shared link show the same map. */
export type Camera = { lat: number; lon: number; zoom: number };
export type View = { camera?: Camera; on: Set<LayerId>; at: string; year: string };

/** Layers that load only after a tap. The address never names them, a person or a circle. */
const asked = new Set(layers.filter((layer) => layer.source === 'people').map((layer) => layer.id));
export const isPrivate = (id: string) => /^(person|circle):/.test(id);
const NONE = 'none';

export function readView(query: Pick<URLSearchParams, 'get'>): View {
	const numbers = (query.get('c') ?? '').split(',').map((part) => (part.trim() ? Number(part) : NaN));
	const [lat, lon, zoom] = numbers as [number, number, number];
	const valid = numbers.length === 3 && numbers.every(Number.isFinite) && Math.abs(lat) <= 85 && Math.abs(lon) <= 180 && zoom >= 0 && zoom <= 22;
	const names = query.get('layers');
	const at = query.get('at') ?? '';
	const year = query.get('year') ?? '';
	return {
		camera: valid ? { lat, lon, zoom } : undefined,
		on: names === null ? usual() : new Set(layers.map((layer) => layer.id).filter((id) => !asked.has(id) && names.split(',').includes(id))),
		at: isPrivate(at) ? '' : at,
		year: /^\d{4}$/.test(year) ? year : ''
	};
}

/** A wide view needs few digits to be found again. */
const digits = (zoom: number) => Math.max(1, Math.min(5, Math.round(zoom / 3)));
export function writeView({ camera, on, at, year }: View): string {
	const query = new URLSearchParams();
	if (camera) {
		const zoom = camera.zoom.toFixed(1);
		// From the written zoom, so that the address stays the same when the map opens with it.
		const n = digits(Number(zoom));
		query.set('c', [camera.lat.toFixed(n), camera.lon.toFixed(n), zoom].join(','));
	}
	const shown = layers.map((layer) => layer.id).filter((id) => on.has(id) && !asked.has(id));
	const normal = usual();
	if (shown.length !== normal.size || shown.some((id) => !normal.has(id))) query.set('layers', shown.join(',') || NONE);
	if (at && !isPrivate(at)) query.set('at', at);
	if (year) query.set('year', year);
	return query.size ? '?' + query.toString().replaceAll('%2C', ',').replaceAll('%3A', ':') : '';
}

const LAST = 'sjel-map';
/** The section and the layers that this device showed last, for an address that asks for nothing. Never a record or a year. */
export function lastView(): Pick<View, 'camera' | 'on'> | undefined {
	try {
		const kept = localStorage.getItem(LAST);
		return kept === null ? undefined : readView(new URLSearchParams(kept));
	} catch {
		return undefined; // A browser can refuse its storage.
	}
}
export function keepView({ camera, on }: Pick<View, 'camera' | 'on'>): void {
	try {
		localStorage.setItem(LAST, writeView({ camera, on, at: '', year: '' }));
	} catch {
		// Then the next visit shows everything.
	}
}
/** Optional cross-lens state carried between Explore Graph and Map. */
export type LensExtra = { scope?: string; q?: string };

export function readLens(query: Pick<URLSearchParams, 'get'>): LensExtra {
	const rawScope = (query.get('scope') ?? '').toLowerCase();
	const scope = rawScope === 'life' || rawScope === 'all' ? rawScope : undefined;
	const q = query.get('q')?.trim() || undefined;
	return { ...(scope ? { scope } : {}), ...(q ? { q } : {}) };
}

/** The map with one record chosen, optionally preserving Explore scope and search query. */
export function mapHref(at = '', extra?: LensExtra): string {
	const base = writeView({ on: usual(), at, year: '' });
	if (!extra) return '/explore/map' + base;
	const query = new URLSearchParams(base.slice(1));
	const scope = (extra.scope ?? '').toLowerCase();
	if (scope === 'life' || scope === 'all') query.set('scope', scope);
	const q = extra.q?.trim();
	if (q) query.set('q', q);
	return '/explore/map' + (query.size ? '?' + query.toString().replaceAll('%2C', ',').replaceAll('%3A', ':') : '');
}

/** The Explore graph link preserving selected record, scope and search query. */
export function graphHref(at = '', extra?: LensExtra): string {
	const query = new URLSearchParams();
	if (at && !isPrivate(at)) query.set('at', at);
	else query.set('view', 'graph');
	const scope = (extra?.scope ?? '').toLowerCase();
	if (scope === 'life' || scope === 'all') query.set('scope', scope);
	const q = extra?.q?.trim();
	if (q) query.set('q', q);
	return '/explore?' + query.toString().replaceAll('%3A', ':');
}
