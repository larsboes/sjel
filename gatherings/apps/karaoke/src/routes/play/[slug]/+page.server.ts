import { error } from '@sveltejs/kit';
import { find, slideUrl } from '#lib/decks.js';
import type { PageServerLoad } from './$types';

export const load: PageServerLoad = ({ params, url }) => {
	const deck = find(params.slug);
	if (!deck) error(404, 'Deck nicht gefunden');

	// `?min=3` gives a shorter round without touching the deck. Clamped, because a URL is a URL.
	const asked = Number(url.searchParams.get('min'));
	const minutes = Number.isFinite(asked) && asked > 0 ? Math.min(60, Math.max(1, asked)) : 5;

	return { deck, slides: Array.from({ length: deck.slides }, (_, i) => slideUrl(deck, i + 1)), minutes };
};
