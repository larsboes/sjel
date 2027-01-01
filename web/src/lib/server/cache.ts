import type { Database } from 'bun:sqlite';
import type { SnapshotName } from './overview/schemas.js';
import type { SnapshotStore } from './overview/snapshots.js';

type Entry = { key: string; value: unknown };

/**
 * Memoizes derived read-only API projections keyed by SQLite revision (both external and same-connection writes)
 * and the stat stamps of only the snapshots the projection reads.
 */
class ProjectionCache {
	#byDb = new WeakMap<Database, Map<string, Entry>>();

	get<T>(
		slot: string,
		db: Database,
		snapshots: SnapshotStore,
		names: readonly SnapshotName[],
		extra: string,
		build: () => T
	): T {
		let entries = this.#byDb.get(db);
		if (!entries) this.#byDb.set(db, (entries = new Map()));
		const dataVersion = db.query<{ data_version: number }, []>('pragma data_version').get()?.data_version ?? 0;
		const totalChanges = db.query<{ changes: number }, []>('select total_changes() as changes').get()?.changes ?? 0;
		const stamps = names.map((name) => `${name}:${snapshots.stamp(name)}`).join('|');
		const key = `${dataVersion}:${totalChanges}|${stamps}|${extra}`;
		const hit = entries.get(slot);
		if (hit?.key === key) return hit.value as T;
		const value = build();
		entries.set(slot, { key, value });
		return value;
	}
}

export const projections = new ProjectionCache();
