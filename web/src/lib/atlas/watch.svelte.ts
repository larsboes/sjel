import type { Live } from './live.js';

const EVERY = 15_000;

/** Asks how things are now, as long as the page shows. The page load and the repeated question can each be the newer answer. */
export class Watch {
	#loaded: () => Live | null;
	#wanted: () => boolean;
	#answer = $state.raw<Live | null>(null);
	lost = $state(false);

	constructor(loaded: () => Live | null, wanted: () => boolean = () => true) {
		this.#loaded = loaded;
		this.#wanted = wanted;
	}

	get measured(): Live | null {
		const loaded = this.#loaded();
		return loaded && this.#answer && this.#answer.at > loaded.at ? this.#answer : loaded;
	}

	ask = async () => {
		if (document.hidden || !this.#wanted() || !this.measured) return;
		try {
			const response = await fetch('/api/atlas/live', { cache: 'no-store', signal: AbortSignal.timeout(8000) });
			if (!response.ok) throw new Error(String(response.status));
			this.#answer = await response.json();
			this.lost = false;
		} catch {
			this.lost = true;
		}
	};

	/** For `onMount`. Returns what stops it. */
	start = () => {
		const timer = setInterval(this.ask, EVERY);
		document.addEventListener('visibilitychange', this.ask);
		return () => {
			clearInterval(timer);
			document.removeEventListener('visibilitychange', this.ask);
		};
	};
}
