/** What the owner wrote in the app and the Mac has not written into the journal yet. */
import type { Database } from 'bun:sqlite';
import type { Entry } from '#lib/journal/log.js';
import { isDate } from '#lib/trips/time.js';
import { RequestError } from '../body.js';
import { readAs, settledText, TextQueue } from '../note-texts.js';
import { filled, list, object, text } from '../shape.js';

export const MAX_ENTRY = 20_000;
const given = object({ id: filled, day: filled, time: text, text: filled });
const settled = object({ entries: list(filled), texts: list(settledText) });

export const journalTexts = new TextQueue('journal_text');
export const waitingEntries = (db: Database) => db.query<Entry, []>('select id, day, time, text from journal_entries order by day, time, rowid').all();

/** The same entry again changes nothing, so a lost answer can be sent once more. Other words under the same ID are refused, never dropped. */
export function giveEntry(db: Database, body: unknown, now = Date.now()): { id: string } {
	const entry = readAs(given, body);
	if (!/^[0-9a-f-]{36}$/.test(entry.id)) throw new RequestError(422, 'The entry needs an ID.');
	// The phone can be a time zone ahead of this server.
	if (!isDate(entry.day) || Date.parse(entry.day) > now + 86_400_000) throw new RequestError(422, 'Choose today or an earlier day.');
	if (entry.time && !/^([01]\d|2[0-3]):[0-5]\d$/.test(entry.time)) throw new RequestError(422, 'The time is not valid.');
	const words = entry.text.trim();
	if (!words || words.includes('\0') || words.length > MAX_ENTRY) throw new RequestError(422, `Enter between 1 and ${MAX_ENTRY} characters.`);
	const { changes } = db.query('insert or ignore into journal_entries values (?, ?, ?, ?)').run(entry.id, entry.day, entry.time, words);
	// The time is that of the second try, so it can differ.
	if (!changes && !db.query('select 1 from journal_entries where id = ? and day = ? and text = ?').get(entry.id, entry.day, words))
		throw new RequestError(409, 'The first version of this entry is saved already. Save again to keep this one too.');
	return { id: entry.id };
}

export function dropEntry(db: Database, body: unknown): { dropped: true } {
	const { id } = readAs(object({ id: filled }), body);
	if (!db.query('delete from journal_entries where id = ?').run(id).changes) throw new RequestError(409, 'The Mac wrote this entry already. Change it in its month.');
	return { dropped: true };
}

/** The Mac sends this after the new journal, so an entry never disappears in between. */
export function settleJournal(db: Database, body: unknown): { settled: number } {
	const { entries, texts } = readAs(settled, body);
	return db.transaction(() => ({
		settled: journalTexts.settle(db, texts) + entries.reduce((count, id) => count + db.query('delete from journal_entries where id = ?').run(id).changes, 0)
	}))();
}
