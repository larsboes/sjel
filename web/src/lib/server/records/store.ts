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
	const rows = db.query<{ id: string; hash: string }, []>(`select id, hash from ${kind} order by id`).all();
	return `"${hashOf([FORMAT, canEdit(db, kind), rows, more]).slice(0, 32)}"`;
}

/** Latest monotonic change ID in `record_changes` for incremental `?since=` sync. */
export function changeCursor(db: Database): number {
	return db.query<{ id: number | null }, []>('select max(id) as id from record_changes').get()?.id ?? 0;
}

/** Incremental delta of records changed or deleted since `since`. Returns null when `since` is ahead of history or the vault still owns `kind`. */
export function changesSince(
	db: Database,
	kind: RecordKind,
	since: number
): { cursor: number; changed: SharedRecord[]; deleted: string[] } | null {
	if (!canEdit(db, kind)) return null;
	const cursor = changeCursor(db);
	if (since > cursor) return null;
	if (since === cursor) return { cursor, changed: [], deleted: [] };
	const ids = db
		.query<{ record_id: string }, [string, number]>(
			'select distinct record_id from record_changes where kind = ? and id > ? order by record_id'
		)
		.all(kind, since)
		.map((r) => r.record_id);
	if (!ids.length) return { cursor, changed: [], deleted: [] };
	const rows = db
		.query<Row, [string]>(`select id, name, hash, fields, text from ${kind} where id in (select value from json_each(?))`)
		.all(JSON.stringify(ids))
		.map(toShared);
	const present = new Set(rows.map((r) => r.id));
	const deleted = ids.filter((id) => !present.has(id));
	return { cursor, changed: rows, deleted };
}
