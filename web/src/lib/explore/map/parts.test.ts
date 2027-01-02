import { expect, test } from 'bun:test';
import { EtagMismatch } from 'pmtiles';
import { StoredSource, tidy } from './parts.js';
import { tilesFor } from './tiles.js';

/** A cache in memory. Its keys have the order in which they came, as in a browser. */
function memory() {
	const held = new Map<string, Response>();
	return {
		held,
		match: async (key: RequestInfo | URL) => held.get(String(key))?.clone(),
		put: async (key: RequestInfo | URL, answer: Response) => void held.set(String(key), answer),
		delete: async (key: RequestInfo | URL) => held.delete(String(key)),
		keys: async () => [...held.keys()].map((url) => new Request(url))
	};
}
const WORLD = 'https://sjel.example/api/maps/world.pmtiles?v=1';
function network(tag: string) {
	const asked: string[] = [];
	return {
		asked,
		getBytes: async (offset: number, length: number, _?: AbortSignal, etag?: string) => {
			asked.push(`${offset}-${length}`);
			if (etag && etag !== tag) throw new EtagMismatch('another file');
			return { data: new TextEncoder().encode('0123456789').slice(offset, offset + length).buffer as ArrayBuffer, etag: tag };
		}
	};
}
const text = (data: ArrayBuffer) => new TextDecoder().decode(data);

test('a part comes from the server once, also for the next page', async () => {
	const [store, server] = [memory(), network('"1"')];
	for (let visit = 0; visit < 2; visit++) {
		const source = new StoredSource(WORLD, store, server);
		expect(text((await source.getBytes(2, 3)).data)).toBe('234');
		expect(await source.getBytes(5, 2)).toMatchObject({ etag: '"1"' });
	}
	expect(server.asked).toEqual(['2-3', '5-2']);
});
test('a newer file never mixes with the stored parts of the old one', async () => {
	const store = memory();
	await new StoredSource(WORLD, store, network('"1"')).getBytes(0, 4);
	const server = network('"2"');
	const source = new StoredSource(WORLD, store, server);
	expect((await source.getBytes(0, 4)).etag).toBe('"1"');
	expect(source.getBytes(4, 2, undefined, '"1"')).rejects.toThrow(EtagMismatch);
	await Bun.sleep(0);
	expect((await source.getBytes(0, 4)).etag).toBe('"2"');
	expect([...store.held.keys()]).toEqual([`${WORLD}&part=0-4`]);
});
test('without a store, or with a full one, the tile still arrives', async () => {
	const full = { ...memory(), put: () => Promise.reject(new Error('full')), match: () => Promise.reject(new Error('broken')) };
	for (const store of [null, full]) expect(text((await new StoredSource(WORLD, store, network('"1"')).getBytes(0, 2)).data)).toBe('01');
});
test('the cleanup drops other versions and then the oldest parts', async () => {
	const store = memory();
	for (const key of ['https://sjel.example/api/maps/world.pmtiles?v=0&part=0-1', `${WORLD}&part=0-40`, `${WORLD}&part=40-40`, `${WORLD}&part=80-40`]) await store.put(key, new Response());
	await tidy(store, [WORLD], 100);
	expect([...store.held.keys()]).toEqual([`${WORLD}&part=40-40`, `${WORLD}&part=80-40`]);
});

test('the tiles for a visit without a network: the world once, then the way in to each place', () => {
	const world = 1 + 4 + 16 + 64 + 256;
	expect(tilesFor([], 6)).toHaveLength(world);
	const berlin = { lat: 52.52, lon: 13.405 };
	// The same place twice and a neighbour share their tiles.
	expect(tilesFor([berlin, berlin, { lat: 52.53, lon: 13.41 }], 7).slice(world)).toEqual([[5, 17, 10], [6, 34, 20], [7, 68, 41]]);
	for (const [z, x, y] of tilesFor([{ lat: 90, lon: 180 }, { lat: -90, lon: -180 }], 8)) expect(x >= 0 && y >= 0 && x < 2 ** z && y < 2 ** z).toBe(true);
});
