/** Reads the imported records. This area only reads them: a plan points to a place by its ID. */
import type { Database } from 'bun:sqlite';
import { fillDays } from '#lib/trips/apply.js';
import { blankCustom, fits, type Custom } from '#lib/trips/custom.js';
import { blankItem, blankPlan, type Day, type Original, type Place, type Plan } from '#lib/trips/model.js';
import { addDays, isDate } from '#lib/trips/time.js';

type Fields = Record<string, unknown>;
type RecordRow = { id: string; source: string; name: string; fields: string; text: string; links: string; extra: string; imported_at: string };
type DayRow = Omit<RecordRow, 'id' | 'name' | 'imported_at'> & { position: number; day: number; date: string | null; title: string | null };

const ZONE = 'Europe/Berlin';
const COLUMNS = 'id, source, name, fields, text, links, extra, imported_at';

const word = (value: unknown) => (typeof value === 'string' ? value.trim() : '');
/** Obsidian also writes a date with a time. */
const dateOf = (value: unknown) => {
	const date = word(value).slice(0, 10);
	return isDate(date) ? date : null;
};
/** A property with one value can be a text or a list. */
const words = (value: unknown) => (Array.isArray(value) ? value : [value]).map((v) => word(v).toLowerCase()).filter(Boolean);

export function tripRecord(db: Database, id: string): RecordRow | null {
	return db.query<RecordRow, [string]>(`select ${COLUMNS} from trips where id = ?`).get(id);
}

export type Head = { id: string; title: string; status: string; start: string | null; end: string | null; timezone: string; days: number };
const headOf = (row: { id: string; name: string; fields: string }) => {
	const fields = JSON.parse(row.fields) as Fields;
	return {
		id: row.id,
		title: word(fields.title) || row.name,
		status: word(fields.status),
		start: dateOf(fields.date_start),
		end: dateOf(fields.date_end),
		timezone: ZONE
	};
};
export function tripHeads(db: Database): Head[] {
	return db
		.query<{ id: string; name: string; fields: string; days: number }, []>(
			`select id, name, fields, (select count(*) from trip_days where trip_id = id) as days from trips`
		)
		.all()
		.map((row) => {
			const head = headOf(row);
			return { ...head, days: head.start && head.end ? fillDays([], head.start, head.end).length : row.days };
		});
}

const dayRows = (db: Database, id: string) =>
	db
		.query<DayRow, [string]>(
			'select position, day, date, title, text, source, fields, links, extra from trip_days where trip_id = ? order by position'
		)
		.all(id);

/** Fields of the note that the plan has a place for. */
const KNOWN = ['title', 'status', 'date_start', 'date_end', 'trip_types'];
/** The other fields become own fields of the trip, so the owner can change them. The same note gives the same IDs. */
function ownFieldsOf(row: RecordRow): Custom {
	const custom = blankCustom();
	const all = { ...(JSON.parse(row.extra) as Fields), ...(JSON.parse(row.fields) as Fields) };
	for (const [name, raw] of Object.entries(all)) {
		if (KNOWN.includes(name) || raw === null) continue;
		const value = typeof raw === 'boolean' || typeof raw === 'number' ? raw : shown(raw);
		if (value === '') continue;
		const type = (['checkbox', 'number', 'date', 'link'] as const).find((type) => fits({ type }, value)) ?? 'text';
		const id = `vault-${custom.fields.length + 1}`;
		custom.fields.push({ id, name: name.slice(0, 100), type, choices: [], on: 'trip', removed: false });
		custom.values[id] = value;
	}
	return custom;
}

/** The plan that the notes describe. The same notes give the same IDs, because the first change names them. */
export function planOf(db: Database, row: RecordRow, editable: boolean): Plan {
	const head = headOf(row);
	const inOrder = !!head.start && !!head.end && head.start <= head.end;
	const stops = db
		.query<{ day: number; position: number; place_id: string }, [string]>(
			'select day_position as day, position, place_id from trip_stops where trip_id = ? order by day_position, position'
		)
		.all(row.id);
	const currency = { currency: 'EUR' };
	const days = dayRows(db, row.id).map((d): Day => ({
		id: `note-${d.position}`,
		date: dateOf(d.date) ?? (head.start ? addDays(head.start, d.day - 1) : null),
		title: d.title ?? '',
		notes: d.text,
		origin: d.position,
		items: stops
			.filter((s) => s.day === d.position)
			.map((s) => blankItem(`stop-${s.day}-${s.position}`, currency, { place_id: s.place_id }))
	}));
	return blankPlan({
		title: head.title,
		status: head.status,
		// One date alone, or the end before the start, stays visible in the original fields.
		start: inOrder ? head.start : null,
		end: inOrder ? head.end : null,
		timezone: ZONE,
		currency: 'EUR',
		types: words((JSON.parse(row.fields) as Fields).trip_types),
		notes: row.text,
		days: inOrder ? fillDays(days, head.start, head.end) : days,
		custom: editable ? ownFieldsOf(row) : blankCustom()
	});
}

const shown = (value: unknown) =>
	typeof value === 'string' ? value : Array.isArray(value) && value.every((v) => typeof v === 'string') ? value.join(', ') : JSON.stringify(value);
const fieldList = (...parts: Fields[]) =>
	parts.flatMap((fields) => Object.entries(fields).map(([name, value]) => ({ name, value: shown(value) })));
/** A link that the export could not resolve. The others are in the text or in a field already. */
const openLinks = (links: string) =>
	(JSON.parse(links) as Fields[])
		.filter((link) => link.problem)
		.map((link) => ({ name: 'Link without a target', value: `${link.text} (${link.problem})` }));

export function originalOf(db: Database, row: RecordRow): Original {
	const part = (title: string, r: Omit<RecordRow, 'id' | 'name' | 'imported_at'>, more: Fields = {}) => ({
		title,
		text: r.text,
		fields: [...fieldList({ Note: r.source, ...more }, JSON.parse(r.fields), JSON.parse(r.extra)), ...openLinks(r.links)]
	});
	return {
		source: row.source,
		imported: row.imported_at,
		parts: [
			part(row.name, row),
			...dayRows(db, row.id).map((d) => part(d.title ? `Day ${d.day}: ${d.title}` : `Day ${d.day}`, d, { Date: d.date ?? 'None' }))
		]
	};
}

type PlaceRow = { id: string; name: string; fields: string };
export function placeOf(row: PlaceRow): Place {
	const fields = JSON.parse(row.fields) as Fields;
	const raw = Array.isArray(fields.coordinates) ? fields.coordinates.join(' ') : word(fields.coordinates);
	const [lat, lon, more] = (raw.match(/-?\d+(?:\.\d+)?/g) ?? []).map(Number);
	const isPoint = lat !== undefined && lon !== undefined && more === undefined && Math.abs(lat) <= 90 && Math.abs(lon) <= 180;
	return { id: row.id, name: row.name, kind: word(fields.kind), lat: isPoint ? lat : null, lon: isPoint ? lon : null };
}

/** Scheduled places and those linked to the trip by an import or a place edit. */
export function placesOf(db: Database, tripId: string, plan: Plan): { places: Record<string, Place>; loose: string[] } {
	const used = new Set(plan.days.flatMap((d) => d.items.map((i) => i.place_id)).filter((id) => id !== null));
	const rows = db
		.query<PlaceRow & { linked: number }, [string, string]>(
			`select id, name, fields, exists (
				select 1 from json_each(links) where value ->> 'in' = 'trips' and value ->> 'id' = ?
			) as linked from places where linked or id in (select value from json_each(?)) order by name`
		)
		.all(tripId, JSON.stringify([...used]));
	return {
		places: Object.fromEntries(rows.map((row) => [row.id, placeOf(row)])),
		loose: rows.filter((r) => r.linked && !used.has(r.id)).map((r) => r.id)
	};
}

export function readPlace(db: Database, id: string): Place | null {
	const row = db.query<PlaceRow, [string]>('select id, name, fields from places where id = ?').get(id);
	return row && placeOf(row);
}

export function placeExists(db: Database, id: string): boolean {
	return db.query('select 1 from places where id = ?').get(id) !== null;
}

const plain = (text: string) => text.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase();
export function searchPlaces(db: Database, search: string, limit = 8): Place[] {
	const parts = plain(search).split(/\s+/).filter(Boolean);
	if (!parts.length) return [];
	return db
		.query<PlaceRow, []>('select id, name, fields from places order by name')
		.all()
		.map((row) => ({ row, key: plain(row.name) }))
		.filter(({ key }) => parts.every((p) => key.includes(p)))
		.sort((a, b) => Number(b.key.startsWith(parts[0]!)) - Number(a.key.startsWith(parts[0]!)))
		.slice(0, limit)
		.map(({ row }) => placeOf(row));
}
