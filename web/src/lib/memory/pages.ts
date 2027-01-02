/**
 * Keeps the data of visited pages in the memory of this tab, so that going back shows them at once. SvelteKit asks for the
 * data of a page with `window.fetch`, and hooks.client.ts puts `PageMemory.fetch` in its place.
 *
 * - A copy only bridges the wait. The page loads again right after it is shown.
 * - A write drops every copy, and an answer from before a write never reaches a page.
 * - Without a network the service worker can answer with its own copy, and then the page says so.
 * - A refused login or device drops everything, also what `denied` clears.
 */
import { LIFE_PAGE } from '../life/offline.js';
import { OFFLINE_PAGE } from '../trips/offline.js';
import { COPIED, copiedAt } from './copies.js';

const DATA = '/__data.json';
const PARAMETER = 'x-sveltekit-';
const INVALIDATED = 'x-sveltekit-invalidated';
const MAX_COPIES = 60;
export const MAX_AGE = 60 * 60_000;
/** A search for trains is sent as a POST, but it changes nothing here and can take half a minute. */
const READS = /^\/api\/journeys(\/|$)/;

type Node = { type: string; data?: unknown; uses?: { url?: unknown; search_params?: unknown[] } } | null;
type Copy = { mask: string; body: string; leaf: string; at: number };
type Network = (input: RequestInfo | URL, init?: RequestInit) => Promise<Response>;

/** The nodes of a complete answer, or null for a redirect, an error and the answer of the service worker without a network. */
function nodesOf(body: string): Node[] | null {
	try {
		const { type, nodes } = JSON.parse(body.split('\n', 1)[0]!) as { type: string; nodes?: Node[] };
		return type === 'data' && nodes?.length && nodes.every((node) => node?.type !== 'error') ? nodes : null;
	} catch {
		return null;
	}
}
const leafOf = (body: string) => JSON.stringify(nodesOf(body)?.at(-1)?.data);

/** The page of an address, without the parameters that only SvelteKit reads. */
function pageOf(url: URL): { path: string; page: string; mask: string } {
	const search = new URLSearchParams(url.search);
	const mask = search.get(INVALIDATED) ?? '';
	for (const name of [...search.keys()]) if (name.startsWith(PARAMETER)) search.delete(name);
	const path = url.pathname.endsWith(DATA) ? url.pathname.slice(0, -DATA.length) || '/' : url.pathname;
	return { path, page: `${path}?${search}`, mask };
}

export class PageMemory {
	/** The time of the last good answer. The page that opens has one. */
	loadedAt: number;
	#copies = new Map<string, Copy>();
	/** Changes before and after each write. */
	#epoch = 0;
	#writes = new Set<Promise<unknown>>();
	#shown = '';
	/** The pages that got a copy and still have to load. */
	#bridged = new Set<string>();
	/** The new data of the shown page, for the next request of SvelteKit. */
	#ready: { page: string; epoch: number; response: Response } | undefined;
	#nodes = 2;
	/** The last answer is a copy of the service worker. */
	#copied: boolean;
	#network: Network;
	#denied: () => void;
	#now: () => number;

	/** `copied`: when the server gave the page that opens, for a copy of the service worker. */
	constructor(network: Network, denied: () => void = () => {}, now = Date.now, copied: number | null = null) {
		this.#network = network;
		this.#denied = denied;
		this.#now = now;
		this.loadedAt = copied ?? now();
		this.#copied = copied !== null;
	}

	fetch = async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
		const request = input instanceof Request ? input : null;
		const url = new URL(request?.url ?? String(input), location.href);
		if (url.origin !== location.origin) return this.#network(input, init);
		const method = (init?.method ?? request?.method ?? 'GET').toUpperCase();
		if (method !== 'GET' && method !== 'HEAD' && !READS.test(url.pathname)) return this.#write(input, init);
		if (!url.pathname.endsWith(DATA)) return this.#checked(await this.#network(input, init));

		const { path, page, mask } = pageOf(url);
		const ready = this.#ready;
		this.#ready = undefined;
		if (ready?.page === page && ready.epoch === this.#epoch) return ready.response;
		if (page !== this.#shown) {
			const copy = this.#find(path, page, mask);
			if (copy) {
				this.#bridged.add(page);
				return new Response(copy.body, { headers: { 'Content-Type': 'application/json' } });
			}
		}
		return this.#load(url, init);
	};

	/**
	 * A page is shown. After a copy, this loads the page again and calls `apply` when something is different.
	 * False when the server did not answer, so the copy stays.
	 */
	async arrived(url: URL, apply: () => Promise<void>): Promise<boolean> {
		const { path, page } = pageOf(url);
		this.#shown = page;
		if (!this.#bridged.delete(page)) return !this.#copied;
		const before = this.#find(path, page, '')?.leaf;
		let response: Response;
		try {
			response = await this.#load(this.#address(url));
		} catch {
			return false;
		}
		// The copy of this tab is newer than the one of the service worker.
		if (this.#copied) return false;
		const body = await response.clone().text();
		// Without a network the service worker sends SvelteKit to an offline copy. The copy is more useful.
		if (response.status >= 502 || (response.ok && !nodesOf(body) && [OFFLINE_PAGE, LIFE_PAGE].some((page) => body.includes(page)))) return false;
		if (this.#shown !== page || (response.ok && leafOf(body) === before)) return true;
		this.#ready = { page, epoch: this.#epoch, response };
		await apply();
		return true;
	}

	/** Leaves a page. The first page of a visit and a page after a write have no copy yet. */
	leave(url: URL): void {
		const { path, page } = pageOf(url);
		if (!this.#find(path, page, '')) void this.#load(this.#address(url)).catch(() => {});
	}

	forget(): void {
		this.#epoch++;
		this.#copies.clear();
		this.#ready = undefined;
	}

	#address(url: URL): URL {
		const address = new URL(url.pathname.replace(/\/$/, '') + DATA + url.search, url);
		// SvelteKit asks for the first page in this way.
		if (url.pathname === '/') address.searchParams.set(`${PARAMETER}trailing-slash`, '1');
		address.searchParams.set(INVALIDATED, '1'.repeat(this.#nodes));
		return address;
	}

	#find(path: string, page: string, mask: string): Copy | undefined {
		for (const name of [page, path]) {
			const copy = this.#copies.get(name);
			if (copy && this.#now() - copy.at < MAX_AGE && [...mask].every((bit, i) => bit === '0' || copy.mask[i] === '1')) return copy;
		}
	}

	/** Asks the server until no write came between the question and the answer. */
	async #load(url: URL, init?: RequestInit): Promise<Response> {
		for (;;) {
			const epoch = this.#epoch;
			const response = this.#checked(await this.#network(url.href, init));
			const body = await response.text();
			if (response.status !== 403 && epoch !== this.#epoch) {
				await Promise.allSettled(this.#writes);
				continue;
			}
			const at = copiedAt(response.headers.get(COPIED));
			this.#copied = at !== null;
			if (at) this.loadedAt = at;
			else if (response.ok) this.#keep(url, body);
			const { status, headers } = response;
			return new Response(body, { status, headers });
		}
	}

	#keep(url: URL, body: string): void {
		const nodes = nodesOf(body);
		if (!nodes) return;
		const { path, page, mask } = pageOf(url);
		const { uses } = nodes.at(-1) ?? {};
		// A page that never reads the address has the same data for every filter in it.
		const name = uses?.url || uses?.search_params?.length ? page : path;
		this.#nodes = mask.length || this.#nodes;
		this.loadedAt = this.#now();
		this.#copies.delete(name);
		this.#copies.set(name, { mask, body, leaf: leafOf(body), at: this.loadedAt });
		if (this.#copies.size > MAX_COPIES) this.#copies.delete(this.#copies.keys().next().value!);
	}

	async #write(input: RequestInfo | URL, init?: RequestInit): Promise<Response> {
		this.forget();
		const answer = this.#network(input, init);
		this.#writes.add(answer);
		try {
			return this.#checked(await answer);
		} finally {
			this.#writes.delete(answer);
			this.forget();
		}
	}

	#checked(response: Response): Response {
		if (response.status === 403) {
			this.forget();
			this.#denied();
		}
		return response;
	}
}
