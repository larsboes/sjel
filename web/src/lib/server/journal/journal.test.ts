import { Database } from 'bun:sqlite';
import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { journalNotes, writeJournal } from '../../../../journal.js';
import { entriesOf, lineOf, withEntry } from '#lib/journal/log.js';
import { migrate } from '../database.js';
import { SCHEMAS } from '../overview/schemas.js';
import { records } from '../records/migrations.js';
import { trips } from '../trips/migrations.js';
import { dropEntry, giveEntry, journalTexts, settleJournal, waitingEntries } from './edits.js';
import { journal } from './migrations.js';
import { find, openNote, recentDays, shelves } from './views.js';

const NOW = Date.parse('2031-03-02T10:00:00Z');
const ID = '11111111-1111-4111-8111-111111111111';
const entry = { id: ID, day: '2031-03-02', time: '09:05', text: 'Saw a heron.\n\n## Not a heading\n- and a frog' };
let db: Database;
let vault: string;
let folder: string;
const put = (id: string, text: string) => {
	mkdirSync(join(folder, id, '..'), { recursive: true });
	writeFileSync(join(folder, `${id}.md`), text);
};
const read = (id: string) => readFileSync(join(folder, `${id}.md`), 'utf8');
const status = (work: () => unknown) => {
	try {
		work();
	} catch (error) {
		return (error as { status: number }).status;
	}
	return 200;
};
beforeEach(() => {
	db = new Database(':memory:', { strict: true });
	migrate(db, [journal]);
	vault = mkdtempSync(join(tmpdir(), 'sjel-journal-'));
	folder = join(vault, 'Journal');
	mkdirSync(join(vault, '.obsidian'));
	mkdirSync(folder);
});
afterEach(() => rmSync(vault, { recursive: true }));

test('an entry of several lines comes back as it was, and stays inside the log', () => {
	const note = '# March 2031\n\n## Log\n\n- 2031-03-01 First\n\n## Plans\n\nSwim\n';
	const after = withEntry(note, entry);
	expect(after).toBe(`# March 2031\n\n## Log\n\n- 2031-03-01 First\n${lineOf(entry)}\n\n## Plans\n\nSwim\n`);
	expect(entriesOf(after)).toEqual([{ day: '2031-03-01', time: '', text: 'First' }, { day: entry.day, time: entry.time, text: entry.text }]);
	expect(withEntry('# March\n\nText', { ...entry, text: 'A' })).toBe('# March\n\nText\n\n## Log\n\n- 2031-03-02 09:05 A\n');
	expect(withEntry('## Log', { ...entry, text: 'A' })).toBe('## Log\n\n- 2031-03-02 09:05 A\n');
});

test('an entry waits, can be sent twice, and can be taken back', () => {
	giveEntry(db, entry, NOW);
	giveEntry(db, { ...entry, time: '09:06' }, NOW);
	expect(waitingEntries(db)).toEqual([entry]);
	// The answer got lost, and the owner wrote on. The new words must not disappear behind an OK.
	expect(status(() => giveEntry(db, { ...entry, text: `${entry.text}\nAnd a fox` }, NOW))).toBe(409);
	expect(status(() => giveEntry(db, { ...entry, day: '2031-03-01' }, NOW))).toBe(409);
	expect(waitingEntries(db)).toEqual([entry]);
	for (const wrong of [{ day: '2031-03-05' }, { day: '2031-02-30' }, { time: '25:00' }, { text: '  ' }, { text: 'x'.repeat(20_001) }, { id: 'x' }])
		expect(status(() => giveEntry(db, { ...entry, ...wrong }, NOW))).toBe(422);
	dropEntry(db, { id: ID });
	expect(status(() => dropEntry(db, { id: ID }))).toBe(409);
});

test('the Mac makes the month, writes an entry once, and settles it', () => {
	giveEntry(db, entry, NOW);
	const waiting = { entries: waitingEntries(db), texts: [] };
	expect(writeJournal(folder, waiting)).toEqual({ entries: [ID], texts: [] });
	const first = read('Monthly/2031-03');
	expect(first).toContain('# March 2031\n\n## Log\n\n- 2031-03-02 09:05 Saw a heron.\n');
	// The answer got lost, so the same entry comes again.
	const done = writeJournal(folder, waiting);
	expect(read('Monthly/2031-03')).toBe(first);
	expect(settleJournal(db, done)).toEqual({ settled: 1 });
	expect(waitingEntries(db)).toEqual([]);
	expect(readdirSync(join(folder, 'Monthly'))).toEqual(['2031-03.md']);
});

test('a text and an entry for the same month both arrive, and a changed note stays', () => {
	const header = '---\r\ntype: journal\r\n---\r\n';
	put('Monthly/2031-03', `${header}Old\r\n`);
	const { notes } = journalNotes(folder);
	journalTexts.give(db, notes, { note: 'Monthly/2031-03', was: 'Old\r\n', body: 'New\n\nText' });
	giveEntry(db, { ...entry, text: 'Heron' }, NOW);
	const all = () => ({ entries: waitingEntries(db), texts: journalTexts.waiting(db) });
	const done = writeJournal(folder, all());
	expect(done.texts[0]!.problem).toBeUndefined();
	expect(read('Monthly/2031-03')).toBe(`${header}New\r\n\r\nText\r\n\r\n## Log\r\n\r\n- 2031-03-02 09:05 Heron\r\n`);
	settleJournal(db, done);

	put('Monthly/2031-03', 'Newer');
	journalTexts.give(db, notes, { note: 'Monthly/2031-03', was: 'Old\r\n', body: 'Mine' });
	settleJournal(db, writeJournal(folder, all()));
	expect(read('Monthly/2031-03')).toBe('Newer');
	expect(journalTexts.of(db, 'Monthly/2031-03')).toMatchObject({ body: 'Mine', problem: 'The note changed on the Mac.' });
});

test('every note is sent, also with a broken header, and nothing outside the folder is read or written', () => {
	put('Journal', '---\ntype: moc\n---\n');
	put('Reflections/Broken', '---\ntype: [\n---\nText');
	put('Reflections/Plain', 'No header');
	put('.hidden/Note', 'x');
	writeFileSync(join(vault, 'Outside.md'), 'Secret');
	symlinkSync(vault, join(folder, 'Link'));
	const sent = journalNotes(folder);
	expect([sent.vault.startsWith('sjel-journal-'), sent.root]).toEqual([true, 'Journal']);
	expect(sent.notes.map(({ id, body }) => [id, body])).toEqual([['Journal', ''], ['Reflections/Broken', 'Text'], ['Reflections/Plain', 'No header']]);
	for (const note of ['Link/Outside', '../Outside', '.hidden/Note'])
		expect(writeJournal(folder, { entries: [], texts: [{ note, id: '1', was: 'Secret', body: 'Mine' }] }).texts[0]!.problem).toBe('The note is not there any more.');
	expect(readFileSync(join(vault, 'Outside.md'), 'utf8')).toBe('Secret');
	// A folder that moved must not empty the journal in the app.
	expect(() => journalNotes(join(vault, 'None'))).toThrow();
	rmSync(folder, { recursive: true });
	mkdirSync(folder);
	expect(() => journalNotes(folder)).toThrow('no notes');
});

test('no note is left out of the page, and links stay in the journal where they can', () => {
	const note = (id: string, body = '', more: object = {}) => ({ id, type: 'journal', summary: '', status: '', body, ...more });
	const all = {
		vault: 'Den', root: 'Journal',
		notes: [
			note('Journal', '', { type: 'moc' }), note('Monthly/2031-02', '# February\n\n[[Journal/Reflections/Calm|calm]] [[2031-03]] [[Atlas/Pier]]'),
			note('Monthly/2031-03', `## Log\n\n${lineOf({ ...entry, text: 'Cold WATER' })}`), note('Yearly/2031'), note('Yearly/2029'), note('Reflections/Calm'), note('Reflections/Reflections', '', { type: 'moc' })
		]
	};
	const { years, reflections, other } = shelves(all);
	expect(years).toMatchObject([{ year: '2031', review: '/journal/Yearly/2031', months: [{ title: 'March 2031' }, { title: 'February 2031' }] }]);
	expect(reflections.map(({ title }) => title)).toEqual(['Calm']);
	expect(other.map(({ title }) => title)).toEqual(['Journal', '2029', 'Reflections']);
	const open = openNote(all, 'Monthly/2031-02', all.notes[1]!.body);
	expect(open).toMatchObject({ title: 'February 2031', before: null, after: { title: 'March 2031' } });
	expect(open.blocks[0]!.type === 'text' && open.blocks[0]!.spans.flatMap(({ href }) => href ?? [])).toEqual([
		'/journal/Reflections/Calm', '/journal/Monthly/2031-03', 'obsidian://open?vault=Den&file=Atlas%2FPier'
	]);
	expect(find(all, 'water cold')).toMatchObject({ total: 1, rows: [{ title: 'March 2031', part: 'Log 2031-03-02 09:05 Cold WATER' }] });
	expect(find({ ...all, notes: [note('A', '> [!tip] Sea\n> - one\n> - [[B|two]]\n\n---\n\n| a | b |\n|---|---|\n| c | d |')] }, 'sea').rows[0]!.part).toBe('Sea: one · two a b · c d');
	const days = recentDays(all, [{ ...entry, time: '08:00', text: 'Early' }, { ...entry, id: '2', day: '2031-04-01' }]);
	expect(days.map(({ day, href, entries }) => [day, href, entries.map(({ waiting }) => waiting)])).toEqual([
		['2031-04-01', '', ['2']], ['2031-03-02', '/journal/Monthly/2031-03', [ID, '']]
	]);
});

test('daily and weekly history has its own neighbours, and unusual names remain visible', () => {
	for (const id of ['Daily/2030-12-31', 'Daily/2031-01-03', 'Daily/2031-01-01', 'Weekly/2030-W52', 'Weekly/2031-W01',
		'Weekly/Overview', 'Daily/2031-02-29', 'Monthly/2031-13']) put(id, '');
	const all = journalNotes(folder);
	const { daily, weekly, other } = shelves(all);
	expect(daily).toMatchObject([
		{ period: 'January 2031', rows: [{ title: '2031-01-03' }, { title: '2031-01-01' }] },
		{ period: 'December 2030', rows: [{ href: '/journal/Daily/2030-12-31' }] }
	]);
	expect(weekly.map(({ period }) => period)).toEqual(['2031', '2030']);
	expect(other.map(({ title }) => title)).toEqual(['2031-02-29', '2031-13', 'Overview']);
	expect(openNote(all, 'Daily/2031-01-01', '')).toMatchObject({ before: { title: '2030-12-31' }, after: { title: '2031-01-03' } });
	expect(openNote(all, 'Weekly/2030-W52', '')).toMatchObject({ before: null, after: { title: '2031-W01' } });
});

test('moving out of the vault keeps archive and record links in the app and other notes in Obsidian', () => {
	migrate(db, [records, trips]);
	for (const [table, id, path] of [
		['items', 'a', 'Atlas/Items/Compass.md'], ['places', 'b', 'Atlas/Places/Pier.md'],
		['people', 'c', 'Atlas/People/Pier.md'], ['trips', 'd', 'Atlas/Trips/Sail.md'],
		['items', 'e', 'app:Only'], ['trips', 'f', 'Atlas/Trips/Old.md'], ['people', 'g', 'Atlas/People/Unrelated.md']
	] as const) db.run(`insert into ${table} values (?, ?, 'Name', '{}', '', '[]', '{}', 'hash', '')`, [id, path]);
	db.run("insert into trip_deleted values ('f', '')");
	put('Daily/2031-01-01', '');
	put('Weekly/2031-W01', '');
	put('Reflections/Compass', '');
	const raw = { ...journalNotes(folder), vault: '' };
	expect(SCHEMAS.journal(raw, '').linkVault).toBe('');
	const all = SCHEMAS.journal({ ...raw, linkVault: 'Den' }, '');
	const archived = 'obsidian://open?vault=Archive%20Vault&file=Archive%2FJournal%2F';
	const body = [
		'[[Archive/Journal/Daily/2031-01-01]] [[Archive/Journal/Weekly/2031-W01]]',
		`[day](${archived}Daily%2F2031-01-01.md) [week](${archived}Weekly%2F2031-W01) [missing](${archived}Daily%2F2031-01-02)`,
		'[[Journal/Reflections/Compass]] [[Knowledge/Compass]] [[Atlas/Items/Compass]] [[Atlas/Places/Pier]] [[Atlas/People/Pier]]',
		'[[Sail]] [[Pier]] [[Only]] [[Old]] [[2031-W01]]'
	].join(' ');
	const shown = openNote(all, 'Daily/2031-01-01', body, db);
	expect(shown.obsidian).toBe('');
	expect(JSON.stringify(shown)).not.toContain('Unrelated');
	const block = shown.blocks[0]!;
	expect(block.type === 'text' && block.spans.flatMap(({ href }) => href ?? [])).toEqual([
		'/journal/Daily/2031-01-01', '/journal/Weekly/2031-W01', '/journal/Daily/2031-01-01', '/journal/Weekly/2031-W01',
		`${archived}Daily%2F2031-01-02`, '/journal/Reflections/Compass', 'obsidian://open?vault=Den&file=Knowledge%2FCompass',
		'/gear/a', '/places/b', '/people/c', '/trips/d', 'obsidian://open?vault=Den&file=Pier',
		'obsidian://open?vault=Den&file=Only', 'obsidian://open?vault=Den&file=Old', '/journal/Weekly/2031-W01'
	]);
	expect(recentDays(all, [{ ...entry, text: '[[Sail]]' }], db)[0]!.entries[0]!.blocks).toMatchObject([{ spans: [{ href: '/trips/d' }] }]);
});
