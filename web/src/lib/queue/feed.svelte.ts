import type { Report } from './model.js';

/**
 * Jobs run for minutes, and the page counts the time itself. So a poll shows the same as server-sent events would, and
 * needs no connection that stays open through the proxy and on a phone that sleeps.
 */
const POLL_MS = 10_000;

/** The live queue while a page is visible. `now` is the time of the server. */
export class Feed {
	now = $state(0);
	/** The last time that the broker wrote something, also when the data is not live any more. */
	lastContact = $state<number>();
	#report = $state.raw<Report | undefined>();
	/** `undefined` before the first answer, and `null` when there is no live data. */
	queue = $derived.by(() => {
		if (this.#report === undefined) return undefined;
		const queue = this.#report?.queue;
		return queue && this.now <= queue.expiresAt ? queue : null;
	});

	#anchor = { server: 0, steady: 0, wall: 0 };
	#asked = 0;
	#shown = 0;

	/** With a report from the server, the page starts with it instead of an empty place. */
	constructor(first?: Report) {
		if (first !== undefined) this.#take(first, this.#clock());
	}

	/** Call it in an effect while the page is visible. The returned function stops it. */
	start(): () => void {
		const controller = new AbortController();
		// After a sleep the data on the page can be old, so check that before the first answer.
		this.#tick();
		void this.refresh(controller.signal);
		const poll = setInterval(() => this.refresh(controller.signal), POLL_MS);
		const clock = setInterval(() => this.#tick(), 1000);
		return () => {
			controller.abort();
			clearInterval(poll);
			clearInterval(clock);
		};
	}

	async refresh(signal?: AbortSignal): Promise<void> {
		const ask = ++this.#asked;
		// Count time in transit against freshness. The phone and server clocks can differ.
		const asked = this.#clock();
		const limits = [AbortSignal.timeout(POLL_MS / 2), ...(signal ? [signal] : [])];
		let next: Report = null;
		try {
			const response = await fetch('/api/queue', { cache: 'no-store', redirect: 'error', signal: AbortSignal.any(limits) });
			if (response.ok) next = (await response.json()) as Report;
		} catch {
			// Retry on the next poll. A network failure is not an empty queue.
		}
		// A slow answer never replaces a newer one.
		if (signal?.aborted || ask < this.#shown) return;
		this.#shown = ask;
		this.#take(next, asked);
	}

	#clock = () => ({ steady: performance.now() / 1000, wall: Date.now() / 1000 });
	#take(next: Report, asked: { steady: number; wall: number }) {
		if (next) {
			this.#anchor = { server: next.checkedAt, ...asked };
			this.lastContact = next.updatedAt;
		}
		this.#tick();
		this.#report = next;
	}

	/** One of the two clocks can stop while the device sleeps, and the other one can be set. The later time never makes old data live. */
	#tick() {
		const { server, steady, wall } = this.#anchor;
		if (server) this.now = server + Math.max(performance.now() / 1000 - steady, Date.now() / 1000 - wall);
	}
}
