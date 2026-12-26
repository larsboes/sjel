/** The memory of this tab. Nothing here is written to the disk, and a reload empties it. */
import { PageMemory } from './pages.js';

const clears = new Set<() => void>();
/** Names what else goes away when the server refuses this login or device. */
export function onDenied(clear: () => void): void {
	clears.add(clear);
}

/** Set when the shown page is a copy that the server did not renew, with the time of the last good answer. */
export const connection = $state<{ lostAt: number | null }>({ lostAt: null });

let pages: PageMemory | undefined;
export function start(): void {
	pages = new PageMemory(window.fetch.bind(window), () => clears.forEach((clear) => clear()));
	window.fetch = pages.fetch as typeof window.fetch;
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
