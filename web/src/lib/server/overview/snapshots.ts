import { randomUUID } from 'node:crypto';
import { readFileSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { parseJson, RequestError } from '../body.js';
import { syncPath } from '../database.js';
import { notifyChange } from '../events.js';
import { ShapeError, type Shape } from '../shape.js';
import { SCHEMAS, type Snapshot, type SnapshotName } from './schemas.js';

export type Loaded<T> = { state: 'ok'; data: T } | { state: 'missing' } | { state: 'unreadable' };
type Cached = { stamp: string; value: Loaded<unknown> };

function check<N extends SnapshotName>(name: N, bytes: Uint8Array): Snapshot<N> {
	const shape = SCHEMAS[name] as Shape<unknown>;
	try {
		return shape(parseJson(bytes), '') as Snapshot<N>;
	} catch (error) {
		if (error instanceof ShapeError) throw new RequestError(422, error.message);
		throw error;
	}
}

/** The last valid copy of each file from the Mac. The Mac owns them, so the app only replaces them whole. */
export class SnapshotStore {
	#cache = new Map<SnapshotName, Cached>();

	constructor(private readonly folder: string) {}

	#file(name: SnapshotName): string {
		return join(this.folder, `${name}.json`);
	}

	/** Checks first and then replaces the file in one step, so a wrong or half upload keeps the old file. */
	put(name: SnapshotName, bytes: Uint8Array): void {
		check(name, bytes);
		const file = this.#file(name);
		const staged = `${file}.${randomUUID()}.part`;
		try {
			writeFileSync(staged, bytes);
			syncPath(staged);
			renameSync(staged, file);
			syncPath(dirname(file));
			notifyChange('snapshot', name);
		} finally {
			rmSync(staged, { force: true });
		}
	}

	/** Stat stamp for cache invalidation without reading or parsing the file. */
	stamp(name: SnapshotName): string {
		const stat = statSync(this.#file(name), { throwIfNoEntry: false });
		return stat ? `${stat.ino}:${stat.mtimeMs}:${stat.size}` : 'missing';
	}

	get<N extends SnapshotName>(name: N): Loaded<Snapshot<N>> {
		const file = this.#file(name);
		const stat = statSync(file, { throwIfNoEntry: false });
		if (!stat) return { state: 'missing' };
		const stamp = `${stat.ino} ${stat.mtimeMs} ${stat.size}`;
		const cached = this.#cache.get(name);
		if (cached?.stamp === stamp) return cached.value as Loaded<Snapshot<N>>;
		let value: Loaded<Snapshot<N>>;
		try {
			value = { state: 'ok', data: check(name, readFileSync(file)) };
		} catch {
			// After a rollback, the file can be newer than the app understands.
			// Only the name: the error can give the name of a project, and the journal is not encrypted.
			console.error(`Cannot read the snapshot ${name}.`);
			value = { state: 'unreadable' };
		}
		this.#cache.set(name, { stamp, value });
		return value;
	}
}
