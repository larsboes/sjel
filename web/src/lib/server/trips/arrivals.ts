/** When a journey arrived. The iPhone sends it, at the end of the trip or later when it has a connection again. */
import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';
import type { Arrival } from '#lib/trips/model.js';
import type { NewArrival } from './shapes.js';

type ArrivalRow = { item_id: string; arrived_at: string; planned_at: string; details: string };

/** Each arrival stays, and the same one again changes nothing. It needs no trip here, because a deleted trip can come back. */
export function takeArrivals(db: Database, arrivals: NewArrival[]): { saved: number } {
	const insert = db.query(`insert into trip_arrivals (trip_id, item_id, arrived_at, planned_at, details, removed) values (?, ?, ?, ?, ?, 0) on conflict do nothing`);
	const moment = (text: string) => new Date(text).toISOString();
	return db.transaction(() => ({
		saved: arrivals.reduce((n, { trip_id, item_id, arrived_at, planned_at, ...details }) => n + insert.run(trip_id, item_id, moment(arrived_at), moment(planned_at), JSON.stringify(details)).changes, 0)
	})).immediate();
}

/** Hides an arrival that was wrong, or shows it again. The row stays, so the phone cannot bring it back. */
export function hideArrival(db: Database, { trip_id, item_id, arrived_at, removed }: { trip_id: string; item_id: string; arrived_at: string; removed: boolean }): void {
	const { changes } = db.query('update trip_arrivals set removed = ? where trip_id = ? and item_id = ? and arrived_at = ?').run(Number(removed), trip_id, item_id, arrived_at);
	if (!changes) throw new RequestError(404, 'There is no such arrival.');
}

/** The last arrival of each item. */
export function arrivalsOf(db: Database, trip: string): Record<string, Arrival> {
	const rows = db.query<ArrivalRow, [string]>('select item_id, arrived_at, planned_at, details from trip_arrivals where trip_id = ? and removed = 0 order by arrived_at').all(trip);
	return Object.fromEntries(rows.map(({ item_id, arrived_at, planned_at }) => [item_id, { arrived_at, delay_minutes: Math.round((Date.parse(arrived_at) - Date.parse(planned_at)) / 60_000) }]));
}
