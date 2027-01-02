/**
 * The only way to change a trip. Each change names the revision that it was made for. When the trip has moved on,
 * nothing is stored and the answer says so. An error never holds content of a trip, because a log could keep it.
 */
import type { OfflineCopy } from '#lib/trips/offline.js';
import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';
import { notifyChange } from '../events.js';
import { applyOperations, ChangeError, hasBooking } from '#lib/trips/apply.js';
import { conflictsOf, nextDetails, nextItem, nightsWithoutStay, nightText, pickCurrent, stayOf, spanOf } from '#lib/trips/insights.js';
import { partsOf, type OwnField, type OwnKind } from '#lib/trips/custom.js';
import { localTime } from '#lib/trips/time.js';
import { blankPlan, completePlan, nameOf, type BookingTrip, type Change, type Original, type Packed, type PackingChange, type Plan, type TripSummary, type TripView } from '#lib/trips/model.js';
import type { NewTrip } from './shapes.js';
import { gearFor, itemExists } from './gear.js';
import { outfitPreview } from './preparation.js';
import { arrivalsOf } from './arrivals.js';
import { originalOf, placeExists, placesOf, planOf, tripHeads, tripRecord } from './vault.js';

const VAULT_OWNS = 'This trip lives in the vault, so it is read-only here. Change it in Obsidian.';

/** True until the owner moves the imported trips to the app. A trip that was made here has no record, so it is not asked. */
function vaultOwns(db: Database): boolean {
	return (
		db.query<{ owner: string }, []>("select owner from record_owners where kind = 'trips'").get()?.owner !== 'app'
	);
}
/** Why this trip is read-only, or null. */
function lockOf(db: Database, id: string): string | null {
	return tripRecord(db, id) && vaultOwns(db) ? VAULT_OWNS : null;
}
function needUnlocked(db: Database, id: string): void {
	const locked = lockOf(db, id);
	if (locked) throw new RequestError(409, locked);
}
const isDeleted = (db: Database, id: string) =>
	db.query('select 1 from trip_deleted where trip_id = ?').get(id) !== null;

type PlanRow = { trip_id: string; revision: number; plan: string };
function latest(db: Database, id: string): { revision: number; plan: Plan } | null {
	const row = db
		.query<PlanRow, [string]>(
			'select trip_id, revision, plan from trip_plans where trip_id = ? order by revision desc limit 1'
		)
		.get(id);
	return row && { revision: row.revision, plan: readPlan(row.plan) };
}
function readPlan(text: string): Plan {
	const plan = JSON.parse(text) as Plan;
	// After a rollback, an older release must not drop fields that it does not know.
	if (plan.format !== 1) throw new RequestError(409, 'A newer release of the app wrote this trip. Update the app.');
	return completePlan(plan);
}

function current(db: Database, id: string): { revision: number; plan: Plan } {
	if (isDeleted(db, id)) throw new RequestError(404, 'This trip is deleted. The list of trips can bring it back.');
	const record = tripRecord(db, id);
	// While the vault owns trips, its note is the truth. Then no plan can be written either.
	const stored = lockOf(db, id) ? null : latest(db, id);
	if (stored) return stored;
	if (!record) throw new RequestError(404, 'There is no such trip.');
	return { revision: 0, plan: planOf(db, record, !lockOf(db, id)) };
}

export function listTrips(db: Database): TripSummary[] {
	return summaries(db, false);
}
/** Both scheduled stops and candidates saved for later, which are `saved`. */
export function tripsWithPlace(db: Database, placeId: string): (TripSummary & { saved: boolean })[] {
	const linked = db.query<{ id: string }, [string]>(
		`select value ->> 'id' as id from places, json_each(places.links)
		 where places.id = ? and value ->> 'in' = 'trips'`
	).all(placeId);
	const saved = new Set(linked.map((link) => link.id));
	const trips = listTrips(db).filter(({ newer }) => !newer);
	const unchecked = trips.filter(({ id }) => !saved.has(id)).map(({ id }) => id);
	const plans = readTripsForExplore(db, unchecked);
	return trips
		.filter(({ id }) => saved.has(id) || plans.get(id)!.plan.days.some((d) => d.items.some((item) => item.place_id === placeId)))
		.map((trip) => ({ ...trip, saved: saved.has(trip.id) }));
}
/** The trips that a booking can go into: with dates, open for changes, and neither an example nor cancelled. */
export function bookingTrips(db: Database): BookingTrip[] {
	return listTrips(db).flatMap(({ id, title, home, newer, sample, status, start, end, timezone }) => {
		if (home !== 'app' || newer || sample || status === 'cancelled' || !start || !end) return [];
		const { revision, plan } = current(db, id);
		const links = new Map(plan.sources.filter((s) => s.url).map((s) => [s.id, s.url]));
		const booked = plan.days.flatMap((d) => d.items).flatMap((item) => item.source_ids.flatMap((source) => {
			const url = links.get(source);
			return url ? [{ url, item_id: item.id }] : [];
		}));
		return [{ id, title, start, end, timezone, currency: plan.currency, revision, booked }];
	});
}
/** The deleted trips, the last one first. */
export function deletedTrips(db: Database): TripSummary[] {
	const when = new Map(
		db.query<{ trip_id: string; deleted_at: string }, []>('select * from trip_deleted').all().map((r) => [r.trip_id, r.deleted_at])
	);
	return summaries(db, true).sort((a, b) => when.get(b.id)!.localeCompare(when.get(a.id)!));
}
/** Own fields and kinds of the other trips, the ones used last first, to use them again. */
export function ownParts(db: Database, except: string): { kinds: OwnKind[]; fields: OwnField[] } {
	const rows = db
		.query<{ plan: string }, [string]>(
			`select plan from trip_plans as p where trip_id <> ? and trip_id not in (select trip_id from trip_deleted)
			and revision = (select max(revision) from trip_plans where trip_id = p.trip_id) order by saved_at desc`
		)
		.all(except);
	const kinds = new Map<string, OwnKind>();
	const fields = new Map<string, OwnField>();
	for (const { plan } of rows) {
		const stored = JSON.parse(plan) as Plan;
		if (stored.format !== 1 || !stored.custom) continue;
		for (const kind of stored.custom.kinds) if (!kind.removed && !kinds.has(kind.id)) kinds.set(kind.id, kind);
		// A field that came from a note belongs to that trip alone.
		for (const field of stored.custom.fields) if (!field.removed && !field.id.startsWith('vault-') && !fields.has(field.id)) fields.set(field.id, field);
	}
	return { kinds: [...kinds.values()], fields: [...fields.values()] };
}
function summaries(db: Database, deleted: boolean): TripSummary[] {
	const locked = vaultOwns(db);
	const home = locked ? 'vault' : 'app';
	const all = new Map<string, TripSummary>(
		tripHeads(db).map((head) => [head.id, { ...head, home, windows: [], length: null, sample: false, picture: '', newer: false }])
	);
	const rows = db
		.query<PlanRow, []>(
			`select trip_id, revision, plan from trip_plans as p
			where revision = (select max(revision) from trip_plans where trip_id = p.trip_id)`
		)
		.all();
	for (const row of rows) {
		if (locked && all.has(row.trip_id)) continue;
		all.set(row.trip_id, summaryOf(db, row));
	}
	const gone = new Set(db.query<{ trip_id: string }, []>('select trip_id from trip_deleted').all().map((r) => r.trip_id));
	return [...all.values()].filter((trip) => gone.has(trip.id) === deleted);
}
const summaryCache = new WeakMap<Database, Map<string, TripSummary>>();
const SUMMARY_CACHE_LIMIT = 256;

function summaryOf(db: Database, row: PlanRow): TripSummary {
	let cache = summaryCache.get(db);
	if (!cache) summaryCache.set(db, (cache = new Map()));
	const key = `${row.trip_id}\n${row.revision}\n${Bun.hash(row.plan)}`;
	const hit = cache.get(key);
	if (hit) return hit;
	const plan = JSON.parse(row.plan) as Plan;
	let summary: TripSummary;
	if (plan.format !== 1) {
		// Only the name is read, because the rest can have another meaning.
		const title = typeof plan.title === 'string' && plan.title ? plan.title : 'Trip without a readable name';
		summary = { id: row.trip_id, title, status: '', start: null, end: null, timezone: 'UTC', days: 0, home: 'app', windows: [], length: null, sample: false, picture: '', newer: true };
	} else {
		const { title, status, start, end, timezone, days, windows, length, sample, picture, custom } = completePlan(plan);
		summary = { id: row.trip_id, title, status, start, end, timezone, days: days.length, home: 'app', windows, length, sample, picture, newer: false, ideasHidden: custom.hidden.includes('ideas') };
	}
	if (cache.size >= SUMMARY_CACHE_LIMIT) cache.clear();
	cache.set(key, summary);
	return summary;
}

export function readTrip(db: Database, id: string): TripView {
	const { revision, plan } = current(db, id);
	const packing = readPacking(db, id);
	return {
		id,
		home: lockOf(db, id) ? 'vault' : 'app',
		deletable: !tripRecord(db, id),
		revision,
		locked: lockOf(db, id),
		plan,
		...placesOf(db, id, plan),
		packing,
		gear: gearFor(
			db,
			packing.flatMap((p) => p.item_id ?? [])
		),
		arrivals: arrivalsOf(db, id)
	};
}

/** Plans and packed item IDs for the given readable trips in two batched queries, without places, gear details or arrivals. */
export function readTripsForExplore(db: Database, ids: string[]): Map<string, { plan: Plan; packingItemIds: string[] }> {
	const result = new Map<string, { plan: Plan; packingItemIds: string[] }>();
	if (!ids.length) return result;
	const wanted = new Set(ids);
	const locked = vaultOwns(db);
	const stored = new Map<string, Plan>();
	if (!locked) {
		for (const row of db
			.query<PlanRow, []>(
				`select trip_id, revision, plan from trip_plans as p
				where revision = (select max(revision) from trip_plans where trip_id = p.trip_id)`
			)
			.all()) {
			if (wanted.has(row.trip_id)) stored.set(row.trip_id, readPlan(row.plan));
		}
	}
	const packingByTrip = new Map<string, string[]>();
	for (const row of db
		.query<{ trip_id: string; item_id: string }, []>('select trip_id, item_id from trip_packing where item_id is not null')
		.all()) {
		if (!wanted.has(row.trip_id)) continue;
		const list = packingByTrip.get(row.trip_id);
		if (list) list.push(row.item_id);
		else packingByTrip.set(row.trip_id, [row.item_id]);
	}
	for (const id of ids) {
		const plan = stored.get(id) ?? current(db, id).plan;
		result.set(id, { plan, packingItemIds: packingByTrip.get(id) ?? [] });
	}
	return result;
}

export function readOriginal(db: Database, id: string): Original | null {
	const record = tripRecord(db, id);
	return record && originalOf(db, record);
}

/** The plan that a change would give. It stores nothing, so a proposal can be shown before it is applied. */
export function previewChange(db: Database, id: string, change: Change): Plan {
	needUnlocked(db, id);
	const { revision, plan } = current(db, id);
	needRevision(change.base_revision, revision);
	return applyChecked(db, id, plan, change.operations);
}
/** Applies the operations, and checks what only the database knows. */
function applyChecked(db: Database, id: string, plan: Plan, operations: Change['operations']): Plan {
	let next: Plan;
	try {
		next = applyOperations(plan, operations);
	} catch (error) {
		if (error instanceof ChangeError) throw new RequestError(422, error.message);
		throw error;
	}
	const known = new Set(plan.days.flatMap((d) => d.items.map((i) => i.place_id)));
	for (const { place_id } of next.days.flatMap((d) => d.items))
		if (place_id !== null && !known.has(place_id) && !placeExists(db, place_id))
			throw new RequestError(422, 'An item points to a place that is not stored.');
	const bookings = operations.filter((op) => op.type === 'add_booking');
	if (bookings.length)
		for (const other of readable(listTrips(db)))
			if (other.id !== id && bookings.some((booking) => hasBooking(current(db, other.id).plan, booking)))
				throw new RequestError(422, 'This booking is already in another trip.');
	return next;
}
function needRevision(base: number, revision: number): void {
	if (base !== revision)
		throw new RequestError(409, 'This trip was changed somewhere else in the meantime. Nothing was saved.');
}

function hasChangeID(db: Database, id: string, changeID: string | undefined): boolean {
	if (!changeID) return false;
	return db.query('select 1 from trip_plans where trip_id = ? and change_id = ?').get(id, changeID) !== null;
}

function store(
	db: Database,
	id: string,
	revision: number,
	plan: Plan,
	summary: string,
	changeID: string | null = null
): void {
	db.query('insert into trip_plans (trip_id, revision, plan, summary, saved_at, change_id) values (?, ?, ?, ?, ?, ?)').run(
		id,
		revision,
		JSON.stringify(plan),
		summary,
		new Date().toISOString(),
		changeID
	);
	notifyChange('trips', id);
}

export type TripRevisionSummary = {
	revision: number;
	summary: string;
	saved_at: string;
	change_id: string | null;
};

/** Metadata list of saved revisions for conflict display and idempotency checks. Contains no full plan payload. */
export function listRevisions(db: Database, id: string): TripRevisionSummary[] {
	if (isDeleted(db, id)) throw new RequestError(404, 'This trip is deleted. The list of trips can bring it back.');
	const rows = db
		.query<TripRevisionSummary, [string]>(
			'select revision, summary, saved_at, change_id from trip_plans where trip_id = ? order by revision desc'
		)
		.all(id);
	if (!rows.length && !tripRecord(db, id)) throw new RequestError(404, 'There is no such trip.');
	return rows;
}

export function changeTrip(db: Database, id: string, change: Change): TripView {
	return db
		.transaction(() => {
			if (hasChangeID(db, id, change.change_id)) return readTrip(db, id);
			const plan = previewChange(db, id, change);
			store(db, id, change.base_revision + 1, plan, change.summary, change.change_id ?? null);
			return readTrip(db, id);
		})
		.immediate();
}

/** Brings an earlier revision back as a new one, so the undone state is kept too. */
export function restoreTrip(
	db: Database,
	id: string,
	base: number,
	revision: number,
	summary = `Back to revision ${revision}`,
	changeID?: string
): TripView {
	return db
		.transaction(() => {
			if (hasChangeID(db, id, changeID)) return readTrip(db, id);
			needUnlocked(db, id);
			needRevision(base, current(db, id).revision);
			const row = db
				.query<{ plan: string }, [string, number]>('select plan from trip_plans where trip_id = ? and revision = ?')
				.get(id, revision);
			const record = revision === 0 ? tripRecord(db, id) : null;
			const plan = row ? readPlan(row.plan) : record && planOf(db, record, true);
			if (!plan) throw new RequestError(404, 'There is no such revision.');
			store(db, id, base + 1, plan, summary, changeID ?? null);
			return readTrip(db, id);
		})
		.immediate();
}

/** A trip that is made here belongs to the app from its first revision, also while the vault owns the imported ones. */
type Fresh = Omit<NewTrip, 'id' | 'operations'> & Partial<Pick<NewTrip, 'id' | 'operations'>>;
export function createTrip(db: Database, trip: Fresh): string {
	const { title, start, end, timezone, currency, operations = [], id = crypto.randomUUID() } = trip;
	return db
		.transaction(() => {
			if (tripRecord(db, id) || db.query('select 1 from trip_plans where trip_id = ?').get(id))
				throw new RequestError(409, 'A trip with this ID exists already.');
			const plan = applyChecked(db, id, blankPlan({ title, timezone, currency }), [
				{ type: 'set_dates', start, end, move_days: false },
				...operations
			]);
			if (!plan.days.length)
				plan.days = [{ id: crypto.randomUUID(), date: null, title: '', notes: '', origin: null, items: [] }];
			store(db, id, 1, plan, 'New trip');
			return id;
		})
		.immediate();
}

/** Hides a trip of the app. Nothing of it is removed, so `undeleteTrip` brings back everything. */
export function deleteTrip(db: Database, id: string): void {
	if (tripRecord(db, id)) throw new RequestError(409, 'This trip came from the vault, so it cannot be deleted here.');
	if (!db.query('select 1 from trip_plans where trip_id = ?').get(id)) throw new RequestError(404, 'There is no such trip.');
	db.query('insert into trip_deleted (trip_id, deleted_at) values (?, ?) on conflict do nothing').run(id, new Date().toISOString());
	notifyChange('trips', id);
}
export function undeleteTrip(db: Database, id: string): void {
	const { changes } = db.query('delete from trip_deleted where trip_id = ?').run(id);
	if (!changes) throw new RequestError(404, 'This trip is not deleted.');
	notifyChange('trips', id);
}

/** An import names its own records. When one has the ID of a trip that was made here, it would hide that trip. */
export function refuseAppTrips(db: Database, ids: string[]): void {
	const clash = db
		.query(
			`select 1 from trip_plans where trip_id in (select value from json_each(?))
			and trip_id not in (select id from trips) limit 1`
		)
		.get(JSON.stringify(ids));
	if (clash) throw new RequestError(409, 'The bundle has a trip with the ID of a trip that was made in the app.');
}

function readPacking(db: Database, id: string): Packed[] {
	return db
		.query<Omit<Packed, 'packed'> & { packed: number }, [string]>(
			'select id, item_id, name, count, packed from trip_packing where trip_id = ? order by position, id'
		)
		.all(id)
		.map((row) => ({ ...row, packed: row.packed === 1 }));
}

/**
 * Packing has no revision. A change sets one field of one line, so a tick from the phone and one from the Mac
 * both stay, and sending the same change twice does nothing.
 */
export function changePacking(db: Database, id: string, change: PackingChange): Pick<TripView, 'packing' | 'gear'> {
	return db
		.transaction(() => {
			needUnlocked(db, id);
			const { plan } = current(db, id);
			if (change.type === 'outfit') {
				const preview = outfitPreview(db, plan);
				const allowed = new Set(preview.sets.flatMap((s) => s.pieces.filter((p) => p.available).map((p) => p.id)));
				if (preview.revision !== change.revision || change.entries.some((e) =>
					!e.item_id || !allowed.has(e.item_id) || e.count !== 1 || e.packed || e.name))
					throw new RequestError(409, 'The outfit preview changed. Reload the trip to review it.');
			}
			if (change.type === 'add' || change.type === 'outfit') {
				const add = db.query(
					`insert into trip_packing (trip_id, id, position, item_id, name, count, packed)
					values (?, ?, (select coalesce(max(position), 0) + 1 from trip_packing where trip_id = ?), ?, ?, ?, ?)
					on conflict do nothing`
				);
				for (const entry of change.entries) {
					if ((entry.item_id === null) !== !!entry.name.trim())
						throw new RequestError(422, 'A line needs either an item or a text.');
					if (entry.item_id !== null && !itemExists(db, entry.item_id))
						throw new RequestError(422, 'A line points to an item that is not stored.');
					const result = add.run(id, entry.id, id, entry.item_id, entry.name, entry.count, Number(entry.packed));
					if (change.type === 'outfit' && !result.changes)
						throw new RequestError(409, 'The packing list changed. Review the missing pieces again.');
				}
			} else if (change.type === 'undo-outfit') {
				const undo = db.query(`delete from trip_packing where trip_id = ? and id = ? and item_id = ?
					and name = '' and packed = 0 and count = 1`);
				for (const entry of change.entries)
					if (!undo.run(id, entry.id, entry.item_id).changes)
						throw new RequestError(409, 'A piece changed. Nothing was removed. Review the packing list.');
			} else if (change.type === 'set') {
				const { changes } = db
					.query(
						`update trip_packing set packed = coalesce(?, packed), count = coalesce(?, count)
						where trip_id = ? and id = ?`
					)
					.run(change.packed === undefined ? null : Number(change.packed), change.count ?? null, id, change.id);
				if (!changes) throw new RequestError(404, 'This line is not in the list any more.');
			} else {
				const remove = db.query('delete from trip_packing where trip_id = ? and id = ?');
				for (const line of change.ids) remove.run(id, line);
			}
			const packing = readPacking(db, id);
			notifyChange('trips', id);
			return { packing, gear: gearFor(db, packing.flatMap((p) => p.item_id ?? [])) };
		})
		.immediate();
}

/** After a rollback, a trip of a newer release must not take Home or the offline copy down. */
const readable = (all: TripSummary[]) => all.filter((trip) => !trip.newer);

/** What the phone keeps for the time without a network: the trip that runs, else the next one. */
export function offlineCopy(db: Database, now: number): OfflineCopy {
	const pick = pickCurrent(readable(listTrips(db)), now);
	return { schema: 1, saved_at: now, trip: pick ? readTrip(db, pick.id) : null };
}

/** What Home says about the trip that runs. The next one has no `today`. */
export function currentTrip(db: Database, now: number, all = listTrips(db)) {
	const trip = pickCurrent(readable(all), now);
	if (!trip) return null;
	const today = localTime(now, trip.timezone).date;
	return { trip, today: trip.start! <= today ? todayOf(readTrip(db, trip.id), today, now) : null };
}
function todayOf({ plan, places, packing }: TripView, today: string, now: number) {
	const index = plan.days.findIndex((day) => day.date === today);
	const day = plan.days[index];
	const next = nextItem(plan, now);
	const stay = day && stayOf(plan, index);
	return {
		next: next && {
			name: nameOf(next.item, places),
			/** Null when it is today. */
			date: next.day.date === today ? null : next.day.date,
			...nextDetails(next, plan, places),
			start: next.start,
			running: next.running
		},
		stay: stay ? { name: nameOf(stay.item, places), text: nightText(stay) } : null,
		/** The plan has stays, but none for the coming night. */
		bare: !!day && nightsWithoutStay(plan).includes(day),
		conflicts: day ? conflictsOf(plan, day).map((item) => nameOf(item, places)) : [],
		/** The items of today that have a time, for the timeline of Home. */
		stops: (day?.items ?? []).flatMap((item) => {
			const span = item.kind === 'stay' ? null : spanOf(plan, day!, item);
			return span ? [{ name: nameOf(item, places), ...span }] : [];
		}),
		/** Null when the owner has hidden the packing list. */
		packing: partsOf(plan.custom).some((part) => part.id === 'packing' && !part.hidden)
			? { packed: packing.filter((line) => line.packed).length, total: packing.length }
			: null
	};
}
