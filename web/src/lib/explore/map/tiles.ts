import type * as MapLibre from 'maplibre-gl';
import { PMTiles } from 'pmtiles';
import type { Point } from '../geo.js';
import { openParts, StoredSource, tidy } from './parts.js';

/** The base maps of the homelab as one set of tiles. */
export type Tiles = {
	address: string;
	minzoom: number;
	maxzoom: number;
	/** Reads the tiles that the map needs without a network: the world, and the way in to each of these points, the first ones first. */
	keep: (points: Point[]) => Promise<void>;
};
type Tile = [z: number, x: number, y: number];
/** The whole world in these levels is about six megabytes. */
const WORLD_LEVELS = 4;
/** What `keep` may read in all. The rest of the store is for the places that the owner looked at. */
const KEEP_BYTES = 45 * 1024 * 1024;
const KEEP_AT_ONCE = 4;
const KEPT = 'sjel-map-kept';
const WEEK = 7 * 86_400_000;
const SCHEME = 'sjel-tiles';

/** Every tile of the first levels, then the tile over each point down to `deepest`. */
export function tilesFor(points: Pick<Point, 'lat' | 'lon'>[], deepest: number): Tile[] {
	const all = new Map<string, Tile>();
	const add = (...tile: Tile) => all.set(tile.join('/'), tile);
	for (let z = 0; z <= Math.min(WORLD_LEVELS, deepest); z++) for (let x = 0; x < 2 ** z; x++) for (let y = 0; y < 2 ** z; y++) add(z, x, y);
	for (const { lat, lon } of points) {
		// The map ends near the poles.
		const angle = (Math.max(-85, Math.min(85, lat)) * Math.PI) / 180;
		for (let z = WORLD_LEVELS + 1; z <= deepest; z++) {
			const n = 2 ** z;
			add(z, Math.floor((((lon + 180) / 360) * n + n) % n), Math.floor(((1 - Math.asinh(Math.tan(angle)) / Math.PI) / 2) * n));
		}
	}
	return [...all.values()];
}

/**
 * Each file covers an area and some zoom levels. A tile comes from the file with the fewest levels that has it, so the whole
 * world shows first. Where no file has a closer tile, the 404 and `sparse` in the style make MapLibre enlarge the one above it. Null: no file is usable.
 */
export async function openTiles(files: { href: string }[], gl: typeof MapLibre): Promise<Tiles | null> {
	const store = await openParts();
	const urls = files.map(({ href }) => new URL(href, location.href).href);
	if (store) void tidy(store, urls).catch(() => {});
	const opened = await Promise.all(
		urls.map(async (url) => {
			try {
				const source = new StoredSource(url, store);
				const archive = new PMTiles(source);
				const header = await archive.getHeader();
				return [{ archive, source, ...header }];
			} catch (error) {
				console.warn('A base map cannot be read.', error);
				return [];
			}
		})
	);
	const archives = opened.flat().sort((a, b) => a.maxZoom - b.maxZoom);
	if (!archives.length) return null;
	/** Undefined where no file has it. An error when a file could not be read and no other one has it. */
	async function find([z, x, y]: Tile, signal?: AbortSignal) {
		let failure: unknown;
		for (const { archive, minZoom, maxZoom } of archives) {
			if (z < minZoom || z > maxZoom) continue;
			try {
				const tile = await archive.getZxy(z, x, y, signal);
				if (tile) return tile;
			} catch (error) {
				signal?.throwIfAborted();
				failure = error;
			}
		}
		if (failure) throw failure;
	}
	gl.addProtocol(SCHEME, async ({ url }, { signal }) => {
		const tile = await find(url.slice(SCHEME.length + 3).split('/').map(Number) as Tile, signal).catch((error: unknown) => {
			signal.throwIfAborted();
			// Without a network the tile above it shows, as where no file has a closer one.
			if (navigator.onLine) console.warn('A part of the base map cannot be read.', error);
			return undefined;
		});
		if (tile) return { data: tile.data };
		throw new gl.AJAXError(404, 'No tile here', url, new Blob());
	});
	async function keep(points: Point[]): Promise<void> {
		if (!store) return;
		const wanted = tilesFor(points, Math.max(...archives.map((one) => one.maxZoom)));
		const list = `${urls.join()} ${wanted.length} ${points.map(({ lat, lon }) => `${lat.toFixed(2)},${lon.toFixed(2)}`).join(' ')}`;
		try {
			const last = JSON.parse(localStorage.getItem(KEPT) ?? 'null') as { list: string; at: number } | null;
			if (last?.list === list && Date.now() - last.at < WEEK) return;
			const before = archives.reduce((sum, { source }) => sum + source.read, 0);
			const inBudget = () => archives.reduce((sum, { source }) => sum + source.read, -before) < KEEP_BYTES;
			// The first tile that fails ends it. The next visit goes on, because the device has the others.
			await Promise.all(Array.from({ length: KEEP_AT_ONCE }, async () => {
				while (wanted.length && inBudget()) await find(wanted.shift()!);
			}));
			localStorage.setItem(KEPT, JSON.stringify({ list, at: Date.now() }));
		} catch {
			// No network, or the browser keeps nothing.
		}
	}
	return {
		keep,
		address: `${SCHEME}://{z}/{x}/{y}`,
		minzoom: Math.min(...archives.map((one) => one.minZoom)),
		maxzoom: Math.max(...archives.map((one) => one.maxZoom))
	};
}
