import { byCategory, listed } from '#lib/decks.js';
import type { PageServerLoad } from './$types';

export const load: PageServerLoad = () => {
	const all = listed();
	return {
		groups: byCategory(all),
		count: all.length,
		// A random deck is served from here, so the button never picks an unlisted one.
		random: all[Math.floor(Math.random() * all.length)]?.slug ?? null
	};
};
