import type { Database } from 'bun:sqlite';
import type { Fields } from '../gear/items.js';
import { canEdit } from './edit.js';
import type { RecordKind } from './fields.js';
import { hashOf } from './import.js';

/** The number of the format below. A native app refuses a higher one. */
export const FORMAT = 1;

/** One record as every screen gets it: the pages here and the native apps. */
export type SharedRecord = { id: string; name: string; revision: string; fields: Fields; text: string };
type Row = { id: string; name: string; hash: string; fields: string; text: string };

const toShared = ({ id, name, hash, fields, text }: Row): SharedRecord => ({ id, name, revision: hash, fields: JSON.parse(fields), text });

export function readShared(db: Database, kind: RecordKind, id: string): SharedRecord | null {
	const row = db.query<Row, [string]>(`select id, name, hash, fields, text from ${kind} where id = ?`).get(id);
	return row && toShared(row);
}
export const readAllShared = (db: Database, kind: RecordKind): SharedRecord[] =>
	db.query<Row, []>(`select id, name, hash, fields, text from ${kind} order by name collate nocase, id`).all().map(toShared);

/** Changes when any record of the kind changes. A device that has this state gets no body again. */
export function stateOf(db: Database, kind: RecordKind, more: unknown = null): string {
	return tagOf(db, kind, revisions(db, kind), more);
}
type Revision = { id: string; hash: string };
const revisions = (db: Database, kind: RecordKind) => db.query<Revision, []>(`select id, hash from ${kind} order by id`).all();
const tagOf = (db: Database, kind: RecordKind, rows: Revision[], more: unknown) => `"${hashOf([FORMAT, canEdit(db, kind), rows, more]).slice(0, 32)}"`;

/** Latest monotonic change ID in `record_changes` for incremental `?since=` sync. */
export function changeCursor(db: Database): number {
	return db.query<{ id: number | null }, []>('select max(id) as id from record_changes').get()?.id ?? 0;
}

/**
 * The records that changed or went away since `since`, for a device whose copy has the state `state`.
 * Null when it needs the full list: the vault owns the kind, the history is older than the cursor, or a record
 * changed without the history, as after a return from the vault or a restored backup.
 */
export function changesSince(
	db: Database,
	kind: RecordKind,
	since: number,
	state: string | null
): { cursor: number; changed: SharedRecord[]; deleted: string[] } | null {
	if (!canEdit(db, kind)) return null;
	const cursor = changeCursor(db);
	if (since > cursor) return null;
	// The first change after the cursor knows the revision that the device has. No revision means that the record was new.
	const first = db
		.query<{ id: string; hash: string | null }, [string, number]>(
			"select record_id as id, before ->> 'hash' as hash, min(id) from record_changes where kind = ? and id > ? group by record_id"
		)
		.all(kind, since);
	const then = new Map(revisions(db, kind).map(({ id, hash }) => [id, hash]));
	for (const { id, hash } of first) {
		if (hash === null) then.delete(id);
		else then.set(id, hash);
	}
	// The same order as `order by id`.
	const rows = [...then].map(([id, hash]) => ({ id, hash })).sort((a, b) => Buffer.compare(Buffer.from(a.id), Buffer.from(b.id)));
	if (tagOf(db, kind, rows, null) !== state) return null;
	const ids = first.map(({ id }) => id).sort();
	const changed = db
		.query<Row, [string]>(`select id, name, hash, fields, text from ${kind} where id in (select value from json_each(?)) order by id`)
		.all(JSON.stringify(ids))
		.map(toShared);
	const present = new Set(changed.map(({ id }) => id));
	return { cursor, changed, deleted: ids.filter((id) => !present.has(id)) };
}
