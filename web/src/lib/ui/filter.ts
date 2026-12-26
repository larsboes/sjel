/** Filters for a list. They run on the server for the first page and in the browser after it. */

/** Every word must occur, in any order and in any of the fields. */
export function matcher(search: string): (...fields: string[]) => boolean {
	const words = search.toLowerCase().split(/\s+/).filter(Boolean);
	return (...fields) => {
		if (!words.length) return true;
		const text = fields.join('\n').toLowerCase();
		return words.every((word) => text.includes(word));
	};
}

export type Option = { value: string; label: string; count: number };
export const count = <T>(rows: T[], keep: (row: T) => boolean) => rows.reduce((n, row) => n + Number(keep(row)), 0);

export const options = <T>(filters: Record<string, [string, (row: T) => boolean]>, rows: T[]): Option[] =>
	Object.entries(filters).map(([value, [label, keep]]) => ({ value, label, count: count(rows, keep) }));
