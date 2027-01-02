import { EtagMismatch, FetchSource, type RangeResponse, type Source } from 'pmtiles';

/**
 * The parts of the base maps that this device has read. WebKit keeps no partial answer (206) in its own cache, whatever the
 * server allows. Without this store each visit would ask for the same tiles again. The maps are public, so nothing personal is in it.
 */
/** The name must not start with `sjel-`: the service worker deletes those with each release. */
export const PARTS = 'map-parts';
/** The bytes that stay after a cleanup. The oldest parts go first. */
const MOST_BYTES = 120 * 1024 * 1024;

const PART = /^(.*)&part=(\d+)-(\d+)$/;
type Store = Pick<Cache, 'match' | 'put' | 'keys' | 'delete'>;

/** Null where the browser has no store, or refuses it. Then every part comes from the server. */
export const openParts = (): Promise<Store | null> => ('caches' in globalThis ? caches.open(PARTS).catch(() => null) : Promise.resolve(null));

/** Deletes the parts of files that are not in use any more, then the oldest ones above the limit. */
export async function tidy(store: Store, files: string[], most = MOST_BYTES): Promise<void> {
	let bytes = 0;
	for (const { url } of (await store.keys()).toReversed()) {
		const [, file, , length] = PART.exec(url) ?? [];
		bytes += Number(length);
		if (!file || !files.includes(file) || bytes > most) await store.delete(url);
	}
}

/** One base map. `v` in its address is the version of the file, so a stored part never changes. */
export class StoredSource implements Source {
	#url: string;
	#store: Store | null;
	#network: Pick<FetchSource, 'getBytes'>;
	/** The tag of this version. A part with another one is not stored under this address. */
	#tag: string;
	/** Bytes that were read, from the store or the server. */
	read = 0;
	/** The server has a newer file than the page knows. */
	#replaced = false;

	constructor(url: string, store: Store | null, network: Pick<FetchSource, 'getBytes'> = new FetchSource(url)) {
		this.#url = url;
		this.#store = store;
		this.#network = network;
		this.#tag = `"${new URL(url).searchParams.get('v')}"`;
	}
	getKey = () => this.#url;

	async getBytes(offset: number, length: number, signal?: AbortSignal, etag?: string): Promise<RangeResponse> {
		const part = `${this.#url}&part=${offset}-${length}`;
		const stored = this.#replaced ? undefined : await this.#store?.match(part).catch(() => undefined);
		if (stored) {
			this.read += length;
			return { data: await stored.arrayBuffer(), etag: this.#tag };
		}
		signal?.throwIfAborted();
		try {
			const answer = await this.#network.getBytes(offset, length, signal, etag);
			this.read += length;
			// The map does not wait for the disk, and a full one must not take the tile away.
			if (answer.etag === this.#tag) void this.#store?.put(part, new Response(answer.data.slice(0))).catch(() => {});
			return answer;
		} catch (error) {
			if (error instanceof EtagMismatch) this.#replaced = true;
			throw error;
		}
	}
}
