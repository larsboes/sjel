import { Database } from 'bun:sqlite';
import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { backupDatabase, migrate, openDatabase, type Area } from './database.js';

let folder: string;
let db: Database;
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'sjel-db-'));
	db = openDatabase(join(folder, 'sjel.sqlite'));
});
afterEach(() => {
	db.close();
	rmSync(folder, { recursive: true });
});

const one: Area = { name: 'notes', migrations: [{ name: 'first', sql: 'create table a (x) ' }] };
const two: Area = {
	name: 'notes',
	migrations: [...one.migrations, { name: 'second', sql: 'alter table a add column y' }]
};
const tables = () =>
	db
		.query<{ name: string }, []>("select name from sqlite_schema where type = 'table' order by 1")
		.all()
		.map((r) => r.name);

test('the database uses a write-ahead log and checks references', () => {
	expect(db.query('pragma journal_mode').get()).toEqual({ journal_mode: 'wal' });
	expect(db.query('pragma foreign_keys').get()).toEqual({ foreign_keys: 1 });
});

test('migrations run once and in order, with a backup only before a change to old data', () => {
	let backups = 0;
	expect(migrate(db, [one], () => backups++)).toEqual(['notes 1 first']);
	expect(migrate(db, [one], () => backups++)).toEqual([]);
	expect(backups).toBe(0);
	expect(migrate(db, [two], () => backups++)).toEqual(['notes 2 second']);
	expect(backups).toBe(1);
});

test('the release before still starts after a rollback', () => {
	migrate(db, [two]);
	expect(migrate(db, [one])).toEqual([]);
});

test('a broken migration changes nothing', () => {
	const broken: Area = {
		name: 'notes',
		migrations: [...one.migrations, { name: 'bad', sql: 'create table b (x); create table a (x)' }]
	};
	expect(() => migrate(db, [broken])).toThrow();
	expect(tables()).toEqual(['a', 'migrations']);
	expect(migrate(db, [two])).toEqual(['notes 2 second']);
});

test('a changed history and a failed backup stop the start', () => {
	migrate(db, [one]);
	const renamed: Area = { name: 'notes', migrations: [{ name: 'other', sql: 'select 1' }] };
	expect(() => migrate(db, [renamed])).toThrow('"first" in the database and "other" in the app');
	expect(() =>
		migrate(db, [two], () => {
			throw new Error('disk full');
		})
	).toThrow('disk full');
	expect(db.query('select count(*) as n from migrations').get()).toEqual({ n: 1 });
});

test('a backup has every commit, stands alone and never replaces a file', () => {
	migrate(db, [one]);
	db.run('insert into a values (1), (2)');
	const target = join(folder, 'backups', 'copy.sqlite');
	backupDatabase(db, target);
	db.run('insert into a values (3)');
	expect(readdirSync(join(folder, 'backups'))).toEqual(['copy.sqlite']);
	const copy = new Database(target, { readonly: true });
	expect(copy.query('select count(*) as n from a').get()).toEqual({ n: 2 });
	copy.close();
	expect(() => backupDatabase(db, target)).toThrow('already exists');
});
