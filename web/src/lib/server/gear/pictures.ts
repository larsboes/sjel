import { randomUUID } from 'node:crypto';
import { mkdirSync, readdirSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';
import { syncPath } from '../database.js';
import { isPictureId, type Size } from '../life/pictures.js';
import type { GearItem } from './items.js';

/** Photos of items are copies. The vault keeps the originals. */
export const MAX_PICTURE_BYTES = 3 * 1024 * 1024;
const TYPES = [
	{ type: 'image/jpeg', starts: (b: Uint8Array) => b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff },
	{ type: 'image/png', starts: (b: Uint8Array) => Buffer.from(b.subarray(0, 8)).toString('hex') === '89504e470d0a1a0a' },
	{
		type: 'image/webp',
		starts: (b: Uint8Array) =>
			Buffer.from(b.subarray(0, 4)).toString('latin1') === 'RIFF' && Buffer.from(b.subarray(8, 12)).toString('latin1') === 'WEBP'
	}
];
const typeOf = (bytes: Uint8Array) => TYPES.find((t) => t.starts(bytes))?.type;

const folderIn = (dataDir: string) => join(dataDir, 'media', 'gear');
/** An ID comes from outside, so it is never part of a path. */
const fileName = (id: string) => new Bun.CryptoHasher('sha256').update(id).digest('hex');

const folderCache = new Map<string, { stamp: string; files: Set<string> }>();
function legacyFiles(folder: string): Set<string> {
	const stat = statSync(folder, { throwIfNoEntry: false });
	if (!stat) {
		folderCache.delete(folder);
		return new Set();
	}
	const stamp = `${stat.ino} ${stat.mtimeMs} ${stat.size}`;
	const hit = folderCache.get(folder);
	if (hit?.stamp === stamp) return hit.files;
	const files = new Set(readdirSync(folder));
	folderCache.set(folder, { stamp, files });
	return files;
}

/**
 * The address of the picture of each item, or an empty text. The field of the record wins. A file from before the
 * field has no revision and no small copy.
 */
export function pictures(dataDir: string, items: GearItem[], size: Size = 'small'): (id: string) => string {
	const folder = folderIn(dataDir);
	const named = new Map(items.map((item) => [item.id, item.picture]));
	let files: Set<string> | undefined;
	return (id) => {
		const picture = named.get(id) ?? '';
		if (isPictureId(picture)) return `/api/life/pictures/${picture}${size === 'small' ? '?size=small' : ''}`;
		files ??= legacyFiles(folder);
		return files.size && files.has(fileName(id)) ? `/gear/${encodeURIComponent(id)}/picture` : '';
	};
}

export async function readPicture(dataDir: string, id: string): Promise<{ bytes: Uint8Array<ArrayBuffer>; type: string } | null> {
	const file = Bun.file(join(folderIn(dataDir), fileName(id)));
	if (!(await file.exists())) return null;
	const bytes = await file.bytes();
	const type = typeOf(bytes);
	return type ? { bytes, type } : null;
}

/** Replaces the picture in one step. The content decides the type, not what the sender says. */
export function storePicture(db: Database, dataDir: string, id: string, bytes: Uint8Array): void {
	if (!db.query('select 1 from items where id = ?').get(id)) throw new RequestError(404, 'This item does not exist.');
	if (!typeOf(bytes)) throw new RequestError(422, 'The picture is not a JPEG, PNG or WebP file.');
	const folder = folderIn(dataDir);
	mkdirSync(folder, { recursive: true });
	const staged = join(folder, `.${randomUUID()}.part`);
	try {
		writeFileSync(staged, bytes);
		syncPath(staged);
		renameSync(staged, join(folder, fileName(id)));
		folderCache.delete(folder);
		syncPath(folder);
	} finally {
		rmSync(staged, { force: true });
	}
}
