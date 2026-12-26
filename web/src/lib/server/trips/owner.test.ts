import type { Database } from 'bun:sqlite';
import { afterEach, beforeEach, expect, setSystemTime, test } from 'bun:test';
import { join } from 'node:path';
import { migrate, openDatabase } from '../database.js';
import { importBundle, parseBundle } from '../records/import.js';
import { records } from '../records/migrations.js';
import { trips } from './migrations.js';
import { moveTrips, ownerReport, parseMove } from './owner.js';
import { changeTrip, createTrip, readTrip, restoreTrip } from './service.js';

const sample = await Bun.file(join(import.meta.dir, '../../../../../records-export/sample.json')).json();
const TRIP = sample.trips[0].id as string;
const FRESH = { title: 'Own trip', start: null, end: null, timezone: 'Europe/Berlin', currency: 'EUR' };

let db: Database;
let backups: number;
let minute: number;
/** Each step happens a minute after the one before. */
const later = () => setSystemTime(new Date(Date.UTC(2030, 0, 1, 0, minute++)));
const load = (bundle: unknown) => (later(), importBundle(db, parseBundle(bundle), () => {}));
const move = (body: object) => (later(), moveTrips(db, parseMove(body), () => `copy-${++backups}`));
const toApp = (bundle: unknown = sample, more: object = {}) => move({ owner: 'app', write: true, bundle, ...more });
const toVault = () => move({ owner: 'vault', write: true });
const rename = (title: string) => {
	later();
	const base_revision = readTrip(db, TRIP).revision;
	return changeTrip(db, TRIP, { base_revision, summary: 'Test', operations: [{ type: 'update_trip', changes: { title } }] });
};
const noteWith = (title: string) => {
	const next = structuredClone(sample);
	next.trips[0].fields.title = title;
	return next;
};
const everything = () => ['record_owners', 'trips', 'trip_days', 'trip_plans'].map((table) => db.query(`select * from ${table}`).all());
const error = (status: number, message: string) => expect.objectContaining({ status, message: expect.stringContaining(message) });
const thrown = (work: () => unknown) => {
	try {
		return work();
	} catch (caught) {
		return caught;
	}
};

beforeEach(() => {
	db = openDatabase(':memory:');
	migrate(db, [records, trips]);
	[backups, minute] = [0, 0];
	load(sample);
	createTrip(db, FRESH);
});
afterEach(() => void setSystemTime());

test('a move needs an import without a difference to the vault', () => {
	const before = everything();
	const added = structuredClone(sample);
	added.trips.push({ ...added.trips[0], id: 'new', source: 'New.md' });
	const cases: [object, string][] = [
		[noteWith('Changed'), '0 new and 1 changed trips'],
		[added, '1 new and 0 changed trips'],
		[{ ...sample, trips: [] }, '1 stored trips have no note']
	];
	for (const [bundle, message] of cases) {
		expect(move({ owner: 'app', bundle })).toMatchObject({ written: false, problem: expect.stringContaining(message) });
		expect(thrown(() => toApp(bundle))).toEqual(error(409, message));
	}
	expect(thrown(() => move({ owner: 'app' }))).toEqual(error(422, 'needs a new bundle'));
	expect(thrown(() => toVault())).toEqual(error(409, 'belong to the vault already'));
	expect(thrown(() => parseMove({ owner: 'me' }))).toEqual(error(422, 'owner is not'));
	expect([everything(), backups]).toEqual([before, 0]);
});

test('without write a move only reports, and with it a backup runs first', () => {
	const before = everything();
	const report = { owner: 'vault', imported: 1, app_only: 1, edited: 0, note_newer: 0 };
	expect(move({ owner: 'app', bundle: sample })).toMatchObject({ ...report, to: 'app', written: false, problem: null, backup: null });
	expect([everything(), backups]).toEqual([before, 0]);
	const failed = thrown(() => moveTrips(db, parseMove({ owner: 'app', write: true, bundle: sample }), () => { throw new Error('disk full'); }));
	expect(failed).toEqual(new Error('disk full'));
	expect(everything()).toEqual(before);
	expect(toApp()).toMatchObject({ ...report, owner: 'app', written: true, backup: 'copy-1' });
	expect(readTrip(db, TRIP).locked).toBeNull();
	expect(load(noteWith('Ignored')).trips.refused).toBe(1);
});

test('the way back counts the trips with changes from the app and deletes none', () => {
	toApp();
	rename('Edited');
	expect(move({ owner: 'vault' })).toMatchObject({ edited: 1, app_only: 1, written: false });
	toVault();
	expect(readTrip(db, TRIP)).toMatchObject({ home: 'vault', plan: { title: 'Lumen Bay in May' } });
	expect(load(sample).trips.unchanged).toBe(1);
	// The note did not change, so the state of the app comes back as it was.
	expect(toApp()).toMatchObject({ edited: 1, note_newer: 0 });
	expect(readTrip(db, TRIP)).toMatchObject({ revision: 1, plan: { title: 'Edited' } });
});

test('a note that changed in the meantime shows, and the state of the app stays as an earlier revision', () => {
	toApp();
	rename('Edited');
	toVault();
	load(noteWith('From the note'));
	expect(toApp(noteWith('From the note'))).toMatchObject({ edited: 1, note_newer: 1 });
	expect(readTrip(db, TRIP)).toMatchObject({ revision: 2, plan: { title: 'From the note' } });
	expect(db.query('select summary from trip_plans where trip_id = ? and revision = 2').get(TRIP)).toEqual({ summary: 'The note changed in the vault' });
	later();
	expect(restoreTrip(db, TRIP, 2, 1).plan.title).toBe('Edited');
	// The next round has nothing new to put on top.
	toVault();
	expect(toApp(noteWith('From the note'))).toMatchObject({ note_newer: 0 });
	expect(readTrip(db, TRIP)).toMatchObject({ revision: 3, plan: { title: 'Edited' } });
});

test('a tie of the times never hides the note', () => {
	toApp();
	rename('Edited');
	db.run('update trips set imported_at = (select max(saved_at) from trip_plans where trip_id = trips.id)');
	expect(ownerReport(db).note_newer).toBe(1);
});

test('a trip whose note was deleted moves only with its exact number', () => {
	const gone = { ...sample, trips: [] };
	expect(thrown(() => toApp(gone, { accept_missing: 2 }))).toEqual(error(409, '1 stored trips'));
	expect(toApp(gone, { accept_missing: 1 })).toMatchObject({ written: true });
	expect(readTrip(db, TRIP).locked).toBeNull();
});
