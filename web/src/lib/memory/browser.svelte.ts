/** The memory of this tab. Nothing here is written to the disk, and a reload empties it. */
import { COPIED, copiedAt } from './copies.js';
import { PageMemory } from './pages.js';

const clears = new Set<() => void>();
/** Names what else goes away when the server refuses this login or device. */
export function onDenied(clear: () => void): void {
	clears.add(clear);
}

/** Set when the shown page is a copy that the server did not renew, with the time of the last good answer. */
export const connection = $state<{ lostAt: number | null }>({ lostAt: null });

/** How long a new page may take to answer before the old one counts as staying. */
const LEAVE_MS = 15_000;
let pages: PageMemory | undefined;
export function start(): void {
	pages = new PageMemory(window.fetch.bind(window), () => clears.forEach((clear) => clear()), Date.now, copiedAt(document.querySelector<HTMLMetaElement>(`meta[name="${COPIED}"]`)?.content));
	const { fetch } = pages;
	// Safari cancels the requests of a page as soon as the owner leaves it. SvelteKit takes that for a failure and
	// opens the same page again, which stops the way to the new one. So such a request stays without an answer.
	let leaving = false;
	addEventListener('beforeunload', () => {
		leaving = true;
		// A download also says that the page goes away, but the page stays.
		setTimeout(() => (leaving = false), LEAVE_MS);
	});
	addEventListener('pageshow', () => (leaving = false));
	window.fetch = ((input, init) =>
		fetch(input, init).catch((error: unknown) => {
			if (leaving) return new Promise<never>(() => {});
			throw error;
		})) as typeof window.fetch;
}

export const leave = (url: URL) => pages?.leave(url);
export async function arrived(url: URL, apply: () => Promise<void>): Promise<void> {
	if (pages) noteAnswer(await pages.arrived(url, apply));
}
export function noteAnswer(reached: boolean): void {
	connection.lostAt = reached ? null : (pages?.loadedAt ?? Date.now());
}

/** Answers of one address each, for a part of a page that loads by itself. */
export class Answers<T> {
	#known = new Map<string, { value: T; at: number }>();
	#max: number;
	constructor(max: number) {
		this.#max = max;
		onDenied(() => this.clear());
	}
	get(path: string): { value: T; at: number } | undefined {
		return this.#known.get(path);
	}
	set(path: string, value: T): void {
		this.#known.delete(path);
		this.#known.set(path, { value, at: Date.now() });
		if (this.#known.size > this.#max) this.#known.delete(this.#known.keys().next().value!);
	}
	clear(): void {
		this.#known.clear();
	}
}
