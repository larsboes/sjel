/** The search over all areas. The browser holds the index while the tab is open and looks in it without a request. */
import { plain } from '../records/list.js';

export const KINDS = ['action', 'page', 'trip', 'goal', 'task', 'idea', 'place', 'event', 'application', 'item', 'project', 'book', 'reading'] as const;
export type Kind = (typeof KINDS)[number];
export type Entry = {
	kind: Kind;
	title: string;
	/** What tells two entries with the same title apart. */
	detail: string;
	href: string;
	/** More words that find it, such as the brand of an item. */
	more?: string;
};
export type Found = { kind: Kind; entries: Entry[] };

const PER_KIND = 6;

/** 0 is the best. Null when a word of the search is missing. */
function rank(entry: Entry, words: string[], whole: string): number | null {
	const title = plain(entry.title);
	if (title.startsWith(whole)) return 0;
	const starts = title.split(/[^\p{L}\p{N}]+/u);
	if (words.every((word) => starts.some((start) => start.startsWith(word)))) return 1;
	if (words.every((word) => title.includes(word))) return 2;
	const all = `${title}\n${plain(entry.detail)}\n${plain(entry.more ?? '')}`;
	return words.every((word) => all.includes(word)) ? 3 : null;
}

/** The kind with the best match comes first. Equal ones keep the order of KINDS. */
export function find(entries: Entry[], search: string): Found[] {
	const whole = plain(search).trim();
	const words = whole.split(/\s+/).filter(Boolean);
	if (!words.length) return [];
	const ranked = entries.flatMap((entry) => {
		const at = rank(entry, words, whole);
		return at === null ? [] : [{ entry, at }];
	});
	return [...Map.groupBy(ranked, ({ entry }) => entry.kind)]
		.map(([kind, list]) => {
			list.sort((a, b) => a.at - b.at || a.entry.title.localeCompare(b.entry.title, 'en', { numeric: true }));
			return { kind, best: list[0]!.at, entries: list.slice(0, PER_KIND).map(({ entry }) => entry) };
		})
		.sort((a, b) => a.best - b.best || KINDS.indexOf(a.kind) - KINDS.indexOf(b.kind))
		.map(({ kind, entries }) => ({ kind, entries }));
}
