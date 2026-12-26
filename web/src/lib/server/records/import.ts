import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';
import {
	anything,
	exactly,
	filled,
	integer,
	list,
	nullable,
	object,
	optional,
	record,
	ShapeError,
	text,
	type Of,
	type Shape
} from '../shape.js';

/** A wikilink to another record. It has the `id` of that record, or the `problem` that left it without one. */
const link: Shape<unknown> = (value, path) => {
	const known = object({
		in: filled,
		text: filled,
		id: optional(nullable(filled), null),
		problem: optional(nullable(filled), null)
	})(value, path);
	if ((known.id === null) === (known.problem === null))
		throw new ShapeError(`${path} needs either an id or a problem.`);
	return value;
};
const common = {
	id: filled,
	source: filled,
	name: filled,
	fields: record(anything),
	text,
	links: list(link)
};
const day = {
	day: integer,
	date: nullable(text),
	title: nullable(text),
	text,
	stops: list(filled),
	source: filled,
	fields: record(anything),
	links: list(link)
};

/** An object whose unlisted fields stay together in `extra`. `whole` is the object as it was sent. */
const keeping =
	<S extends Record<string, Shape<unknown>>>(fields: S) =>
	(value: unknown, path: string) => {
		const known = object(fields)(value, path);
		const whole = value as Record<string, unknown>;
		const extra = Object.fromEntries(
			Object.entries(whole).filter(([key]) => !Object.hasOwn(fields, key))
		);
		return { ...known, extra, whole };
	};
const plain = keeping(common);
const trip = keeping({ ...common, days: list(keeping(day)) });

/** The bundle from `records-export/`. The contract is in docs/Workstreams/Homelab web.md. */
const parts = {
	schema_version: exactly(1),
	generated: text,
	items: list(plain),
	places: list(plain),
	people: list(plain),
	trips: list(trip)
};
const bundleShape = object(parts);
export type Bundle = Of<typeof bundleShape>;

/** In this order a trip finds its places. */
const KINDS = ['items', 'places', 'people', 'trips'] as const;
type Kind = (typeof KINDS)[number];

/**
 * `missing` counts the stored records that the bundle no longer has. An import never deletes one.
 * `refused` counts the records of a kind that the app has taken over. The import leaves that kind alone.
 */
export type Counts = {
	added: number;
	changed: number;
	unchanged: number;
	missing: number;
	refused: number;
};

/**
 * Stops the import when `wrong` finds a row. The text gives the first position and the number of the others.
 * It never gives a `source` or a name, because they can name a person.
 */
function refuse<T>(
	status: number,
	kind: Kind,
	rows: T[],
	wrong: (row: T) => boolean,
	problem: string
): void {
	const first = rows.findIndex(wrong);
	if (first < 0) return;
	const more = rows.filter(wrong).length - 1;
	throw new RequestError(
		status,
		`${kind}[${first}] ${problem}.${more ? ` So do ${more} more in ${kind}.` : ''} Nothing was imported.`
	);
}

export function parseBundle(value: unknown): Bundle {
	let bundle: Bundle;
	try {
		bundle = bundleShape(value, '');
	} catch (error) {
		if (error instanceof ShapeError) throw new RequestError(422, error.message);
		throw error;
	}
	// Leaving out a part that the app does not know would lose records without a word.
	if (Object.keys(value as object).some((name) => !Object.hasOwn(parts, name)))
		throw new RequestError(422, 'The bundle has a part that the app does not know.');
	for (const key of ['id', 'source'] as const) {
		const seen = new Set<string>();
		for (const kind of KINDS) {
			const repeats = new Set<object>();
			for (const row of bundle[kind]) {
				if (seen.has(row[key])) repeats.add(row);
				seen.add(row[key]);
			}
			const rows: object[] = bundle[kind];
			refuse(422, kind, rows, (r) => repeats.has(r), `repeats the ${key} of an earlier record`);
		}
	}
	return bundle;
}

/** The same text for the same record, in whatever order the exporter wrote the fields. */
function canonical(value: unknown): string {
	return JSON.stringify(value, (_, v) =>
		v && typeof v === 'object' && !Array.isArray(v)
			? Object.fromEntries(Object.entries(v).sort(([a], [b]) => (a < b ? -1 : 1)))
			: v
	);
}

/** The revision of a record: its content, not its time. */
export const hashOf = (value: unknown) =>
	new Bun.CryptoHasher('sha256').update(canonical(value)).digest('hex');

/** The kinds that still belong to the vault. A migration gives a kind to the app, with the page that edits it. */
function vaultKinds(db: Database): Kind[] {
	const rows = db
		.query<{ kind: Kind }, []>("select kind from record_owners where owner = 'vault'")
		.all();
	return KINDS.filter((kind) => rows.some((r) => r.kind === kind));
}

type Stored = { kind: Kind; id: string; source: string; hash: string };

/** Another ID for a known note would store the record twice, and so would a known ID in another kind. */
function checkIdentity(kind: Kind, rows: { id: string; source: string }[], stored: Stored[]): void {
	const kindOf = new Map(stored.map((s) => [s.id, s.kind]));
	const idsAt = Map.groupBy(stored, (s) => s.source);
	refuse(
		409,
		kind,
		rows,
		(r) => (kindOf.get(r.id) ?? kind) !== kind,
		'has an id that is stored in another kind'
	);
	refuse(
		409,
		kind,
		rows,
		(r) => idsAt.get(r.source)?.some((s) => s.id !== r.id) ?? false,
		'has a source that is stored with another id'
	);
}

/** The places of the bundle count only when this import stores them. */
function checkStops(bundle: Bundle, imported: Kind[], stored: Stored[]): void {
	const places = new Set(stored.filter((s) => s.kind === 'places').map((s) => s.id));
	if (imported.includes('places')) for (const { id } of bundle.places) places.add(id);
	refuse(
		422,
		'trips',
		bundle.trips,
		(t) => t.days.some((d) => d.stops.some((id) => !places.has(id))),
		'has a stop at an unknown place'
	);
}

type Write = { kind: Kind; row: Bundle[Kind][number]; hash: string };

/** What an import of the bundle would do. It checks the bundle and changes nothing. */
export function planImport(db: Database, bundle: Bundle): { counts: Record<Kind, Counts>; writes: Write[] } {
	const counts = {} as Record<Kind, Counts>;
	const writes: Write[] = [];
	const all = KINDS.flatMap((kind) =>
		db
			.query<Omit<Stored, 'kind'>, []>(`select id, source, hash from ${kind}`)
			.all()
			.map((r): Stored => ({ kind, ...r }))
	);
	const imported = vaultKinds(db);
	for (const kind of imported) checkIdentity(kind, bundle[kind], all);
	if (imported.includes('trips')) checkStops(bundle, imported, all);
	for (const kind of KINDS) {
		const count = { added: 0, changed: 0, unchanged: 0, missing: 0, refused: 0 };
		counts[kind] = count;
		if (!imported.includes(kind)) {
			count.refused = bundle[kind].length;
			continue;
		}
		const stored = new Map(all.filter((s) => s.kind === kind).map((s) => [s.id, s.hash]));
		count.missing = stored.size;
		for (const row of bundle[kind]) {
			const hash = hashOf(row.whole);
			const old = stored.get(row.id);
			if (old !== undefined) count.missing--;
			if (old === hash) {
				count.unchanged++;
				continue;
			}
			count[old === undefined ? 'added' : 'changed']++;
			writes.push({ kind, row, hash });
		}
	}
	return { counts, writes };
}

/**
 * Stores the whole bundle or nothing. A record with the same content is not touched, so a second import of the
 * same bundle changes nothing. `beforeWrite` runs once when the import adds or replaces a record.
 */
export function importBundle(db: Database, bundle: Bundle, beforeWrite: () => void): Record<Kind, Counts> {
	const now = new Date().toISOString();
	const { counts, writes } = planImport(db, bundle);
	if (writes.length) beforeWrite();

	const addDay = db.query('insert into trip_days values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)');
	const addStop = db.query('insert into trip_stops values (?, ?, ?, ?)');
	db.transaction(() => {
		for (const { kind, row, hash } of writes) {
			db.query(
				`insert into ${kind} (id, source, name, fields, text, links, extra, hash, imported_at)
				values (?, ?, ?, ?, ?, ?, ?, ?, ?)
				on conflict (id) do update set source = excluded.source, name = excluded.name,
					fields = excluded.fields, text = excluded.text, links = excluded.links,
					extra = excluded.extra, hash = excluded.hash, imported_at = excluded.imported_at`
			).run(
				row.id,
				row.source,
				row.name,
				JSON.stringify(row.fields),
				row.text,
				JSON.stringify(row.links),
				JSON.stringify(row.extra),
				hash,
				now
			);
			if (!('days' in row)) continue;
			db.query('delete from trip_days where trip_id = ?').run(row.id);
			for (const [position, day] of row.days.entries()) {
				addDay.run(
					row.id,
					position,
					day.day,
					day.date,
					day.title,
					day.text,
					day.source,
					JSON.stringify(day.fields),
					JSON.stringify(day.links),
					JSON.stringify(day.extra)
				);
				for (const [index, place] of day.stops.entries())
					addStop.run(row.id, position, index, place);
			}
		}
	})();
	return counts;
}
