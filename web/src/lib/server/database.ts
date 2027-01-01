import { Database } from 'bun:sqlite';
import { closeSync, existsSync, fsyncSync, mkdirSync, openSync, renameSync, rmSync } from 'node:fs';
import { dirname, join } from 'node:path';

/**
 * One area of the app with its own tables. Its migrations are numbered from 1 by their position.
 * A released migration never changes, and a new one only adds: the release before it must still run after a
 * rollback.
 */
export type Area = { name: string; migrations: { name: string; sql: string }[] };

export function openDatabase(file: string): Database {
	const db = new Database(file, { create: true, strict: true });
	db.run('pragma journal_mode = wal');
	// `full` keeps the last commit through a power loss.
	db.run('pragma synchronous = full');
	db.run('pragma foreign_keys = on');
	db.run('pragma busy_timeout = 5000');
	db.run('pragma cache_size = -16000');
	db.run('pragma mmap_size = 268435456');
	db.run('pragma temp_store = memory');
	return db;
}

/**
 * Applies the missing migrations, each in its own transaction. `beforeChange` runs once before the first change
 * to a database that already has tables. Returns the names of the applied migrations.
 */
export function migrate(db: Database, areas: Area[], beforeChange?: () => void): string[] {
	db.run(`create table if not exists migrations (
		area text not null, number integer not null, name text not null, applied_at text not null,
		primary key (area, number)
	) strict`);
	const applied = db
		.query<{ area: string; number: number; name: string }, []>(
			'select area, number, name from migrations'
		)
		.all();
	const pending: { area: string; number: number; name: string; sql: string }[] = [];
	for (const { name: area, migrations } of areas) {
		for (const [index, migration] of migrations.entries()) {
			const number = index + 1;
			const row = applied.find((r) => r.area === area && r.number === number);
			if (!row) pending.push({ area, number, ...migration });
			else if (row.name !== migration.name)
				throw new Error(
					`Migration ${area} ${number} is "${row.name}" in the database and "${migration.name}" in the app.`
				);
		}
	}
	if (pending.length && applied.length) beforeChange?.();
	const note = db.query('insert into migrations values (?, ?, ?, ?)');
	for (const { area, number, name, sql } of pending) {
		db.transaction(() => {
			db.run(sql);
			note.run(area, number, name, new Date().toISOString());
		})();
	}
	return pending.map(({ area, number, name }) => `${area} ${number} ${name}`);
}

/**
 * Writes a complete, checked copy to `target`, also while the app writes. The copy is one file without a
 * write-ahead log. It never replaces a file.
 */
export function backupDatabase(db: Database, target: string): void {
	if (existsSync(target)) throw new Error(`The backup ${target} already exists.`);
	mkdirSync(dirname(target), { recursive: true });
	const staged = `${target}.part`;
	rmSync(staged, { force: true });
	try {
		db.query('vacuum into ?').run(staged);
		const copy = new Database(staged, { readonly: true });
		try {
			const result = copy
				.query<{ integrity_check: string }, []>('pragma integrity_check')
				.get()?.integrity_check;
			if (result !== 'ok') throw new Error(`The backup is damaged: ${result}`);
		} finally {
			copy.close();
		}
		syncPath(staged);
		renameSync(staged, target);
		syncPath(dirname(target));
	} finally {
		rmSync(staged, { force: true });
	}
}

/** Waits until a file, or the list of files in a folder, is on the disk. */
export function syncPath(path: string): void {
	const handle = openSync(path, 'r');
	try {
		fsyncSync(handle);
	} finally {
		closeSync(handle);
	}
}

/** A new file name in `backups/`, such as `2026-12-23T14-05-09-120Z-before-import.sqlite`. */
export function backupPath(dataDir: string, reason: string): string {
	const stamp = new Date().toISOString().replace(/[:.]/g, '-');
	return join(dataDir, 'backups', `${stamp}-${reason}.sqlite`);
}
