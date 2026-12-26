/** Reads the item records for the packing list of a trip. It never changes them. */
import type { Database } from 'bun:sqlite';
import type { Gear } from '#lib/trips/model.js';
import { packingItems } from '../gear/items.js';

const number = (value: unknown) => (value !== null && value !== '' && Number.isFinite(Number(value)) ? Number(value) : null);

/** The items to choose from, with how many of each there are. */
export function gearChoices(db: Database): Gear[] {
	const owned = new Map(
		db
			.query<{ id: string; quantity: unknown }, []>("select id, fields ->> 'quantity' as quantity from items")
			.all()
			.map((row) => [row.id, Math.min(99, Math.max(1, Math.floor(number(row.quantity) ?? 1)))])
	);
	return packingItems(db).map((item) => ({ ...item, quantity: owned.get(item.id) ?? 1 }));
}

/**
 * The items of a list. One that is sold or no longer packable keeps its name. An ID without an item is not in
 * the answer, and the page calls it missing.
 */
export function gearFor(db: Database, ids: string[]): Record<string, Gear> {
	if (!ids.length) return {};
	const choices = new Map(gearChoices(db).map((item) => [item.id, item]));
	const names = db
		.query<{ id: string; name: string }, [string]>('select id, name from items where id in (select value from json_each(?))')
		.all(JSON.stringify(ids));
	return Object.fromEntries(
		names.map(({ id, name }) => [id, choices.get(id) ?? { id, name, category: '', bag: '', weight: null, tripTypes: [], quantity: 1 }])
	);
}

export function itemExists(db: Database, id: string): boolean {
	return db.query('select 1 from items where id = ?').get(id) !== null;
}
