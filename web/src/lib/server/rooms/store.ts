import type { Database } from 'bun:sqlite';
import type { Piece, Plan } from '../../../routes/rooms/plan.js';
import type { Space } from '../../../routes/rooms/space.js';
import type { Thing } from '../../../routes/rooms/compare.js';
import { tintOf } from '../../../routes/rooms/tint.js';
import { RequestError } from '../body.js';
import { filled, flag, integer, list, number, object, ShapeError, text, type Shape } from '../shape.js';
import { splatOf } from './splats.js';
import { parseScan, planOf, spaceOf } from './scan.js';

const refuse = (status: number, message: string): never => {
	throw new RequestError(status, message);
};

// --- Scans -----------------------------------------------------------------------------------------

/** Stores the upload as it was sent. The same scan twice is no error, another content under its name is. */
export function storeScan(db: Database, login: string, value: unknown): { stored: boolean } {
	const scan = parseScan(value);
	const content = JSON.stringify(value);
	const hash = new Bun.CryptoHasher('sha256').update(content).digest('hex');
	const added = db
		.query('insert into room_scans values (?, ?, ?, ?, ?, ?) on conflict (flat, stamp) do nothing')
		.run(scan.flat, scan.stamp, content, hash, login, new Date().toISOString());
	if (added.changes) return { stored: true };
	const old = db
		.query<{ hash: string }, [string, string]>('select hash from room_scans where flat = ? and stamp = ?')
		.get(scan.flat, scan.stamp);
	if (old?.hash !== hash) refuse(409, 'Another scan has this flat and stamp. Nothing was stored.');
	return { stored: false };
}

function readScan(db: Database, flat: string, stamp: string) {
	const row = db
		.query<{ content: string }, [string, string]>('select content from room_scans where flat = ? and stamp = ?')
		.get(flat, stamp);
	return row && parseScan(JSON.parse(row.content));
}
export function readPlan(db: Database, flat: string, stamp: string): Plan | null {
	const scan = readScan(db, flat, stamp);
	return scan && planOf(scan);
}
export function readRoom(db: Database, flat: string, stamp: string): { plan: Plan; space: Space } | null {
	const scan = readScan(db, flat, stamp);
	return scan && { plan: planOf(scan), space: spaceOf(scan) };
}

export type LayoutName = { id: string; name: string; updated: string };
export function scanNames(db: Database) {
	return db
		.query<{ flat: string; stamp: string }, []>('select flat, stamp from room_scans order by flat collate nocase, stamp desc')
		.all();
}

export function listScans(db: Database): { flat: string; stamp: string; layouts: LayoutName[] }[] {
	return scanNames(db).map((scan) => ({ ...scan, layouts: listLayouts(db, scan.flat, scan.stamp) }));
}

/** The scans with a small plan of each one. */
export const listRooms = (db: Database) =>
	listScans(db).map((scan) => {
		const { plan, space } = readRoom(db, scan.flat, scan.stamp)!;
		return { ...scan, plan: { walls: plan.walls, pieces: plan.pieces }, ground: space.ground, photo: splatOf(db, scan.flat, scan.stamp) !== null };
	});

/** Measured things to try in a room: wishes first. The rooms read the records and not the gear pages. */
export function thingsToTry(db: Database, item: string | null = null): Thing[] {
	type Row = { id: string; name: string; status: string | null; w: number; d: number; h: number | null; colour: string | null; material: string | null; price: number | null };
	return db
		.query<Row, [string | null]>(
			`select id, name, lower(fields ->> 'status') as status, cast(fields ->> 'width_cm' as real) as w,
				cast(fields ->> 'depth_cm' as real) as d, cast(fields ->> 'height_cm' as real) as h,
				fields ->> 'color' as colour, fields ->> 'material' as material, cast(fields ->> 'price_eur' as real) as price
			from items where (?1 is null or id = ?1) and w between 1 and 2000 and d between 1 and 2000 and coalesce(status, '') <> 'retired'
			order by coalesce(status, '') <> 'wishlist', name collate nocase`
		)
		.all(item)
		.map((r) => ({ id: r.id, name: r.name, wish: r.status === 'wishlist', w: r.w / 100, d: r.d / 100, h: (r.h ?? 0) / 100, tint: tintOf(r.colour ?? '') || tintOf(r.material ?? '') || tintOf(r.name), price: r.price || null }));
}

// --- Layouts ---------------------------------------------------------------------------------------

const between =
	(least: number, most: number): Shape<number> =>
	(value, path) => {
		const n = number(value, path);
		if (n < least || n > most) throw new ShapeError(`${path} is out of range.`);
		return n;
	};
const short: Shape<string> = (value, path) => {
	const s = text(value, path);
	if (s.length > 200) throw new ShapeError(`${path} is too long.`);
	return s;
};
const place = { id: filled, x: between(-500, 500), y: between(-500, 500), turn: between(-360, 360) };
const content = object({
	/** Furniture of the scan with another place, or put away. */
	moved: list(object({ ...place, away: flag })),
	added: list(object({ ...place, label: short, item: short, w: between(0.01, 20), d: between(0.01, 20), h: between(0, 20) }))
});
type Content = ReturnType<typeof content>;
const layout = object({ name: short, content });
const newLayout = object({ flat: filled, stamp: filled, name: short, content });
const nextLayout = object({ revision: integer, name: short, content });

function check<T>(shape: Shape<T>, value: unknown): T {
	try {
		return shape(value, '');
	} catch (error) {
		if (error instanceof ShapeError) return refuse(422, error.message);
		throw error;
	}
}

function valid(db: Database, flat: string, stamp: string, value: unknown): { name: string; content: Content } {
	const { name, content } = check(layout, value);
	if (!name.trim()) refuse(422, 'The layout needs a name.');
	const plan = readPlan(db, flat, stamp) ?? refuse(404, 'This scan does not exist.');
	const known = new Set(plan.pieces.map((p) => p.id));
	if (content.moved.some((m) => !known.has(m.id))) refuse(422, 'The layout moves furniture that is not in the scan.');
	const ids = [...content.moved, ...content.added].map((p) => p.id);
	if (new Set(ids).size !== ids.length || content.added.some((a) => known.has(a.id)))
		refuse(422, 'The layout has a piece twice.');
	if (ids.length > 1000) refuse(422, 'The layout has too many pieces.');
	return { name: name.trim(), content };
}

function named<T>(work: () => T): T {
	try {
		return work();
	} catch (error) {
		if (error instanceof Error && 'code' in error && error.code === 'SQLITE_CONSTRAINT_UNIQUE')
			return refuse(409, 'Another layout has this name.');
		throw error;
	}
}

export function createLayout(db: Database, login: string, value: unknown): { id: string; revision: number } {
	const { flat, stamp } = check(newLayout, value);
	const next = valid(db, flat, stamp, value);
	const id = crypto.randomUUID();
	named(() =>
		db
			.query('insert into room_layouts values (?, ?, ?, ?, 1, ?, ?, ?)')
			.run(id, flat, stamp, next.name, JSON.stringify(next.content), login, new Date().toISOString())
	);
	return { id, revision: 1 };
}

const STALE = 'The layout changed in the meantime. Nothing was saved. Save it under another name to keep both.';

export function changeLayout(db: Database, login: string, id: string, value: unknown): { id: string; revision: number } {
	const { revision } = check(nextLayout, value);
	const old = db
		.query<{ flat: string; stamp: string }, [string]>('select flat, stamp from room_layouts where id = ?')
		.get(id);
	if (!old) return refuse(404, 'This layout does not exist.');
	const next = valid(db, old.flat, old.stamp, value);
	const { changes } = named(() =>
		db
			.query(
				`update room_layouts set name = ?, content = ?, login = ?, updated_at = ?, revision = revision + 1
				where id = ? and revision = ?`
			)
			.run(next.name, JSON.stringify(next.content), login, new Date().toISOString(), id, revision)
	);
	if (!changes) refuse(409, STALE);
	return { id, revision: revision + 1 };
}

export function deleteLayout(db: Database, id: string, value: unknown): { deleted: true } {
	const { revision } = check(object({ revision: integer }), value);
	const { changes } = db.query('delete from room_layouts where id = ? and revision = ?').run(id, revision);
	if (!changes) refuse(409, 'The layout changed or is gone. Nothing was deleted.');
	return { deleted: true };
}

export function listLayouts(db: Database, flat: string, stamp: string): LayoutName[] {
	return db
		.query<LayoutName, [string, string]>(
			'select id, name, updated_at as updated from room_layouts where flat = ? and stamp = ? order by name collate nocase'
		)
		.all(flat, stamp);
}

/** The furniture of the scan with the changes of the layout. */
export function readLayout(db: Database, plan: Plan, flat: string, stamp: string, id: string) {
	const row = db
		.query<{ id: string; name: string; revision: number; content: string }, [string, string, string]>(
			'select id, name, revision, content from room_layouts where flat = ? and stamp = ? and id = ?'
		)
		.get(flat, stamp, id);
	if (!row) return null;
	const { moved, added } = JSON.parse(row.content) as Content;
	const changes = new Map(moved.map((m) => [m.id, m]));
	const pieces: Piece[] = [
		...plan.pieces.map((p) => ({ ...p, ...changes.get(p.id) })),
		...added.map((a) => ({ ...a, away: false, added: true }))
	];
	return { id: row.id, name: row.name, revision: row.revision, pieces };
}
