import { MediaQuery } from 'svelte/reactivity';
import { goto } from '$app/navigation';
import { page } from '$app/state';

/**
 * The row whose page opens beside the list. The address holds it as `open`, so Back closes it. On a narrow screen, and
 * for a click that asks for a new tab, the link of the row opens the page itself.
 */
export class Beside {
	#wide = new MediaQuery('width >= 80rem', false);
	readonly id = $derived(this.#wide.current ? (page.url.searchParams.get('open') ?? '') : '');

	pick = (event: MouseEvent, id: string): void => {
		if (!this.#wide.current || event.button || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
		event.preventDefault();
		// A second click on the open row opens its page.
		if (this.id === id) void goto((event.currentTarget as HTMLAnchorElement).href);
		else void this.#show(id);
	};
	close = (): void => void this.#show('');

	#show(id: string) {
		const query = new URLSearchParams(page.url.search);
		if (id) query.set('open', id);
		else query.delete('open');
		return goto(`?${query}`, { replace: !!this.id, reset: false });
	}
}
