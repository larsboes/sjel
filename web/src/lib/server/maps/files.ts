import { readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';

/** The base maps are public OpenStreetMap data and several gigabytes, so they are neither in the release nor in the data folder that the backup reads. */
export const NODE_MAPS_DIR = '/var/lib/sjel-web/maps';
/** The browser asks for parts of a file. `v` in the address changes with the file, so a part can stay in its cache. */
export const MAP_FILE_ROUTE = '/api/maps/[name]';

/** Other names, such as the hidden ones of an upload that still runs, are not there. */
const NAME = /^[a-z0-9][a-z0-9-]*\.pmtiles$/;
type Stored = { path: string; bytes: number; tag: string };

function find(folder: string, name: string): Stored | null {
	if (!NAME.test(name)) return null;
	const path = join(folder, name);
	const stat = statSync(path, { throwIfNoEntry: false });
	return stat?.isFile() && stat.size ? { path, bytes: stat.size, tag: `${stat.size.toString(36)}-${Math.floor(stat.mtimeMs).toString(36)}` } : null;
}

export type BaseMap = { name: string; href: string; bytes: number };
/** Every base map in the folder. Without the folder there is none, and the page draws outlines. */
export function baseMaps(folder: string): BaseMap[] {
	let names: string[];
	try {
		names = readdirSync(folder).sort();
	} catch {
		return [];
	}
	return names.flatMap((name) => {
		const file = find(folder, name);
		return file ? [{ name, href: `/api/maps/${name}?v=${file.tag}`, bytes: file.bytes }] : [];
	});
}

/** One part, as `bytes=<from>-<to>`, `bytes=<from>-` or `bytes=-<last>`. Undefined: ignore the header. Null: nothing of the file is in it. */
function partOf(header: string, bytes: number): [from: number, to: number] | null | undefined {
	const [, first, last] = /^bytes=(\d*)-(\d*)$/.exec(header.trim()) ?? [];
	if (first === undefined || last === undefined || (!first && !last)) return undefined;
	if (first && last && Number(last) < Number(first)) return undefined;
	const from = first ? Number(first) : Math.max(0, bytes - Number(last));
	const to = first && last ? Math.min(Number(last), bytes - 1) : bytes - 1;
	return from > to ? null : [from, to];
}

export function mapFile(folder: string, name: string, request: Request): Response {
	const file = find(folder, name);
	if (!file) return Response.json({ error: 'This base map does not exist.' }, { status: 404 });
	const ETag = `"${file.tag}"`;
	const headers = { 'Content-Type': 'application/octet-stream', 'Accept-Ranges': 'bytes', ETag };
	const wanted = request.headers.get('Range');
	const same = request.headers.get('If-Range');
	const part = wanted && (!same || same === ETag) ? partOf(wanted, file.bytes) : undefined;
	if (part === null) return new Response(null, { status: 416, headers: { ...headers, 'Content-Range': `bytes */${file.bytes}` } });
	const source = Bun.file(file.path);
	if (!part) return new Response(source, { headers: { ...headers, 'Content-Length': String(file.bytes) } });
	const [from, to] = part;
	return new Response(source.slice(from, to + 1), {
		status: 206,
		headers: { ...headers, 'Content-Length': String(to - from + 1), 'Content-Range': `bytes ${from}-${to}/${file.bytes}` }
	});
}
