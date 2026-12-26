import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';

const NAME = 'google_maps_key';

/** Each signed-in device gets the browser key, so Google must limit it to the address of the app. */
export type MapSettings = { browserKey: string; mapId: string };

/** `DEMO_MAP_ID` is the map ID of Google for tries. Pins need some map ID. */
export function mapSettings(db: Database): MapSettings | null {
	const row = db.query<{ value: string }, [string]>('select value from settings where name = ?').get(NAME);
	return row && { browserKey: row.value, mapId: process.env.SJEL_GOOGLE_MAP_ID?.trim() || 'DEMO_MAP_ID' };
}

/** When the key was saved. The settings page never gets the key itself. */
export function mapKeySaved(db: Database): string | null {
	return db.query<{ saved_at: string }, [string]>('select saved_at from settings where name = ?').get(NAME)?.saved_at ?? null;
}

/** Saves or replaces the key. `null` removes it. An error never repeats what was sent. */
export function saveMapKey(db: Database, body: unknown, now = new Date()): { saved: string | null } {
	const value = body !== null && typeof body === 'object' && 'value' in body ? body.value : undefined;
	if (value === null) {
		db.query('delete from settings where name = ?').run(NAME);
		return { saved: null };
	}
	const text = typeof value === 'string' ? value.trim() : '';
	if (!/^[\w-]{30,100}$/.test(text)) throw new RequestError(422, 'This does not look like a Google key. Copy the whole key and try again.');
	const saved = now.toISOString();
	db.query('insert into settings values (?, ?, ?) on conflict (name) do update set value = excluded.value, saved_at = excluded.saved_at').run(NAME, text, saved);
	return { saved };
}
