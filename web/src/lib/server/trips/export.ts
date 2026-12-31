/**
 * All trips in open formats, for `GET /api/trips/export`. It copies whole rows and whole plans and lists none of their fields, so it also
 * holds what a newer release added. `rebuildTrips` makes the same tables from it again.
 */
import type { Database } from 'bun:sqlite';
import type { Owner } from '../records/owner.js';
import { ownerReport } from './owner.js';

type Row = Record<string, unknown>;
type RecordPart = Row & { days: (Row & { stops: string[] })[] };
export type ExportedTrip = {
	id: string;
	deleted_at: string | null;
	/** The note from the vault as it was imported, or null for a trip that was made in the app. */
	record: RecordPart | null;
	/** Every state of the plan, the oldest first. None means that the plan still is what the note says. */
	revisions: (Row & { revision: number; plan: Row; saved_at: string })[];
	packing: Row[];
	/** An export from before has none. */
	arrivals?: Row[];
};
export type ExportedPlace = { id: string; name: string; kind: unknown; coordinates: unknown; trips: string[] };
export type TripsExport = {
	schema_version: 1;
	exported: string;
	owner: Owner;
	trips: ExportedTrip[];
	/** Only what a plan or a note of a trip uses. Use the database backup for the full record. */
	places: ExportedPlace[];
	items: { id: string; name: string }[];
};

/** These columns hold JSON as text. */
const JSON_COLUMNS = ['fields', 'links', 'extra', 'plan', 'details'];
const convert = (row: Row, change: (value: unknown) => unknown): Row =>
	Object.fromEntries(Object.entries(row).map(([name, value]) => [name, JSON_COLUMNS.includes(name) ? change(value) : value]));
const open = (row: Row) => convert(row, (value) => JSON.parse(value as string));

/** Every text of a plan or a link that can be an ID. A place counts as used wherever the plan names it. */
const USED = `with used (id) as (
	select place_id from trip_stops
	union select item_id from trip_packing
	union select t.atom from trip_plans, json_tree(trip_plans.plan) as t where t.type = 'text'
	union select t.atom from trips, json_tree(trips.links) as t where t.type = 'text'
	union select t.atom from trip_days, json_tree(trip_days.links) as t where t.type = 'text'
)`;

export function exportTrips(db: Database): TripsExport {
	const rows = <T = Row>(sql: string, ...values: string[]) => db.query<T, string[]>(sql).all(...values);
	const of = (table: string, id: string, order: string) =>
		rows(`select * from ${table} where trip_id = ? order by ${order}`, id).map(({ trip_id: _, ...row }) => open(row));
	const ids = rows<{ id: string }>('select id from trips union select trip_id from trip_plans order by 1');
	const trips = ids.map(({ id }): ExportedTrip => {
		const [record] = rows('select * from trips where id = ?', id);
		const stops = of('trip_stops', id, 'day_position, position');
		const days = of('trip_days', id, 'position').map((day) => ({
			...day,
			stops: stops.filter((s) => s.day_position === day.position).map((s) => s.place_id as string)
		}));
		return {
			id,
			deleted_at: rows<{ deleted_at: string }>('select deleted_at from trip_deleted where trip_id = ?', id)[0]?.deleted_at ?? null,
			record: record ? { ...open(record), days } : null,
			revisions: of('trip_plans', id, 'revision') as ExportedTrip['revisions'],
			packing: of('trip_packing', id, 'position, id'),
			arrivals: of('trip_arrivals', id, 'item_id, arrived_at')
		};
	});
	const places = rows<{ id: string; name: string; fields: string; trips: string }>(
		`${USED}, named as (
			select places.id, json_group_array(distinct l.value ->> 'id') as trips from places, json_each(places.links) as l
			where l.value ->> 'in' = 'trips' and l.value ->> 'id' in (select id from trips union select trip_id from trip_plans) group by places.id
		)
		select places.id, name, fields, coalesce(named.trips, '[]') as trips from places left join named on named.id = places.id
		where places.id in (select id from used) or named.id is not null order by places.id`
	).map(({ id, name, fields, trips }): ExportedPlace => {
		const { kind = null, coordinates = null } = JSON.parse(fields) as Row;
		return { id, name, kind, coordinates, trips: JSON.parse(trips) as string[] };
	});
	const items = rows<{ id: string; name: string }>(`${USED} select id, name from items where id in (select id from used) order by id`);
	return { schema_version: 1, exported: new Date().toISOString(), owner: ownerReport(db).owner, trips, places, items };
}

export function exportTotals({ trips, places, items }: TripsExport) {
	const sum = (count: (trip: ExportedTrip) => number) => trips.reduce((n, trip) => n + count(trip), 0);
	return {
		trips: trips.length,
		deleted: sum((t) => Number(t.deleted_at !== null)),
		from_vault: sum((t) => Number(t.record !== null)),
		note_days: sum((t) => t.record?.days.length ?? 0),
		stops: sum((t) => t.record?.days.reduce((n, d) => n + d.stops.length, 0) ?? 0),
		revisions: sum((t) => t.revisions.length),
		packing: sum((t) => t.packing.length),
		places: places.length,
		items: items.length
	};
}

/**
 * Fills a database that has the tables but no trips. A place and an item come back with only what the export has.
 * Restore the database backup instead to recover all the fields of shared records.
 */
export function rebuildTrips(db: Database, all: TripsExport): void {
	if (all.schema_version !== 1) throw new Error('This export has another schema_version.');
	const columns = new Map<string, string[]>();
	const insert = (table: string, row: Row) => {
		if (!columns.has(table)) columns.set(table, db.query<{ name: string }, [string]>('select name from pragma_table_info(?)').all(table).map((c) => c.name));
		const names = Object.keys(row);
		if (names.some((name) => !columns.get(table)!.includes(name))) throw new Error(`The export has a column that ${table} does not have.`);
		const values = Object.values(convert(row, (value) => JSON.stringify(value))) as (string | number | null)[];
		db.query(`insert into ${table} (${names.join(', ')}) values (${names.map(() => '?').join(', ')})`).run(...values);
	};
	db.transaction(() => {
		if (db.query('select 1 from trips union select 1 from trip_plans').get()) throw new Error('This database has trips already.');
		const stub = { text: '', extra: {}, hash: 'from an export', imported_at: all.exported };
		for (const { id, name, kind, coordinates, trips } of all.places) {
			const links = trips.map((trip) => ({ in: 'trips', text: trip, id: trip }));
			insert('places', { ...stub, id, name, source: `Export/Places/${id}`, fields: { kind, coordinates }, links });
		}
		for (const { id, name } of all.items) insert('items', { ...stub, id, name, source: `Export/Items/${id}`, fields: {}, links: [] });
		for (const { id: trip_id, record, revisions, packing, arrivals = [], deleted_at } of all.trips) {
			if (record) {
				const { days, ...row } = record;
				insert('trips', row);
				for (const { stops, ...day } of days) {
					insert('trip_days', { trip_id, ...day });
					for (const [position, place_id] of stops.entries()) insert('trip_stops', { trip_id, day_position: day.position, position, place_id });
				}
			}
			for (const row of revisions) insert('trip_plans', { trip_id, ...row });
			for (const row of packing) insert('trip_packing', { trip_id, ...row });
			for (const row of arrivals) insert('trip_arrivals', { trip_id, ...row });
			if (deleted_at !== null) insert('trip_deleted', { trip_id, deleted_at });
		}
		db.query("update record_owners set owner = ? where kind = 'trips'").run(all.owner);
	}).immediate();
}
