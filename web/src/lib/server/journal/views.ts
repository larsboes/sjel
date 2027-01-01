import { entriesOf, monthOf, type Entry, type Logged } from '#lib/journal/log.js';
import { blocksOf, wordsOf } from '#lib/note/note.js';
import { matcher } from '#lib/ui/filter.js';
import { inVault, readable, resolver } from '../overview/notes.js';
import { object, ShapeError, text, type Of } from '../shape.js';

const shape = object({ id: text, type: text, summary: text, status: text, body: text });
export type JournalNote = Of<typeof shape>;
export function journalNote(value: unknown, path: string): JournalNote {
	const found = shape(value, path);
	if (found.id.split('/').some((part) => !part || part.startsWith('.') || part === 'Credentials')) throw new ShapeError(`${path} is not a journal note.`);
	return found;
}
export type Journal = { vault: string; root: string; notes: JournalNote[] };

const RECENT_DAYS = 7;
const MAX_FOUND = 50;
const pageOf = (id: string) => `/journal/${id.split('/').map(encodeURIComponent).join('/')}`;
const month = new Intl.DateTimeFormat('en-GB', { month: 'long', year: 'numeric', timeZone: 'UTC' });
const isMonth = ({ id }: { id: string }) => /^Monthly\/\d{4}-\d{2}$/.test(id);
const isYear = ({ id }: { id: string }) => /^Yearly\/\d{4}$/.test(id);

export const titleOf = (note: { id: string }) =>
	isMonth(note) ? month.format(new Date(`${note.id.slice(-7)}-01T12:00:00Z`)) : note.id.split('/').at(-1)!;
const rowOf = (note: JournalNote) => ({ title: titleOf(note), href: pageOf(note.id), summary: note.summary, status: note.status });
export type JournalRow = ReturnType<typeof rowOf>;

/** The notes by what they are, the newest month and year first. Nothing is left out: the rest stands under `other`. */
export function shelves({ notes }: Journal) {
	const newest = (list: JournalNote[]) => list.toSorted((a, b) => b.id.localeCompare(a.id));
	const isReflection = (note: JournalNote) => note.id.startsWith('Reflections/') && note.type !== 'moc';
	return {
		years: [...Map.groupBy(newest(notes.filter(isMonth)), ({ id }) => id.slice(8, 12))].map(([year, months]) => ({
			year,
			review: notes.some(({ id }) => id === `Yearly/${year}`) ? pageOf(`Yearly/${year}`) : '',
			months: months.map(rowOf)
		})),
		reflections: notes.filter(isReflection).map(rowOf),
		other: notes.filter((note) => !isMonth(note) && !isReflection(note) && !(isYear(note) && notes.some((one) => isMonth(one) && one.id.slice(8, 12) === note.id.slice(7)))).map(rowOf)
	};
}

type Shown = Logged & { /** An entry that waits for the Mac can be taken back. */ waiting: string };
/** The last days with an entry, the newest first. */
export function recentDays({ notes }: Journal, waiting: Entry[]) {
	const months = notes.filter(isMonth).toSorted((a, b) => b.id.localeCompare(a.id));
	const all: Shown[] = [...months.flatMap(({ body }) => entriesOf(body)).map((entry) => ({ ...entry, waiting: '' })), ...waiting.map(({ id, ...entry }) => ({ ...entry, waiting: id }))];
	return [...Map.groupBy(all.toSorted((a, b) => b.day.localeCompare(a.day) || a.time.localeCompare(b.time)), ({ day }) => day)]
		.slice(0, RECENT_DAYS)
		.map(([day, entries]) => ({ day, href: months.some(({ id }) => id === monthOf(day)) ? pageOf(monthOf(day)) : '', entries: entries.map((entry) => ({ ...entry, blocks: blocksOf(entry.text) })) }));
}

/** The notes that hold every word, with the place of the first one. */
export function find({ notes }: Journal, query: string) {
	const match = matcher(query);
	const first = query.trim().toLowerCase().split(/\s+/)[0]!;
	const found = notes.filter((note) => match(titleOf(note), note.summary, note.body)).toSorted((a, b) => Number(isMonth(b)) - Number(isMonth(a)) || b.id.localeCompare(a.id));
	return {
		total: found.length,
		rows: found.slice(0, MAX_FOUND).map((note) => {
			const plain = wordsOf(blocksOf(readable(note.body)));
			const at = plain.toLowerCase().indexOf(first);
			const from = Math.max(0, plain.lastIndexOf(' ', Math.max(0, at - 60)) + 1);
			return { ...rowOf(note), part: at < 0 ? '' : `${from ? '… ' : ''}${plain.slice(from, at + 120)}${at + 120 < plain.length ? ' …' : ''}` };
		})
	};
}

/** One note with the months beside it. `body` is the text that the page shows, which can still wait for the Mac. */
export function openNote(journal: Journal, id: string, body: string) {
	const links = journal.notes.map((note) => ({ id: `${journal.root}/${note.id}`, vault: journal.vault, href: pageOf(note.id) }));
	const months = journal.notes.filter(isMonth).map(({ id }) => id).sort();
	const at = months.indexOf(id);
	const beside = (other: string | undefined) => (at < 0 || !other ? null : { title: titleOf({ id: other }), href: pageOf(other) });
	return {
		title: titleOf({ id }),
		blocks: blocksOf(readable(body), resolver(journal.vault, links)),
		before: beside(months[at - 1]),
		after: beside(months[at + 1]),
		obsidian: journal.vault ? inVault(journal.vault, `${journal.root}/${id}`) : ''
	};
}
