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
