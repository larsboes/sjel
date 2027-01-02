import type { Database } from 'bun:sqlite';
import { entriesOf, monthOf, type Entry, type Logged } from '#lib/journal/log.js';
import { blocksOf, wordsOf } from '#lib/note/note.js';
import { isDate } from '#lib/trips/time.js';
import { matcher } from '#lib/ui/filter.js';
import { inVault, nameOf, readable, resolver } from '../overview/notes.js';
import { object, ShapeError, text, type Of } from '../shape.js';

const shape = object({ id: text, type: text, summary: text, status: text, body: text });
export type JournalNote = Of<typeof shape>;
export function journalNote(value: unknown, path: string): JournalNote {
	const found = shape(value, path);
	if (found.id.split('/').some((part) => !part || part.startsWith('.') || part === 'Credentials')) throw new ShapeError(`${path} is not a journal note.`);
	return found;
}
export type Journal = { vault: string; linkVault?: string; root: string; notes: JournalNote[] };

const RECENT_DAYS = 7;
const MAX_FOUND = 50;
const pageOf = (id: string) => `/journal/${id.split('/').map(encodeURIComponent).join('/')}`;
const month = new Intl.DateTimeFormat('en-GB', { month: 'long', year: 'numeric', timeZone: 'UTC' });
const isMonth = ({ id }: { id: string }) => /^Monthly\/\d{4}-(0[1-9]|1[0-2])$/.test(id);
const isDay = ({ id }: { id: string }) => id.startsWith('Daily/') && isDate(id.slice(6));
const isWeek = ({ id }: { id: string }) => /^Weekly\/\d{4}-W(0[1-9]|[1-4]\d|5[0-3])$/.test(id);
const isYear = ({ id }: { id: string }) => /^Yearly\/\d{4}$/.test(id);

export const titleOf = (note: { id: string }) =>
	isMonth(note) ? month.format(new Date(`${note.id.slice(-7)}-01T12:00:00Z`)) : nameOf(note.id);
const rowOf = (note: JournalNote) => ({ title: titleOf(note), href: pageOf(note.id), summary: note.summary, status: note.status });
export type JournalRow = ReturnType<typeof rowOf>;

/** The notes by what they are, the newest month and year first. Nothing is left out: the rest stands under `other`. */
export function shelves({ notes }: Journal) {
	const newest = (list: JournalNote[]) => list.toSorted((a, b) => b.id.localeCompare(a.id));
	const isReflection = (note: JournalNote) => note.id.startsWith('Reflections/') && note.type !== 'moc';
	const history = (matches: (note: JournalNote) => boolean, group: (note: JournalNote) => string) =>
		[...Map.groupBy(newest(notes.filter(matches)), group)].map(([period, entries]) => ({ period, rows: entries.map(rowOf) }));
	return {
		years: [...Map.groupBy(newest(notes.filter(isMonth)), ({ id }) => id.slice(8, 12))].map(([year, months]) => ({
			year,
			review: notes.some(({ id }) => id === `Yearly/${year}`) ? pageOf(`Yearly/${year}`) : '',
			months: months.map(rowOf)
		})),
		daily: history(isDay, ({ id }) => titleOf({ id: `Monthly/${id.slice(6, 13)}` })),
		weekly: history(isWeek, ({ id }) => id.slice(7, 11)),
		reflections: notes.filter(isReflection).map(rowOf),
		other: notes.filter((note) => !isMonth(note) && !isDay(note) && !isWeek(note) && !isReflection(note) &&
			!(isYear(note) && notes.some((one) => isMonth(one) && one.id.slice(8, 12) === note.id.slice(7)))).map(rowOf)
	};
}

type Shown = Logged & { /** An entry that waits for the Mac can be taken back. */ waiting: string };
/** The last days with an entry, the newest first. */
export function recentDays(journal: Journal, waiting: Entry[], db?: Database) {
	const { notes } = journal;
	const resolve = journalLinks(journal, db);
	const months = notes.filter(isMonth).toSorted((a, b) => b.id.localeCompare(a.id));
	const all: Shown[] = [...months.flatMap(({ body }) => entriesOf(body)).map((entry) => ({ ...entry, waiting: '' })), ...waiting.map(({ id, ...entry }) => ({ ...entry, waiting: id }))];
	return [...Map.groupBy(all.toSorted((a, b) => b.day.localeCompare(a.day) || a.time.localeCompare(b.time)), ({ day }) => day)]
		.slice(0, RECENT_DAYS)
		.map(([day, entries]) => ({ day, href: months.some(({ id }) => id === monthOf(day)) ? pageOf(monthOf(day)) : '', entries: entries.map((entry) => ({ ...entry, blocks: blocksOf(entry.text, resolve) })) }));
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

/** A qualified link outside the journal must not select a journal note with the same filename. */
function journalLinks({ root, vault, linkVault, notes }: Journal, db?: Database) {
	const origin = linkVault || vault;
	const outside = resolver(origin, []);
	const links = new Map<string, string | null>();
	function add(path: string, href: string) {
		const previous = links.get(path);
		links.set(path, previous === undefined || previous === href ? href : null);
	}
	for (const { id } of notes) {
		const href = pageOf(id);
		add(id, href);
		add(nameOf(id), href);
		add(`${root}/${id}`, href);
		if (id.startsWith('Daily/') || id.startsWith('Weekly/')) add(`Archive/Journal/${id}`, href);
	}
	if (db) {
		// Read only the original paths. Only links in the displayed text reach the browser.
		const records = db.query<{ id: string; source: string; route: string }, []>(`
			select id, source, 'gear' as route from items
			union all select id, source, 'places' from places
			union all select id, source, 'people' from people
			union all select id, source, 'trips' from trips where id not in (select trip_id from trip_deleted)
		`).all();
		for (const { id, source, route } of records) {
			if (source.startsWith('app:') || id.startsWith('app:')) continue;
			const path = source.replace(/\.md$/, '').normalize('NFC');
			const href = `/${route}/${encodeURIComponent(id)}`;
			add(path, href);
			add(nameOf(path), href);
		}
	}
	return (target: string) => {
		try {
			if (target.startsWith('obsidian://open?')) {
				const params = new URL(target).searchParams;
				const path = params.get('file')?.split('#')[0]?.replace(/\.md$/, '').normalize('NFC');
				if (path && (params.get('vault') === origin || /^Archive\/Journal\/(Daily|Weekly)\//.test(path))) return links.get(path) ?? target;
				return target;
			}
			const path = decodeURIComponent(target.split('#')[0]!).replace(/\.md$/, '').normalize('NFC');
			return links.get(path) ?? outside(target);
		} catch {
			return null;
		}
	};
}

/** The neighbours stay in the same series. The text may still be waiting for the Mac. */
export function openNote(journal: Journal, id: string, body: string, db?: Database) {
	const series = [isDay, isWeek, isMonth, isYear].find((matches) => matches({ id }));
	const ordered = series ? journal.notes.filter(series).map(({ id }) => id).sort() : [];
	const at = ordered.indexOf(id);
	const beside = (other: string | undefined) => (at < 0 || !other ? null : { title: titleOf({ id: other }), href: pageOf(other) });
	return {
		title: titleOf({ id }),
		blocks: blocksOf(readable(body), journalLinks(journal, db)),
		before: beside(ordered[at - 1]),
		after: beside(ordered[at + 1]),
		obsidian: journal.vault ? inVault(journal.vault, `${journal.root}/${id}`) : ''
	};
}
