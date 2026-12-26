import generated from './generated/decks.json';

// The build joins the private catalog and media, emitting only deck entries it could build.

export type Visibility = 'listed' | 'unlisted' | 'private';

export interface Deck {
	slug: string;
	title: string;
	subtitle: string;
	category: string;
	categoryLabel: string;
	visibility: Exclude<Visibility, 'private'>;
	year: number;
	slides: number;
	width: number;
	height: number;
	pdfBytes: number | null;
}

interface CatalogDeck {
	slug: string;
	title: string;
	subtitle: string;
	category: string;
	visibility: Visibility;
	year: number;
}

interface BuiltDeck {
	slides: number;
	width: number;
	height: number;
	pdfBytes: number | null;
	pptxBytes: number | null;
}

const built = generated.decks as Record<string, BuiltDeck>;
const labels = new Map(generated.categories.map((c) => [c.id, c.label]));

export const categories: { id: string; label: string }[] = generated.categories;

/** Every deck that may be served at all, unlisted included. */
export const decks: Deck[] = (generated.catalog as CatalogDeck[])
	.filter((d) => d.visibility !== 'private' && built[d.slug])
	.map((d) => ({
		slug: d.slug,
		title: d.title,
		subtitle: d.subtitle,
		category: d.category,
		categoryLabel: labels.get(d.category) ?? d.category,
		visibility: d.visibility as Exclude<Visibility, 'private'>,
		year: d.year,
		slides: built[d.slug].slides,
		width: built[d.slug].width,
		height: built[d.slug].height,
		pdfBytes: built[d.slug].pdfBytes
	}))
	.sort((a, b) => a.title.localeCompare(b.title, 'de'));

/** What the index may show: unlisted decks stay reachable by link, never by browsing. */
export function listed(): Deck[] {
	return decks.filter((d) => d.visibility === 'listed');
}

export function byCategory(list: Deck[] = listed()): { id: string; label: string; decks: Deck[] }[] {
	return categories
		.map((c) => ({ ...c, decks: list.filter((d) => d.category === c.id) }))
		.filter((c) => c.decks.length > 0);
}

export function find(slug: string): Deck | undefined {
	return decks.find((d) => d.slug === slug);
}

/** Slide images and downloads are served through a checked route, never straight off the assets. */
export function slideUrl(deck: Deck, n: number): string {
	return `/s/${deck.slug}/${String(n).padStart(2, '0')}.webp`;
}

export function thumbUrl(deck: Deck): string {
	return `/s/${deck.slug}/thumb.webp`;
}

export function pdfUrl(deck: Deck): string {
	return `/s/${deck.slug}/slides.pdf`;
}

export const totalSlides = decks.reduce((n, d) => n + d.slides, 0);

export function formatBytes(bytes: number | null): string {
	if (!bytes) return '–';
	return bytes < 1024 * 1024 ? `${Math.round(bytes / 1024)} kB` : `${(bytes / 1048576).toFixed(1)} MB`;
}
