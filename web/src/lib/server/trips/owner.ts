/**
 * Moves the trips between the vault and the app. The owner decides which side is the truth, so a move changes no
 * record and no plan that exists. It is not a migration: a new database starts with the vault and takes an import.
 */
import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';
import { parseBundle, planImport, type Counts } from '../records/import.js';
import { importProblem, owner, type Owner } from '../records/owner.js';
import { checked } from '../records/requests.js';
import { anything, flag, integer, object, optional } from '../shape.js';
import { restoreTrip } from './service.js';

export const parseMove = checked(
	object({
		owner,
		write: optional(flag, false),
		/** How many trips may be stored without a note in the vault, because the owner deleted the note. */
		accept_missing: optional(integer, 0),
		bundle: optional(anything, undefined)
	})
);
export type Move = ReturnType<typeof parseMove>;

/** Totals only, because an answer can end in a log. */
export type Report = {
	owner: Owner;
	/** Trips with a record from the vault. */
	imported: number;
	/** Trips that were made in the app. No move touches them. */
	app_only: number;
	/** Imported trips with at least one change from the app. While the vault owns the trips, these changes are hidden. */
	edited: number;
	/** Of these, the trips whose note was imported again after the last change in the app. */
	note_newer: number;
};
export type MoveReport = Report & { to: Owner; written: boolean; problem: string | null; import: Counts | null; backup: string | null };

/** `imported_at` moves only when the content of a note changed. In a tie the note counts as newer, so it is never hidden. */
const NOTE_NEWER = `select p.trip_id as id, p.revision from trip_plans as p join trips as r on r.id = p.trip_id
	where p.revision = (select max(revision) from trip_plans where trip_id = p.trip_id) and r.imported_at >= p.saved_at`;

export function ownerReport(db: Database): Report {
	const count = (sql: string) => db.query<{ n: number }, []>(`select count(*) as n from (${sql})`).get()!.n;
	return {
		owner: db.query<{ owner: Owner }, []>("select owner from record_owners where kind = 'trips'").get()!.owner,
		imported: count('select id from trips'),
		app_only: count('select distinct trip_id from trip_plans where trip_id not in (select id from trips)'),
		edited: count('select distinct trip_id from trip_plans where trip_id in (select id from trips)'),
		note_newer: count(NOTE_NEWER)
	};
}

/**
 * Without `write` it only reports. `backup` runs before the first change and returns the name of the checked copy.
 *
 * A trip can have changes from the app and a note that changed later, while the vault owned the trips. A move to the
 * app then stores the note as a new revision on top. So the newest state shows, and the app's own one stays as the
 * revision before it.
 */
export function moveTrips(db: Database, move: Move, backup: () => string): MoveReport {
	const before = ownerReport(db);
	let counts: Counts | null = null;
	let problem: string | null = null;
	if (before.owner === move.owner) problem = `The trips belong to the ${move.owner} already.`;
	else if (move.owner === 'app') {
		if (move.bundle === undefined) throw new RequestError(422, 'A move to the app needs a new bundle of the vault, to compare it with the last import.');
		counts = planImport(db, parseBundle(move.bundle)).counts.trips;
		problem = importProblem('trips', counts, move.accept_missing);
	}
	const report = { ...before, to: move.owner, written: false, problem, import: counts, backup: null };
	if (!move.write) return report;
	if (problem) throw new RequestError(409, `${problem} Nothing was changed.`);
	const copy = backup();
	db.transaction(() => {
		db.query("update record_owners set owner = ? where kind = 'trips'").run(move.owner);
		if (move.owner === 'app')
			for (const { id, revision } of db.query<{ id: string; revision: number }, []>(NOTE_NEWER).all())
				restoreTrip(db, id, revision, 0, 'The note changed in the vault');
	}).immediate();
	return { ...report, owner: move.owner, written: true, backup: copy };
}
