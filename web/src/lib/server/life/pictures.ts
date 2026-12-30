/** Pictures of the board. They are copies that a browser made smaller. The originals stay in Photos. */
import { randomUUID } from 'node:crypto';
import { existsSync, linkSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { RequestError } from '../body.js';
import { syncPath } from '../database.js';

export const MAX_PICTURE_BYTES = 3 * 1024 * 1024;
/** The longer side in pixels. A photo straight from the camera is larger, so it never arrives by accident. */
export const LONGEST_SIDE = { large: 1600, small: 480 };
export type Size = keyof typeof LONGEST_SIDE;

/** The SHA-256 of the large copy, so an ID always means the same picture. It is safe as a part of a path. */
export const isPictureId = (text: string) => /^[0-9a-f]{64}$/.test(text);
const fileOf = (dataDir: string, id: string, size: Size) => join(dataDir, 'media', 'life', size === 'large' ? `${id}.jpg` : `${id}-small.jpg`);

const refuse = (status: number, message: string): never => {
	throw new RequestError(status, message);
};
const notJpeg = () => refuse(422, 'The picture is not a complete JPEG file.');

/**
 * The JPEG without its notes, and its longer side. The position, the camera and the time are in such notes. Of the
 * segments with notes only the size of the pixels (JFIF) and the colours (ICC, Adobe) stay.
 */
export function withoutNotes(bytes: Uint8Array): { bytes: Uint8Array; side: number } {
	const all = Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength);
	if (all.length < 4 || all.readUInt16BE(0) !== 0xffd8) notJpeg();
	const kept = [all.subarray(0, 2)];
	let side = 0;
	for (let at = 2; ; ) {
		if (at + 4 > all.length || all[at] !== 0xff) notJpeg();
		const marker = all[at + 1]!;
		// More of these bytes can stand before a marker.
		if (marker === 0xff) {
			at++;
			continue;
		}
		const end = at + 2 + all.readUInt16BE(at + 2);
		if (end > all.length || end < at + 4) notJpeg();
		// The pixels start here. What follows their end, such as a second picture of a camera, goes too.
		if (marker === 0xda) {
			const last = all.indexOf(Buffer.from([0xff, 0xd9]), end);
			if (last < 0 || !side) notJpeg();
			kept.push(all.subarray(at, last + 2));
			return { bytes: Buffer.concat(kept), side };
		}
		if (marker >= 0xc0 && marker <= 0xcf && ![0xc4, 0xc8, 0xcc].includes(marker)) {
			if (end < at + 9) notJpeg();
			side = Math.max(all.readUInt16BE(at + 5), all.readUInt16BE(at + 7));
		}
		const isNote = (marker >= 0xe1 && marker <= 0xef) || marker === 0xfe;
		const isColour = marker === 0xee || (marker === 0xe2 && all.toString('latin1', at + 4, at + 15) === 'ICC_PROFILE');
		if (!isNote || isColour) kept.push(all.subarray(at, end));
		at = end;
	}
}

function clean(bytes: Uint8Array, size: Size): Uint8Array {
	const picture = withoutNotes(bytes);
	if (picture.side > LONGEST_SIDE[size]) refuse(422, `The picture is larger than ${LONGEST_SIDE[size]} pixels.`);
	return picture.bytes;
}

/** Writes a new file in one step. A file that exists stays, so no picture is ever replaced. */
function store(file: string, bytes: Uint8Array): void {
	if (existsSync(file)) return;
	const folder = join(file, '..');
	mkdirSync(folder, { recursive: true });
	const staged = join(folder, `.${randomUUID()}.part`);
	try {
		writeFileSync(staged, bytes);
		syncPath(staged);
		linkSync(staged, file);
		syncPath(folder);
	} catch (error) {
		// Another request stored it first.
		if ((error as NodeJS.ErrnoException).code !== 'EEXIST') throw error;
	} finally {
		rmSync(staged, { force: true });
	}
}

/** The same picture twice gives the same ID and changes nothing. */
export function storePicture(dataDir: string, sent: Uint8Array): { id: string } {
	const bytes = clean(sent, 'large');
	const id = new Bun.CryptoHasher('sha256').update(bytes).digest('hex');
	store(fileOf(dataDir, id, 'large'), bytes);
	return { id };
}

export function storeSmall(dataDir: string, id: string, sent: Uint8Array): { id: string } {
	if (!isPictureId(id) || !existsSync(fileOf(dataDir, id, 'large'))) refuse(404, 'This picture does not exist.');
	store(fileOf(dataDir, id, 'small'), clean(sent, 'small'));
	return { id };
}

/** Without a small copy the large one answers. */
export async function readPicture(dataDir: string, id: string, size: Size): Promise<Uint8Array<ArrayBuffer> | null> {
	if (!isPictureId(id)) return null;
	for (const one of size === 'small' ? (['small', 'large'] as const) : (['large'] as const)) {
		const file = Bun.file(fileOf(dataDir, id, one));
		if (await file.exists()) return file.bytes();
	}
	return null;
}
