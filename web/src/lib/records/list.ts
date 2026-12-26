export type RecordRow = {
	id: string;
	name: string;
	detail: string;
	/** The value of the menu above the list. */
	group: string;
	date: string;
	/** Every word of the record once, without accents and in lower case, for the search. */
	words: string;
};

export const plain = (text: string) => text.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase();
const collator = new Intl.Collator('en', { sensitivity: 'base', numeric: true });

/** What a list of places or people shows. Every word of the search must occur in the record. */
export function recordList(all: RecordRow[], search: string, filter: string, recent: boolean) {
	const wanted = plain(search).split(/\s+/).filter(Boolean);
	const found = all.filter((row) => wanted.every((word) => row.words.includes(word)));
	const groups = Map.groupBy(found.map((row) => row.group).filter(Boolean), (value) => value);
	return {
		total: all.length,
		rows: found
			.filter((row) => !filter || row.group === filter)
			.sort((a, b) => (recent ? collator.compare(b.date, a.date) : 0) || collator.compare(a.name, b.name)),
		options: [...groups].map(([value, { length }]) => ({ value, label: value, count: length })).sort((a, b) => collator.compare(a.label, b.label))
	};
}
