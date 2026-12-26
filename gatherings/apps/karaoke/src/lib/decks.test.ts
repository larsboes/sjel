import { describe, expect, it } from 'vitest';
import { byCategory, decks, find, formatBytes, listed, pdfUrl, slideUrl, thumbUrl, totalSlides } from './decks';

describe('the deck library', () => {
	it('never exposes a private deck', () => {
		for (const deck of decks) expect(deck.visibility).not.toBe('private');
		expect(find('sample-private')).toBeUndefined();
	});

	it('only lists decks marked listed', () => {
		for (const deck of listed()) expect(deck.visibility).toBe('listed');
		expect(listed().length).toBeLessThan(decks.length);
	});

	it('keeps unlisted decks reachable by slug', () => {
		const unlisted = decks.filter((d) => d.visibility === 'unlisted');
		expect(unlisted.length).toBeGreaterThan(0);
		for (const deck of unlisted) expect(find(deck.slug)).toBe(deck);
	});

	it('groups only categories that have a deck, and counts every deck once', () => {
		const groups = byCategory(listed());
		const seen = groups.flatMap((g) => g.decks);
		expect(seen.length).toBe(listed().length);
		for (const group of groups) expect(group.decks.length).toBeGreaterThan(0);
		expect(groups.map((g) => g.id)).toEqual([...new Set(groups.map((g) => g.id))]);
	});

	it('knows how many slides the whole library holds', () => {
		expect(totalSlides).toBe(decks.reduce((n, d) => n + d.slides, 0));
		expect(totalSlides).toBeGreaterThan(0);
	});
});

describe('deck urls', () => {
	const deck = decks[0];

	it('pad slide numbers so they sort and cache as files', () => {
		expect(slideUrl(deck, 1)).toBe(`/s/${deck.slug}/01.webp`);
		expect(slideUrl(deck, 12)).toBe(`/s/${deck.slug}/12.webp`);
	});

	it('route images and downloads through the checked /s/ path', () => {
		expect(thumbUrl(deck)).toMatch(/^\/s\/[a-z0-9-]+\/thumb\.webp$/);
		expect(pdfUrl(deck)).toMatch(/^\/s\/[a-z0-9-]+\/slides\.pdf$/);
	});
});

describe('formatBytes', () => {
	it('switches at a megabyte and tolerates a missing size', () => {
		expect(formatBytes(null)).toBe('–');
		expect(formatBytes(900 * 1024)).toBe('900 kB');
		expect(formatBytes(2.5 * 1024 * 1024)).toBe('2.5 MB');
	});
});

describe('every deck in the manifest', () => {
	it('carries the numbers a card and a player need', () => {
		for (const deck of decks) {
			expect(deck.slides).toBeGreaterThan(0);
			expect(deck.width).toBeGreaterThan(0);
			expect(deck.height).toBeGreaterThan(0);
			expect(deck.title.length).toBeGreaterThan(0);
			expect(deck.categoryLabel).not.toBe('');
		}
	});
});
