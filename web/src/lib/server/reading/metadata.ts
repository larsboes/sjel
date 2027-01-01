import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';
import { checked } from '../records/requests.js';
import { readShared } from '../records/store.js';
import { readingRows } from '../records/reading.js';
import type { Stars } from '../overview/schemas.js';
import { filled, flag, list, nullable, object, text } from '../shape.js';

const details = object({ description: text, topics: list(text), language: text, license: text, pushed_at: text, archived: flag });
export type Details = ReturnType<typeof details> & { fetched_at: string };
type State = { request?: string; failed?: boolean; info?: Details };

export function metadata(db: Database) {
	return new Map(db.query<{key: string; data: string}, []>('select key, data from reading_metadata').all().map(({ key, data }) => [key, JSON.parse(data) as State]));
}

function save(db: Database, key: string, value: State) {
	db.run('insert into reading_metadata values (?, ?) on conflict(key) do update set data = excluded.data', [key, JSON.stringify(value)]);
}

// The homelab web process has no internet access. Only the Mac may look up a public repository on request.
const request = checked(object({ id: filled, revision: filled }));
export function privateKeys(stars: Stars | null) {
	return new Set(stars?.repositories.filter((r) => r.private).map((r) => 'github:' + r.name.toLowerCase()));
}
export function askForDetails(db: Database, body: unknown, blocked: Set<string>) {
	const { id, revision } = request(body);
	const record = readShared(db, 'reading', id);
	if (!record || record.fields.status === 'dismissed' || record.revision !== revision) throw new RequestError(409, 'This link changed. Reload before asking again.');
	const key = String(record.fields.key);
	if (blocked.has(key)) throw new RequestError(422, 'This repository is private.');
	if (!/^github:[\w.-]+\/[\w.-]+$/.test(key)) throw new RequestError(422, 'Choose a GitHub repository.');
	const old = metadata(db).get(key);
	if (!old?.request) save(db, key, { info: old?.info, request: crypto.randomUUID() });
	return { queued: true };
}

export function requests(db: Database, blocked: Set<string>) {
	const pending = [...metadata(db)].filter(([, state]) => state.request);
	if (!pending.length) return [];
	const active = new Set(readingRows(db).filter((r) => r.fields.status !== 'dismissed').map((r) => r.fields.key));
	return pending.flatMap(([key, { request }]) => active.has(key) && !blocked.has(key) ? [{ key, request }] : []).slice(0, 5);
}

const result = checked(object({ key: filled, request: filled, info: nullable(details) }));
export function putDetails(db: Database, body: unknown) {
	const { key, request, info } = result(body);
	const old = metadata(db).get(key);
	if (old?.request !== request) throw new RequestError(409, 'This request is no longer waiting.');
	save(db, key, info ? { info: { ...info, fetched_at: new Date().toISOString() } } : { failed: true, info: old.info });
	return { saved: true };
}
