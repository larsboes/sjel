import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';
import { notifyChange } from '../events.js';
import { decisions } from '../explore/changes.js';
import { readingTitle } from '#lib/reading.js';
import { asText, linkTarget, webAddress, type Fields } from '../gear/items.js';
import { FIELDS, isNoteKind, MOST_IN_FOCUS, type Field, type RecordKind } from './fields.js';
import { isPictureId } from '../life/pictures.js';
import { hashOf } from './import.js';
import { readTrip } from '../trips/service.js';
import { ZONE } from '#lib/overview-time.js';
import { parseRanges, rangeText } from '#lib/hours.js';
import { addDays, daysBetween, isDate, localTime } from '#lib/trips/time.js';
import { isEvery, nextDay, openSteps } from '#lib/tasks/repeat.js';
import { appendCapture, readingCapture, readingTaken, type Reading } from './reading.js';

const refuse = (status: number, message: string): never => {
	throw new RequestError(status, message);
};
const STALE = 'This changed in the meantime. Nothing was saved. Load it again to see it.';

// --- Values ----------------------------------------------------------------------------------------

const LONGEST: Partial<Record<Field['type'], number>> = { long: 4000, address: 2000 };
const LONGEST_VALUE = 500;
const LONGEST_NAME = 200;
export const LONGEST_TEXT = 200_000;
/** Types whose stored value is a list. */
const LISTS = new Set<Field['type']>(['words', 'list', 'point', 'records', 'links', 'days', 'ranges']);
const isDay = (text: string) => {
	const date = new Date(`${text}T00:00:00Z`);
	return /^\d{4}-\d\d-\d\d$/.test(text) && !Number.isNaN(date.getTime()) && date.toISOString().startsWith(text);
};
const isTime = (text: string) => /^([01]\d|2[0-3]):[0-5]\d$/.test(text);
/** A page of the app, such as `/trips/7`. `//` would name another site. */
const isPage = (text: string) => /^\/(?![/\\])[^\s\\]*$/.test(text);

/** The words of a changed list. A form shows a link as the name of its note, so a word that is still there keeps its link. */
function keepLinks(words: string[], stored: unknown): unknown[] {
	const links = Array.isArray(stored) ? stored.filter((v) => typeof v === 'string' && linkTarget(v) !== asText(v)) : [];
	return words.flatMap((word) => {
		const same = links.filter((link) => linkTarget(link).toLowerCase() === word.toLowerCase());
		return same.length ? same : [word];
	});
}

/** The new value as it is stored. Undefined removes the field, as the native apps do. */
function check(field: Field, value: unknown, stored: unknown, recordName: string): unknown {
	const { label, type } = field;
	if (type === 'words' || type === 'list') {
		if (!Array.isArray(value) || !value.every((v) => typeof v === 'string' && v.length <= LONGEST_VALUE))
			return refuse(422, `${label} must be a list of words.`);
		const words = [...new Set(value.map((v) => v.trim()).filter(Boolean))];
		return keepLinks(type === 'list' ? words : [...new Set(words.map((v) => v.toLowerCase()))].sort(), stored);
	}
	if (type === 'records' || type === 'links') {
		if (!Array.isArray(value) || !value.every((v) => typeof v === 'string' && v.length <= LONGEST_VALUE)) return refuse(422, `${label} must be a list.`);
		const entries = [...new Set(value.map((v) => v.trim()).filter(Boolean))];
		if (type === 'links' && !entries.every((v) => isPage(v) || webAddress(v))) return refuse(422, `${label} takes pages of the app and web addresses.`);
		return entries.length ? entries : undefined;
	}
	if (type === 'days') {
		if (!Array.isArray(value) || value.length > 1000 || !value.every((v) => typeof v === 'string')) return refuse(422, `${label} must be a list of dates.`);
		const days = [...new Set(value.map((v) => v.trim()).filter(Boolean))].sort().reverse();
		if (!days.every(isDay)) return refuse(422, `${label} must be a list of dates.`);
		return days.length ? days : undefined;
	}
	if (type === 'ranges') {
		const ranges = parseRanges(value) ?? refuse(422, `${label} must be a list of times, such as 09:00-17:00.`);
		return ranges.length ? ranges.map(rangeText) : undefined;
	}
	if (typeof value !== 'string') return refuse(422, `${label} must be a text.`);
	const text = value.trim();
	if (text.length > (LONGEST[type] ?? LONGEST_VALUE)) return refuse(422, `${label} is too long.`);
	// Only its first entry would show, so the rest would be lost without a word.
	if (!LISTS.has(type) && typeof stored === 'object' && stored !== null)
		return refuse(409, `${label} holds a list, which this page cannot change.`);
	if (type === 'shelf') {
		const shelf = text.replace(/[[\]|#^]/g, '').trim();
		if (shelf.toLowerCase() === recordName.toLowerCase()) return refuse(422, 'An item cannot be its own shelf.');
		return shelf ? `[[${shelf}]]` : undefined;
	}
	if (!text) return undefined;
	switch (type) {
		case 'whole':
			return /^\d{1,7}$/.test(text) ? Number(text) : refuse(422, `${label} must be a whole number.`);
		case 'offset':
			return /^-?\d{1,6}$/.test(text) ? Number(text) : refuse(422, `${label} must be a whole number.`);
		case 'year':
			return /^(19|20|21)\d\d$/.test(text) ? Number(text) : refuse(422, `${label} must be a year.`);
		case 'picture':
			return isPictureId(text) ? text : refuse(422, `${label} must be the ID of a picture.`);
		case 'number':
			return /^\d{1,7}([.,]\d{1,2})?$/.test(text) ? Number(text.replace(',', '.')) : refuse(422, `${label} must be a number.`);
		case 'date':
			return isDay(text) ? text : refuse(422, `${label} must be a date.`);
		case 'time':
			return isTime(text) ? text : refuse(422, `${label} must be a time, such as 19:30.`);
		case 'moment': {
			const [day = '', time = '', ...rest] = text.split('T');
			return isDay(day) && isTime(time) && !rest.length ? text : refuse(422, `${label} must be a date with a time.`);
		}
		case 'point': {
			const parts = /^(-?\d{1,3}(?:\.\d+)?)\s*,\s*(-?\d{1,3}(?:\.\d+)?)$/.exec(text);
			const [lat, lon] = [Number(parts?.[1]), Number(parts?.[2])];
			return Math.abs(lat) <= 90 && Math.abs(lon) <= 180
				? [lat, lon]
				: refuse(422, `${label} must be two numbers, such as 50.7, 7.1.`);
		}
		case 'address':
			return webAddress(text) ? text : refuse(422, `${label} must be a web address that starts with https.`);
		case 'choice': {
			const word = text.toLowerCase();
			return field.choices!.includes(word) ? word : refuse(422, `${label} has no such choice.`);
		}
		case 'word':
			return text.toLowerCase();
		default:
			return text;
	}
}

/** The value as a form shows it. Equal means that the stored value stays, such as a link with a folder. */
export function shown(field: Field, value: unknown): string {
	const { type } = field;
	if (type === 'point') return Array.isArray(value) ? value.map(asText).join(', ') : asText(value);
	if (LISTS.has(type)) {
		const words = Array.isArray(value) ? value.map(linkTarget).filter(Boolean) : [];
		return JSON.stringify(type === 'words' ? words.map((v) => v.toLowerCase()).sort() : words);
	}
	const text = field.linked ? linkTarget(value) : asText(value);
	return type === 'choice' || type === 'word' ? text.toLowerCase() || (field.unset ?? '') : text;
}

// --- Rows ------------------------------------------------------------------------------------------

type Link = Record<string, unknown> & { in: string };
type Row = { id: string; source: string; name: string; fields: string; text: string; links: string; extra: string; hash: string; imported_at: string };

/** The same revision that an import of this record would give. */
const revisionOf = ({ id, source, name, fields, text, links, extra }: Omit<Row, 'hash'>) =>
	hashOf({ ...JSON.parse(extra), id, source, name, fields: JSON.parse(fields), text, links: JSON.parse(links) });

/** The kind is one of KINDS and never text from a request, so it can name a table. */
const stored = (db: Database, kind: RecordKind, id: string) =>
	db.query<Row, [string]>(`select * from ${kind} where id = ?`).get(id);

/** Replaces, adds or removes one row and keeps the row from before, so that every change can go back. */
function write(db: Database, change: { kind: RecordKind; login: string; batch: string }, before: Row | null, after: Row | null): void {
	const { kind, login, batch } = change;
	const id = (after ?? before)!.id;
	const { changes } = !after
		? db.query(`delete from ${kind} where id = ? and hash = ?`).run(id, before!.hash)
		: before
			? db
					.query(`update ${kind} set name = ?, fields = ?, text = ?, links = ?, hash = ? where id = ? and hash = ?`)
					.run(after.name, after.fields, after.text, after.links, after.hash, id, before.hash)
			: db
					.query(`insert into ${kind} (id, source, name, fields, text, links, extra, hash, imported_at) values (?, ?, ?, ?, ?, ?, ?, ?, ?)`)
					.run(id, after.source, after.name, after.fields, after.text, after.links, after.extra, after.hash, after.imported_at);
	if (changes !== 1) refuse(409, STALE);
	db.query(
		`insert into record_changes (batch, kind, record_id, changed_at, login, before, revision_after) values (?, ?, ?, ?, ?, ?, ?)`
	).run(batch, kind, id, new Date().toISOString(), login, before && JSON.stringify(before), after?.hash ?? null);
	notifyChange('records', kind);
}

/** The app edits a kind only after the vault has given it away. */
export const canEdit = (db: Database, kind: RecordKind) =>
	db.query<{ owner: string }, [string]>('select owner from record_owners where kind = ?').get(kind)?.owner === 'app';

function checkOwner(db: Database, kind: RecordKind): void {
	if (!canEdit(db, kind)) refuse(409, `The vault still owns the ${kind}. Change the note instead.`);
}

// --- The one way to change records -----------------------------------------------------------------

export type Edit = { id: string; revision: string; values?: Record<string, unknown>; name?: string; text?: string };

/** Links find a record by its name. No link names the other kinds, and the same task can come again next year. */
const nameTaken = (db: Database, kind: RecordKind, name: string, id: string) =>
	isNoteKind(kind) && !!db.query(`select 1 from ${kind} where name = ? collate nocase and id <> ?`).get(name, id);

function checkName(db: Database, kind: RecordKind, value: string, id: string): string {
	const name = value.trim();
	// Shared page titles can contain punctuation such as # and |. No note links to them by name.
	if (kind === 'reading' && name && name.length <= LONGEST_NAME && !/[\n\r]/.test(name)) return name;
	if (!name || name.length > LONGEST_NAME || /[[\]|#^\n\r]/.test(name))
		return refuse(422, 'The name is empty, too long or has one of the characters [ ] | # ^.');
	return nameTaken(db, kind, name, id) ? refuse(409, 'This name is taken.') : name;
}
function checkText(text: string): string {
	return text.length > LONGEST_TEXT ? refuse(422, 'The note is too long.') : text;
}

/** A new link needs a record. One that is stored already may have lost it. */
function checkKnown(db: Database, field: Field, next: unknown, before: unknown): void {
	const old = new Set([before].flat());
	for (const id of [next].flat())
		if (typeof id === 'string' && !old.has(id) && !stored(db, field.of!, id)) refuse(422, `${field.label} names a record that does not exist.`);
}

/** Runs at the end of each change, so one change can take a goal out and another one in. */
function checkFocus(db: Database): void {
	const { n } = db
		.query<{ n: number }, []>("select count(*) as n from goals where fields ->> 'focus' = 'yes' and coalesce(fields ->> 'status', 'open') = 'open'")
		.get()!;
	if (n > MOST_IN_FOCUS) refuse(409, `Only ${MOST_IN_FOCUS} goals can be in focus. Choose one that waits. Nothing was saved.`);
}

/** One record for each weekday and each date, so there is one answer for a day. Two devices can write at the same time. */
function checkHours(db: Database): void {
	const rows = db
		.query<{ n: number; weekday: string | null; date: string | null }, []>("select count(*) as n, fields ->> 'weekday' as weekday, fields ->> 'date' as date from hours group by 2, 3")
		.all();
	if (rows.some(({ weekday, date }) => !weekday === !date)) refuse(422, 'Hours belong to a weekday or to one date.');
	if (rows.some(({ n }) => n > 1)) refuse(409, STALE);
}

function hoursTaken(db: Database, { id, fields }: Row): boolean {
	const { weekday = '', date = '' } = JSON.parse(fields) as { weekday?: string; date?: string };
	return db
		.query("select 1 from hours where id <> ? and coalesce(fields ->> 'weekday', '') = ? and coalesce(fields ->> 'date', '') = ?")
		.get(id, weekday, date) !== null;
}

/** The row with the new values. Fields that `values` does not name stay as they are. */
function apply(db: Database, kind: RecordKind, row: Row, values: Record<string, unknown>): Row {
	const fields = JSON.parse(row.fields) as Fields;
	let links = JSON.parse(row.links) as Link[];
	let differs = false;
	for (const [name, value] of Object.entries(values)) {
		// Contacts owns these imported details. Allow removal after transfer, never entry in the record editor.
		if (kind === 'people' && name === 'remove_contact_fields') {
			if (!Array.isArray(value) || !value.length || !value.every((key) => ['phones', 'emails', 'birthday'].includes(key)))
				return refuse(422, 'Select only contact fields to remove.');
			for (const key of value) {
				if (!Object.hasOwn(fields, key)) continue;
				delete fields[key];
				links = links.filter((link) => link.in !== key);
				differs = true;
			}
			continue;
		}
		// Save a candidate for a trip, not a scheduled stop. Keep the existing links, including imported ones.
		if (kind === 'places' && (name === 'save_for_trip' || name === 'unsave_for_trip')) {
			if (typeof value !== 'string' || !value.trim()) return refuse(422, 'Give a trip ID.');
			const trip = readTrip(db, value);
			if (trip.locked) return refuse(409, 'This trip is read-only.');
			const others = links.filter((link) => link.in !== 'trips' || link.id !== value);
			const isSaved = others.length < links.length;
			if (isSaved === (name === 'save_for_trip')) continue;
			links = isSaved ? others : [...links, { in: 'trips', id: value, text: value }];
			differs = true;
			continue;
		}
		if (!Object.hasOwn(FIELDS[kind], name)) refuse(422, 'A field in this change cannot be edited.');
		const field = FIELDS[kind][name]!;
		// A value that the form only sent back needs no check, so an imported word that is no choice stays.
		if (typeof value === 'string' && value.trim() === shown(field, fields[name]) && (LISTS.has(field.type) || typeof fields[name] !== 'object')) continue;
		const next = check(field, value, fields[name], row.name);
		if (shown(field, next) === shown(field, fields[name])) continue;
		if (kind === 'reading' && name === 'url' && fields.url) refuse(422, 'Save a different link as a new entry.');
		if (field.of) checkKnown(db, field, next, fields[name]);
		// A form shows no entry for such a text, so the new list would replace it without a word.
		if (Array.isArray(next) && field.type !== 'point' && !Array.isArray(fields[name]) && (fields[name] ?? '') !== '')
			refuse(409, `${field.label} holds a text and not a list, which this page cannot change.`);
		differs = true;
		if (kind === 'reading' && name === 'reason' && next === undefined) fields.reason = '';
		else if (kind === 'reading' && name === 'status' && next === undefined) fields.status = 'unread';
		else if (next === undefined) delete fields[name];
		else fields[name] = next;
		links = links.filter((l) => l.in !== name || (Array.isArray(next) && next.includes(l.text)));
		if (field.type === 'shelf' && next) links.push(shelfLink(db, name, next as string));
	}
	// The reminder keeps its distance to the day, as in the apps. Else it stays in the past, and a repeating task copies that.
	if (kind === 'tasks' && 'due' in values && !('remind_at' in values)) {
		const { due } = JSON.parse(row.fields) as Fields;
		const [day = '', at] = typeof fields.remind_at === 'string' ? fields.remind_at.split('T') : [];
		if (isDate(due) && isDate(fields.due) && isDate(day) && at) fields.remind_at = `${addDays(day, daysBetween(due, fields.due))}T${at}`;
	}
	// The kept day belongs to the day that the server set. A new one from the owner starts the series again.
	if (kind === 'tasks' && differs && ('due' in values || 'repeat' in values)) delete fields[KEPT_DAY];
	if (kind === 'tasks' && differs && 'status' in values && !('closed_on' in values)) {
		if (fields.status !== 'done' && fields.status !== 'cancelled') delete fields.closed_on;
		else if (JSON.parse(row.fields).status !== fields.status) fields.closed_on = localTime(Date.now(), ZONE).date;
	}
	return differs ? { ...row, fields: JSON.stringify(fields), links: JSON.stringify(links) } : row;
}

/**
 * The items on a shelf. The link names the ID of the shelf. Without a known ID only the name counts, so with two
 * shelves of that name the item is `unclear`.
 */
function itemsOn(db: Database, shelf: Row): { held: Row[]; unclear: Row[] } {
	const same = db.query<{ id: string }, [string]>('select id from items where name = ? collate nocase').all(shelf.name);
	const twins = same.some(({ id }) => id !== shelf.id);
	const held: Row[] = [];
	const unclear: Row[] = [];
	for (const row of db.query<Row, []>("select * from items where fields ->> 'container' is not null").all()) {
		if (linkTarget(JSON.parse(row.fields).container).toLowerCase() !== shelf.name.toLowerCase()) continue;
		const id = (JSON.parse(row.links) as Link[]).find((l) => l.in === 'container')?.id;
		if (id === shelf.id) held.push(row);
		else if (typeof id === 'string' && stored(db, 'items', id)) continue;
		else (twins ? unclear : held).push(row);
	}
	return { held, unclear };
}

/** Items name their shelf, so a new name of the shelf goes into them too. */
function renameShelf(db: Database, shelf: Row, after: string): { row: Row; next: Row }[] {
	const { held, unclear } = itemsOn(db, shelf);
	if (unclear.length) refuse(409, 'Another item has the same name, so it is unclear which things are on this shelf. Nothing was saved.');
	return held.map((row) => {
		const container = `[[${after}]]`;
		const links = (JSON.parse(row.links) as Link[]).map((l) => (l.in === 'container' ? { ...l, text: container } : l));
		return { row, next: { ...row, fields: JSON.stringify({ ...JSON.parse(row.fields), container }), links: JSON.stringify(links) } };
	});
}

/** Tasks name their project, so a new name of the project goes into them. With two projects of the old name they stay. */
function renameProject(db: Database, before: string, after: string): { row: Row; next: Row }[] {
	if (db.query('select 1 from projects where name = ?').get(before)) return [];
	return db
		.query<Row, [string]>("select * from tasks where fields ->> 'project' = ?")
		.all(before)
		.map((row) => ({ row, next: { ...row, fields: JSON.stringify({ ...JSON.parse(row.fields), project: after }) } }));
}

// --- Repeating tasks --------------------------------------------------------------------------------

/** The day of the month that a shortened month could not take, such as 31 in February. No form shows it. */
const KEPT_DAY = 'repeat_day';
/** One task has one next task, so a second tick after a reopening cannot start a second series. */
function nextId(id: string): string {
	const hex = new Bun.CryptoHasher('sha256').update(`next:${id}`).digest('hex');
	return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-8${hex.slice(13, 16)}-a${hex.slice(17, 20)}-${hex.slice(20, 32)}`;
}
const stateOf = (row: Row) => (JSON.parse(row.fields) as Fields).status ?? 'open';

/** The open task that follows a finished one, or null when the task does not repeat. */
function following(row: Row): Row | null {
	const { status: _, closed_on: __, priority: ___, [KEPT_DAY]: kept, ...fields } = JSON.parse(row.fields) as Fields;
	if (!isEvery(fields.repeat)) return null;
	const today = localTime(Date.now(), ZONE).date;
	const [reminds = '', at = ''] = typeof fields.remind_at === 'string' ? fields.remind_at.split('T') : [];
	const day = [fields.due, reminds, today].find(isDate)!;
	const next = nextDay(day, fields.repeat, today, typeof kept === 'number' ? kept : undefined);
	if (!next) return null;
	const id = nextId(row.id);
	return {
		...row,
		id,
		source: `app:${id}`,
		// Without a priority the day decides the list. With **now** the next one would be there at once.
		fields: JSON.stringify({
			...fields,
			due: next.day,
			...(isDate(reminds) ? { remind_at: `${addDays(next.day, daysBetween(day, reminds))}T${at}` } : {}),
			...(next.wanted ? { [KEPT_DAY]: next.wanted } : {})
		}),
		text: openSteps(row.text),
		extra: '{}',
		imported_at: new Date().toISOString()
	};
}

/** The next task is still as the server made it. */
function untouched(db: Database, row: Row): boolean {
	const made = db
		.query<{ revision_after: string }, [string]>("select revision_after from record_changes where kind = 'tasks' and record_id = ? and before is null order by id desc limit 1")
		.get(row.id);
	return made?.revision_after === row.hash;
}

/** A finished task adds its next one, and an opened one takes it back. It is the same change, so one undo takes both. */
function repeatTask(db: Database, change: { login: string; batch: string }, before: Row, after: Row, edited: Set<string>): NextTask | null {
	const [was, is] = [stateOf(before), stateOf(after)];
	if (was === is) return null;
	const there = stored(db, 'tasks', nextId(after.id));
	if (is === 'done' && was !== 'cancelled' && !there) {
		const next = following(after);
		if (!next) return null;
		write(db, { kind: 'tasks', ...change }, null, { ...next, hash: revisionOf(next) });
		return { id: next.id, name: next.name, due: JSON.parse(next.fields).due };
	}
	if (was === 'done' && is !== 'cancelled' && there && !edited.has(there.id) && untouched(db, there)) write(db, { kind: 'tasks', ...change }, there, null);
	return null;
}
export type NextTask = { id: string; name: string; due: string };

/**
 * Changes all records or none. Every edit names the revision it started from, so an old page never overwrites a
 * newer value.
 */
export function changeRecords(db: Database, kind: RecordKind, login: string, edits: Edit[]): { batch: string; changed: number; next?: NextTask[] } {
	if (!edits.length) refuse(422, 'Nothing is selected.');
	const edited = new Set(edits.map((e) => e.id));
	if (edited.size !== edits.length) refuse(422, 'A record is in this change twice.');
	return db
		.transaction(() => {
			checkOwner(db, kind);
			const batch = crypto.randomUUID();
			let changed = 0;
			const added: NextTask[] = [];
			for (const { id, revision, values = {}, name, text } of edits) {
				const row = stored(db, kind, id) ?? refuse(404, 'A record in this change does not exist.');
				if (row.hash !== revision) refuse(409, STALE);
				let next = apply(db, kind, row, values);
				if (name !== undefined && name.trim() !== row.name) next = { ...next, name: checkName(db, kind, name, id) };
				if (text !== undefined && text !== row.text) next = { ...next, text: checkText(text) };
				if (next === row) continue;
				write(db, { kind, login, batch }, row, { ...next, hash: revisionOf(next) });
				changed++;
				const repeated = kind === 'tasks' && repeatTask(db, { login, batch }, row, next, edited);
				if (repeated) added.push(repeated);
				if (kind === 'items' && next.name !== row.name)
					for (const held of renameShelf(db, row, next.name))
						write(db, { kind, login, batch }, held.row, { ...held.next, hash: revisionOf(held.next) });
				if (kind === 'projects' && next.name !== row.name)
					for (const task of renameProject(db, row.name, next.name))
						write(db, { kind: 'tasks', login, batch }, task.row, { ...task.next, hash: revisionOf(task.next) });
			}
			if (kind === 'goals') checkFocus(db);
			if (kind === 'hours') checkHours(db);
			return { batch: changed ? batch : '', changed, ...(added.length ? { next: added } : {}) };
		})
		.immediate();
}

export type NewRecord = { id: string; name: string; values: Record<string, unknown>; text: string };

/**
 * The sender chooses the ID, so a phone can send the same record again after a lost answer. The second time
 * changes nothing.
 */
export function createRecord(db: Database, kind: RecordKind, login: string, { id, name, values, text }: NewRecord): { batch: string; id: string; revision: string; known?: boolean; name?: string } {
	if (!/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(id)) refuse(422, 'The ID must be a UUID in lower case.');
	return db
		.transaction(() => {
			checkOwner(db, kind);
			const blank: Row = {
				id,
				source: `app:${id}`,
				name: checkName(db, kind, kind === 'reading' ? name.trim().slice(0, LONGEST_NAME) : name, id),
				fields: '{}',
				text: checkText(text),
				links: '[]',
				extra: '{}',
				hash: '',
				imported_at: new Date().toISOString()
			};
			if (kind === 'reading') return saveReading(db, login, blank, values);
			const before = stored(db, kind, id);
			const row = apply(db, kind, blank, values);
			row.hash = revisionOf(row);
			if (before) return before.hash === row.hash ? { batch: '', id, revision: row.hash } : refuse(409, 'This ID is taken.');
			const batch = crypto.randomUUID();
			write(db, { kind, login, batch }, null, row);
			if (kind === 'goals') checkFocus(db);
			if (kind === 'hours') checkHours(db);
			return { batch, id, revision: row.hash };
		})
		.immediate();
}

function saveReading(db: Database, login: string, blank: Row, values: Record<string, unknown>) {
	const { item, link, editable } = readingCapture(blank.name, blank.id, values, blank.imported_at);
	if (blank.name === link.url.slice(0, LONGEST_NAME)) blank.name = item.name = readingTitle(link);
	const initial = JSON.parse(apply(db, 'reading', blank, editable).fields);
	item.reason = initial.reason ?? '';
	const before = db.query<Row, [string]>("select * from reading where fields ->> 'key' = ?").get(link.key);
	if (readingTaken(db, [item], before?.id)) refuse(409, 'This capture or feed entry already names another link.');
	const row = before ?? blank;
	const answer = { id: row.id, name: row.name, known: !!before };
	if (before && ((blank.text && blank.text !== before.text) || (initial.status && initial.status !== JSON.parse(before.fields).status)))
		refuse(409, 'This link is already saved. Edit the existing entry to change its note or state.');
	const fields: Reading['fields'] | null = before
		? appendCapture(JSON.parse(before.fields), item)
		: { ...link, source: item.source, reason: item.reason, status: initial.status ?? 'unread', saved_at: item.saved_at, captures: [item] };
	if (!fields) return { ...answer, revision: row.hash, batch: '' };
	const next = { ...row, fields: JSON.stringify(fields) };
	next.hash = revisionOf(next);
	const batch = crypto.randomUUID();
	write(db, { kind: 'reading', login, batch }, before, next);
	return { ...answer, revision: next.hash, batch };
}

/** `revision: null` means that the sender saw no record for this day. Without `parts` the day goes back to its usual ones. */
export type HoursEdit = { weekday?: string; date?: string; revision: string | null; parts: { work: string[]; free: string[] } | null };

/** Sets some days, all or none, as one change. So Monday can go to the whole week and come back with one undo. */
export function saveHours(db: Database, login: string, edits: HoursEdit[]): { batch: string; changed: number } {
	return db
		.transaction(() => {
			checkOwner(db, 'hours');
			const batch = crypto.randomUUID();
			let changed = 0;
			for (const { weekday = '', date = '', revision, parts } of edits) {
				const before = db
					.query<Row, [string, string]>("select * from hours where coalesce(fields ->> 'weekday', '') = ? and coalesce(fields ->> 'date', '') = ?")
					.get(weekday, date);
				if ((before?.hash ?? null) !== revision) refuse(409, STALE);
				if (!parts) {
					if (!before) continue;
					write(db, { kind: 'hours', login, batch }, before, null);
					changed++;
					continue;
				}
				const id = before?.id ?? crypto.randomUUID();
				const blank = { id, source: `app:${id}`, name: weekday || date, fields: '{}', text: '', links: '[]', extra: '{}', hash: '', imported_at: new Date().toISOString() };
				const next = apply(db, 'hours', before ?? blank, { weekday, date, ...parts });
				if (next === before) continue;
				write(db, { kind: 'hours', login, batch }, before, { ...next, hash: revisionOf(next) });
				changed++;
			}
			checkHours(db);
			return { batch: changed ? batch : '', changed };
		})
		.immediate();
}

/** What still needs the record, as the end of a sentence, or null. */
function usedBy(db: Database, kind: RecordKind, row: Row): string | null {
	if (kind === 'reading' && decisions(db, false).some((e) => e.active && e.from === 'reading:' + row.id))
		return 'This link has confirmed connections in Explore';
	if (kind === 'items') {
		if (db.query('select 1 from trip_packing where item_id = ?').get(row.id)) return 'It is on the packing list of a trip';
		const { held, unclear } = itemsOn(db, row);
		if (held.length || unclear.length) return 'It holds other items';
	}
	// Every revision of a plan can come back, so a place in an old one still counts.
	if (kind === 'places' && db.query('select 1 from trip_stops where place_id = ?1 union all select 1 from trip_plans where instr(plan, json_quote(?1))').get(row.id))
		return 'A trip uses it';
	return null;
}

export function deleteRecord(db: Database, kind: RecordKind, login: string, id: string, revision: string): { batch: string } {
	return db
		.transaction(() => {
			checkOwner(db, kind);
			const row = stored(db, kind, id) ?? refuse(404, 'This record does not exist.');
			if (row.hash !== revision) refuse(409, STALE);
			// A direct deletion should not silently remove a candidate from another view.
			if (kind === 'places' && db.query(
				`select 1 from json_each(?) where value ->> 'in' = 'trips'
				 and value ->> 'id' in (select id from trips union select trip_id from trip_plans)
				 and value ->> 'id' not in (select trip_id from trip_deleted)`
			).get(row.links)) refuse(409, 'This place is saved for a trip, so it stays.');
			const use = usedBy(db, kind, row);
			if (use) refuse(409, `${use}, so it stays.`);
			const batch = crypto.randomUUID();
			write(db, { kind, login, batch }, row, null);
			return { batch };
		})
		.immediate();
}

/** The link that the exporter would write: with the ID of the shelf, or with the reason why it has none. */
function shelfLink(db: Database, name: string, text: string): Link {
	const found = db
		.query<{ id: string }, [string]>('select id from items where name = ? collate nocase limit 2')
		.all(linkTarget(text));
	const base = { in: name, text };
	if (found.length === 1) return { ...base, id: found[0]!.id };
	return { ...base, id: null, problem: found.length ? 'ambiguous' : 'unresolved' };
}

/** Takes one change back. A record that changed again since keeps its newer values and is counted in `kept`. */
export function undoChange(db: Database, login: string, batch: string): { undone: number; kept: number } {
	type Change = { kind: RecordKind; record_id: string; before: string | null; revision_after: string | null };
	return db
		.transaction(() => {
			const changes = db
				.query<Change, [string]>('select kind, record_id, before, revision_after from record_changes where batch = ? order by id desc')
				.all(batch);
			if (!changes.length) refuse(404, 'This change does not exist.');
			const next = crypto.randomUUID();
			let undone = 0;
			for (const { kind, record_id, before, revision_after } of changes) {
				checkOwner(db, kind);
				const now = stored(db, kind, record_id);
				if ((now?.hash ?? null) !== revision_after) continue;
				// A new record that something needs by now stays.
				if (now && before === null && usedBy(db, kind, now)) continue;
				const old = before === null ? null : (JSON.parse(before) as Row);
				// The day got a new record since, and a day has only one.
				if (old && kind === 'hours' && hoursTaken(db, old)) continue;
				if (old && kind === 'reading') {
					const { key, captures } = JSON.parse(old.fields) as Reading['fields'];
					if (db.query("select 1 from reading where fields ->> 'key' = ? and id <> ?").get(key, old.id) || readingTaken(db, captures, old.id)) continue;
				}
				// All or nothing, because the things on a shelf must not go back to a name that means another shelf by now.
				if (old && old.name !== now?.name && nameTaken(db, kind, old.name, old.id))
					refuse(409, 'Another record has the old name by now. Nothing was undone.');
				write(db, { kind, login, batch: next }, now, old);
				undone++;
			}
			if (changes.some(({ kind }) => kind === 'goals')) checkFocus(db);
			if (changes.some(({ kind }) => kind === 'hours')) checkHours(db);
			return { undone, kept: changes.length - undone };
		})
		.immediate();
}
