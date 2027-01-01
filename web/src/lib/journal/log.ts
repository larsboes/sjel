/** The log of a month: one list item for each entry, with its day. The Mac writes it and the page reads it. */
export type Entry = { id: string; day: string; /** `14:05`, or empty for an earlier day. */ time: string; text: string };
export type Logged = Omit<Entry, 'id'>;

const ITEM = /^- (\d{4}-\d{2}-\d{2})(?: (\d{2}:\d{2}))? (.*)$/;
const SECTION = /^## Log[ \t]*$/m;

/** The note of the month that holds this day. */
export const monthOf = (day: string) => `Monthly/${day.slice(0, 7)}`;

/** More lines belong to the item when they are indented. */
export const lineOf = ({ day, time, text }: Logged) =>
	`- ${day}${time && ` ${time}`} ${text.trim().split(/\r?\n/).map((line, i) => (i && line.trim() ? `  ${line.trimEnd()}` : line.trim())).join('\n')}`;

/** The note with the entry at the end of its log. A note without a log gets one. */
export function withEntry(note: string, entry: Logged): string {
	const found = SECTION.exec(note);
	if (!found) return `${note.trimEnd()}\n\n## Log\n\n${lineOf(entry)}\n`;
	const from = found.index + found[0].length;
	const next = note.slice(from).search(/^#{1,2} /m);
	const until = next < 0 ? note.length : from + next;
	const log = note.slice(from, until).trim();
	return `${note.slice(0, from)}\n\n${log && `${log}\n`}${lineOf(entry)}\n${next < 0 ? '' : `\n${note.slice(until)}`}`;
}

/** The entries with a day, in the order of the note. */
export function entriesOf(note: string): Logged[] {
	const entries: Logged[] = [];
	let open = false;
	for (const line of note.split(/\r?\n/)) {
		const item = ITEM.exec(line);
		if (item) entries.push({ day: item[1]!, time: item[2] ?? '', text: item[3]! });
		else if (open && (!line.trim() || /^ {2}/.test(line))) entries.at(-1)!.text += `\n${line.slice(2)}`;
		open = Boolean(item) || (open && (!line.trim() || /^ {2}/.test(line)));
	}
	return entries.map((entry) => ({ ...entry, text: entry.text.trim() }));
}
