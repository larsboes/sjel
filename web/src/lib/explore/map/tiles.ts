import type * as MapLibre from 'maplibre-gl';
import { PMTiles } from 'pmtiles';
import { openParts, StoredSource, tidy } from './parts.js';

/** The base maps of the homelab as one set of tiles. */
export type Tiles = { address: string; minzoom: number; maxzoom: number };
const SCHEME = 'sjel-tiles';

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
				const archive = new PMTiles(new StoredSource(url, store));
				const header = await archive.getHeader();
				return [{ archive, ...header }];
			} catch (error) {
				console.warn('A base map cannot be read.', error);
				return [];
			}
		})
	);
	const archives = opened.flat().sort((a, b) => a.maxZoom - b.maxZoom);
	if (!archives.length) return null;
	gl.addProtocol(SCHEME, async ({ url }, { signal }) => {
		const [z, x, y] = url.slice(SCHEME.length + 3).split('/').map(Number) as [number, number, number];
		for (const { archive, minZoom, maxZoom } of archives) {
			if (z < minZoom || z > maxZoom) continue;
			const tile = await archive.getZxy(z, x, y, signal);
			if (tile) return { data: tile.data };
		}
		throw new gl.AJAXError(404, 'No tile here', url, new Blob());
	});
	return {
		address: `${SCHEME}://{z}/{x}/{y}`,
		minzoom: Math.min(...archives.map((one) => one.minZoom)),
		maxzoom: Math.max(...archives.map((one) => one.maxZoom))
	};
}
