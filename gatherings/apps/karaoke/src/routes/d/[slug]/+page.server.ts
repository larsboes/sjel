import { error } from '@sveltejs/kit';
import { find, slideUrl, thumbUrl } from '#lib/decks.js';
import type { PageServerLoad } from './$types';

export const load: PageServerLoad = ({ params }) => {
	const deck = find(params.slug);
	if (!deck) error(404, 'Deck nicht gefunden');

	return {
		deck,
		thumb: thumbUrl(deck),
		slides: Array.from({ length: deck.slides }, (_, i) => slideUrl(deck, i + 1))
	};
};
