import { randomUUID } from 'node:crypto';
import { mkdirSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';
import type { Photoreal } from '../../../routes/rooms/space.js';
import { syncPath } from '../database.js';

/** The photoreal copies of rooms, as SOG files. The Mac keeps the photos and the trained original. */
const folderIn = (dataDir: string) => join(dataDir, 'media', 'rooms');
/** A SOG file is a ZIP archive. */
const isArchive = (bytes: Uint8Array) => Buffer.from(bytes.subarray(0, 4)).toString('hex') === '504b0304';

type Row = { source: string; file: string; start: string };
const find = (db: Database, flat: string, stamp: string) =>
	db.query<Row, [string, string]>('select source, file, start from room_splats where flat = ? and stamp = ?').get(flat, stamp);

export function splatOf(db: Database, flat: string, stamp: string): Photoreal | null {
	const row = find(db, flat, stamp);
	return row && { source: row.source, start: JSON.parse(row.start) as Photoreal['start'] };
}

// A training may arrive long after the scan. Use the date of the scan across all flats.
export function latestSplat(db: Database) {
	return db.query<{ flat: string; stamp: string }, []>('select flat, stamp from room_splats order by stamp desc, flat limit 1').get();
}

/** Five numbers with commas, or nothing. */
function parseStart(text: string): Photoreal['start'] {
	if (!text) return null;
	const n = text.split(',').map((part) => (part.trim() ? Number(part) : NaN));
	if (n.length !== 5 || n.some((v) => !Number.isFinite(v) || Math.abs(v) > 500)) throw new RequestError(422, 'start is not a place and a direction.');
	const [x, y, z, yaw, pitch] = n as [number, number, number, number, number];
	return { x, y, z, yaw, pitch };
}

export function splatNames(db: Database): Set<string> {
	return new Set(
		db.query<{ flat: string; stamp: string }, []>('select flat, stamp from room_splats').all().map((r) => r.flat + '/' + r.stamp)
	);
}

/** `start` has the form that `parseStart` reads, so that the Mac can compare it with its own. */
export function listSplats(db: Database): { flat: string; stamp: string; source: string; start: string }[] {
	return db
		.query<{ flat: string; stamp: string; source: string; start: string }, []>('select flat, stamp, source, start from room_splats order by flat, stamp')
		.all()
		.map((row) => {
			const at = JSON.parse(row.start) as Photoreal['start'];
			return { ...row, start: at ? [at.x, at.y, at.z, at.yaw, at.pitch].map((n) => n.toFixed(4)).join(',') : '' };
		});
}

export async function readSplat(db: Database, dataDir: string, flat: string, stamp: string): Promise<Blob | null> {
	const row = find(db, flat, stamp);
	if (!row) return null;
	const file = Bun.file(join(folderIn(dataDir), row.file));
	return (await file.exists()) ? file : null;
}

type Sent = { flat: string; stamp: string; source: string; start: string; bytes: Uint8Array };
/** A new training replaces the old one. The old file goes last, so a failure never leaves a room without its file. */
export function storeSplat(db: Database, dataDir: string, login: string, { flat, stamp, source, start, bytes }: Sent): void {
	if (!/^[0-9a-f]{64}$/.test(source)) throw new RequestError(422, 'source is not a SHA-256.');
	const from = JSON.stringify(parseStart(start));
	if (!isArchive(bytes)) throw new RequestError(422, 'The file is not a SOG file.');
	if (!db.query('select 1 from room_scans where flat = ? and stamp = ?').get(flat, stamp))
		throw new RequestError(404, 'This scan does not exist. Send the scan first.');
	const old = find(db, flat, stamp);
	const folder = folderIn(dataDir);
	mkdirSync(folder, { recursive: true });
	const file = `${randomUUID()}.sog`;
	const staged = join(folder, `.${file}.part`);
	try {
		writeFileSync(staged, bytes);
		syncPath(staged);
		renameSync(staged, join(folder, file));
		syncPath(folder);
	} finally {
		rmSync(staged, { force: true });
	}
	db.query('insert or replace into room_splats values (?, ?, ?, ?, ?, ?, ?)').run(flat, stamp, source, file, from, login, new Date().toISOString());
	if (old) rmSync(join(folder, old.file), { force: true });
}
