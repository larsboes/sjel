import { Database } from 'bun:sqlite';
import { beforeEach, expect, test } from 'bun:test';
import { existsSync } from 'node:fs';
import { join } from 'node:path';
import { bundle } from '../../../../test/fixtures.js';
import { RequestError } from '../body.js';
import { migrate, openDatabase } from '../database.js';
import { importBundle, parseBundle } from './import.js';
import { records } from './migrations.js';

let db: Database;
let backups: number;
beforeEach(() => {
	db = openDatabase(':memory:');
	migrate(db, [records]);
	backups = 0;
});

const run = (value: unknown) => importBundle(db, parseBundle(value), () => backups++);
const TABLES = ['items', 'places', 'people', 'trips', 'trip_days', 'trip_stops'];
const dump = () => TABLES.map((t) => db.query(`select * from ${t}`).all());

test('an import stores every record and counts it', () => {
	const none = { changed: 0, unchanged: 0, missing: 0, refused: 0 };
	expect(run(bundle())).toEqual({
		items: { added: 2, ...none },
		places: { added: 2, ...none },
		people: { added: 1, ...none },
		trips: { added: 1, ...none }
	});
	const item = db.query<{ fields: string }, []>('select * from items').get();
	expect(item).toMatchObject({ id: 'item-1', source: 'Notes/item-1.md', text: 'Text of item-1' });
	expect(JSON.parse(item!.fields)).toEqual(bundle().items[0]!.fields);
	expect(
		db.query('select day_position, place_id from trip_stops order by day_position, position').all()
	).toEqual([
		{ day_position: 0, place_id: 'place-2' },
		{ day_position: 0, place_id: 'place-1' },
		{ day_position: 1, place_id: 'place-2' }
	]);
});

test('the links and the note of a day are stored', () => {
	run(bundle());
	expect(db.query('select links, extra from people').get()).toEqual({
		links: JSON.stringify(bundle().people[0]!.links),
		extra: '{}'
	});
	expect(db.query('select title, source, fields, links from trip_days').all()).toEqual([
		{
			title: 'Arrival',
			source: 'Notes/Day 1.md',
			fields: '{"day":1}',
			links: '[{"in":"text","text":"[[Old name]]","problem":"unresolved"}]'
		},
		{ title: null, source: 'Notes/Day 2.md', fields: '{"day":2}', links: '[]' }
	]);
});

test('a field that the app does not know is kept and counts as a change', () => {
	run(bundle());
	const next = bundle();
	next.people[0] = { ...next.people[0]!, colour: 'blue' } as (typeof next.people)[0];
	expect(run(next).people.changed).toBe(1);
	expect(db.query('select extra from people').get()).toEqual({ extra: '{"colour":"blue"}' });
});

/** Runs a bundle that must fail. Nothing may change, and no text may give a source. */
function refused(value: unknown, status: number, message: string) {
	const before = dump();
	const made = backups;
	let error: unknown;
	try {
		run(value);
	} catch (caught) {
		error = caught;
	}
	expect(error).toBeInstanceOf(RequestError);
	expect(error).toMatchObject({ status, message });
	expect((error as Error).message).not.toContain('Notes/');
	expect(dump()).toEqual(before);
	expect(backups).toBe(made);
}

test('a known note with a new id stops the whole import', () => {
	run(bundle());
	const next = bundle();
	next.items[0]!.text = 'Changed';
	next.people[0]!.id = 'person-9';
	const problem = 'has a source that is stored with another id.';
	refused(next, 409, `people[0] ${problem} Nothing was imported.`);
	next.items[0]!.id = 'item-8';
	next.items[1]!.id = 'item-9';
	refused(next, 409, `items[0] ${problem} So do 1 more in items. Nothing was imported.`);
});

test('a renamed note keeps its record, and an id cannot move to another kind', () => {
	run(bundle());
	const renamed = bundle();
	renamed.items[0]!.source = 'Notes/New name.md';
	expect(run(renamed).items).toMatchObject({ added: 0, changed: 1, missing: 0 });
	const taken = bundle();
	taken.items = [{ ...taken.items[1]!, source: 'Notes/New name.md' }];
	refused(
		taken,
		409,
		'items[0] has a source that is stored with another id. Nothing was imported.'
	);
	const moved = bundle();
	moved.places.push(moved.items.pop()!);
	refused(moved, 409, 'places[2] has an id that is stored in another kind. Nothing was imported.');
});

const appOwns = (kind: string) =>
	db.query("update record_owners set owner = 'app' where kind = ?").run(kind);

test('an import refuses a kind that belongs to the app and stores the others', () => {
	run(bundle());
	appOwns('items');
	const next = bundle();
	next.items[0]!.text = 'Old text from the vault';
	next.people[0]!.text = 'New';
	const counts = run(next);
	expect(counts.items).toEqual({ added: 0, changed: 0, unchanged: 0, missing: 0, refused: 2 });
	expect(counts.people.changed).toBe(1);
	expect(db.query("select text from items where id = 'item-1'").get()).toEqual({
		text: 'Text of item-1'
	});
});

test('when the app owns the places, a trip can stop only at a stored one', () => {
	run(bundle());
	appOwns('places');
	const next = bundle();
	next.trips[0]!.days[1]!.stops = ['place-1'];
	expect(run(next)).toMatchObject({ places: { refused: 2 }, trips: { changed: 1 } });
	expect(db.query('select place_id from trip_stops where day_position = 1').all()).toEqual([
		{ place_id: 'place-1' }
	]);
	next.places.push({ ...next.places[0]!, id: 'place-9', source: 'Notes/place-9.md' });
	next.trips[0]!.days[1]!.stops = ['place-9'];
	refused(next, 422, 'trips[0] has a stop at an unknown place. Nothing was imported.');
});

const sample = join(import.meta.dir, '../../../../../records-export/sample.json');
test.skipIf(!existsSync(sample))('the sample of records-export imports once', async () => {
	const shared = await Bun.file(sample).json();
	const first = Object.values(run(shared));
	expect(first.reduce((sum, c) => sum + c.added, 0)).toBe(
		['items', 'places', 'people', 'trips'].reduce((sum, kind) => sum + shared[kind].length, 0)
	);
	const before = dump();
	expect(Object.values(run(shared)).every((c) => c.added + c.changed + c.missing === 0)).toBe(true);
	expect(dump()).toEqual(before);
});

test('a second import changes nothing, also with the fields in another order', () => {
	run(bundle());
	const before = dump();
	const again = bundle();
	again.items[0]!.fields = Object.fromEntries(
		Object.entries(again.items[0]!.fields).reverse()
	) as (typeof again.items)[0]['fields'];
	const counts = run(again);
	expect(Object.values(counts).map((c) => [c.added, c.changed])).toEqual(Array(4).fill([0, 0]));
	expect(dump()).toEqual(before);
	expect(backups).toBe(1);
});

test('a changed record replaces the old one after a backup, and a missing one stays', () => {
	run(bundle());
	expect(backups).toBe(1);
	const next = bundle();
	next.trips[0]!.days.pop();
	next.items.pop();
	const counts = run(next);
	expect(counts.trips).toEqual({ added: 0, changed: 1, unchanged: 0, missing: 0, refused: 0 });
	expect(counts.items).toEqual({ added: 0, changed: 0, unchanged: 1, missing: 1, refused: 0 });
	expect(backups).toBe(2);
	expect(db.query('select count(*) as n from trip_days').get()).toEqual({ n: 1 });
	expect(db.query('select count(*) as n from trip_stops').get()).toEqual({ n: 2 });
	expect(db.query('select count(*) as n from items').get()).toEqual({ n: 2 });
});

test('one unknown place stops the whole import', () => {
	const bad = bundle();
	bad.trips[0]!.days[1]!.stops = ['nowhere'];
	refused(bad, 422, 'trips[0] has a stop at an unknown place. Nothing was imported.');
});

test('a stop can name a place from an earlier import', () => {
	run(bundle());
	expect(run({ ...bundle(), places: [] }).places.missing).toBe(2);
});

test('a wrong bundle names the field', () => {
	const cases: [unknown, string][] = [
		[{ ...bundle(), schema_version: 2 }, 'schema_version is not 1.'],
		[{ ...bundle(), people: undefined }, 'people is not a list.'],
		[{ ...bundle(), items: [{ ...bundle().items[0], id: '' }] }, 'items[0].id is not a filled text.'],
		[{ ...bundle(), items: [bundle().items[0], bundle().items[0]] }, 'items[1] repeats the id of an earlier record. Nothing was imported.'],
		[
			{ ...bundle(), items: [bundle().items[0], { ...bundle().items[0], id: 'item-9' }] },
			'items[1] repeats the source of an earlier record. Nothing was imported.'
		],
		[
			{ ...bundle(), items: [{ ...bundle().items[0], links: [{ in: 'text', text: '[[A]]' }] }] },
			'items[0].links[0] needs either an id or a problem.'
		],
		[{ ...bundle(), rooms: [] }, 'The bundle has a part that the app does not know.'],
		[[], 'The document is not an object.']
	];
	for (const [value, message] of cases) expect(() => run(value)).toThrow(message);
});
