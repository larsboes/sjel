export type RecordRow = {
	id: string;
	name: string;
	detail: string;
	/** The value of the menu above the list. */
	group: string;
	date: string;
	/** The last day, when it is another one. */
	until: string;
	/** The filter of this kind that is not a value of one field has this record. */
	picked: boolean;
	/** Every word of the record once, without accents and in lower case, for the search. */
	words: string;
};

export const plain = (text: string) => text.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase();
const collator = new Intl.Collator('en', { sensitivity: 'base', numeric: true });

/** `next` starts with today. What is over follows, the last one first. */
export type Order = 'name' | 'recent' | 'oldest' | 'next';
/** The value of that filter, also in the address. */
export const PICKED = '-';

/** What a list of places or people shows. Every word of the search must occur in the record. */
export function recordList(all: RecordRow[], search: string, filter: string, order: Order, today = '') {
	const wanted = plain(search).split(/\s+/).filter(Boolean);
	const found = all.filter((row) => wanted.every((word) => row.words.includes(word)));
	const byDate = (a: RecordRow, b: RecordRow) => {
		// A record without a date comes last in both orders.
		if (order === 'name') return 0;
		if (!a.date || !b.date) return Number(!a.date) - Number(!b.date);
		const [over, overB] = [(a.until || a.date) < today, (b.until || b.date) < today];
		if (order === 'next' && over !== overB) return Number(over) - Number(overB);
		return order === 'recent' || (order === 'next' && over) ? collator.compare(b.date, a.date) : collator.compare(a.date, b.date);
	};
	const groups = Map.groupBy(found.map((row) => row.group).filter(Boolean), (value) => value);
	return {
		total: all.length,
		rows: found
			.filter((row) => !filter || (filter === PICKED ? row.picked : row.group === filter))
			.sort((a, b) => byDate(a, b) || collator.compare(a.name, b.name)),
		picked: found.filter((row) => row.picked).length,
		options: [...groups].map(([value, { length }]) => ({ value, label: value, count: length })).sort((a, b) => collator.compare(a.label, b.label))
	};
}
