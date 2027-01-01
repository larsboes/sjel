import type { Database } from 'bun:sqlite';
import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { bundle } from '../../../../test/fixtures.js';
import gearCases from '../../../../test/phone/gear-cases.json';
import { RequestError } from '../body.js';
import { migrate, openDatabase } from '../database.js';
import { hashOf, importBundle, parseBundle } from '../records/import.js';
import { canEdit, changeRecords, undoChange } from '../records/edit.js';
import { records } from '../records/migrations.js';
import { packingItems, readItems, readRecord } from './items.js';
import { answers, gearList, itemPage, NONE, openWishes, packing, Places, wishlist } from '#lib/gear/lists.js';
import { gear } from './migrations.js';
import { pictures, readPicture, storePicture } from './pictures.js';

const item = (name: string, fields: Record<string, unknown> = {}, more: Record<string, unknown> = {}) => ({
	id: `id-${name}`,
	source: `Notes/${name}.md`,
	name,
	fields,
	text: '',
	links: [] as unknown[],
	...more
});
const ITEMS = [
	item('Tall shelf', { category: 'Furniture', location: '[[Study]]', width_cm: 80, depth_cm: 30, height_cm: 200, scan_object: 'demo/2026-01-02/a' }),
	item('Blue box', { category: 'storage', container: '[[Tall shelf]]' }),
	item('Head torch', {
		category: 'Outdoor', container: '[[Boxes/Blue box|the box]]', brand: 'Lumo', packable: 'compact', weight_g: 90,
		pack_location: 'main', trip_types: ['hiking'], unknown_field: { deep: [1, null] }, tags: ['a', 'b']
	}, { text: 'Bright.', links: [{ in: 'container', text: '[[Boxes/Blue box|the box]]', id: 'id-Blue box' }, { in: 'text', text: '[[Other]]', problem: 'unresolved' }], later: { kept: true } }),
	item('Rain jacket', { category: 'clothing', location: 'Hall', packable: 'yes', pack_location: 'wearing', weight_g: 300, trip_types: ['all'] }),
	item('Old lamp', { status: 'retired', category: 'light' }),
	item('Desk mat', { status: 'wishlist', category: 'desk', priority: 2, shop_url: 'https://shop.example/mat', price_eur: 20 }),
	item('Arm chair', { status: 'wishlist', category: 'furniture', priority: 1, wish_groups: ['[[Study plan]]'] }),
	item('Radio', { status: 'wishlist', category: 'audio', compare_url: 'https://compare.example/r', shop_url: 'javascript:alert(1)' }),
	item('Drone', { status: 'wishlist', category: 'audio', purchase_decision: 'Deferred until spring', shop_url: 'https://shop.example/d', black_friday_review: true })
];

let db: Database;
let folder: string;
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'sjel-gear-'));
	db = openDatabase(':memory:');
	migrate(db, [records, gear]);
	importBundle(db, parseBundle({ ...bundle(), items: ITEMS }), () => {});
});
afterEach(() => rmSync(folder, { recursive: true }));

const own = () => db.query("update record_owners set owner = 'app' where kind = 'items'").run();
const read = (name: string) => readRecord(db, `id-${name}`)!;
const edit = (name: string, values: Record<string, unknown>, revision = read(name).item.revision) => ({ id: `id-${name}`, revision, values });
const change = (...edits: ReturnType<typeof edit>[]) => changeRecords(db, 'items', 'me@example.com', edits);
const dump = () => [db.query('select * from items order by id').all(), db.query('select * from record_changes').all()];
/** The change must fail with this status and leave every table as it was. */
function refused(status: number, work: () => unknown): string {
	const before = dump();
	let error: unknown;
	try {
		work();
	} catch (caught) {
		error = caught;
	}
	expect(error).toBeInstanceOf(RequestError);
	expect((error as RequestError).status).toBe(status);
	expect(dump()).toEqual(before);
	return (error as Error).message;
}
const none = { search: '', status: '', kind: '', room: '', shelf: '' };
const noPicture = () => '';

test('while the vault owns the items, no change and no undo is possible', () => {
	expect(canEdit(db, 'items')).toBe(false);
	expect(refused(409, () => change(edit('Blue box', { brand: 'X' })))).toContain('The vault still owns the items');
	own();
	expect(canEdit(db, 'items')).toBe(true);
	const { batch, changed } = change(edit('Blue box', { brand: 'X' }));
	expect(changed).toBe(1);
	db.query("update record_owners set owner = 'vault' where kind = 'items'").run();
	refused(409, () => undoChange(db, 'me@example.com', batch));
});

test('a stale revision changes nothing, also when only one of several items is stale', () => {
	own();
	const old = read('Blue box').item.revision;
	change(edit('Blue box', { brand: 'New' }));
	refused(409, () => change(edit('Blue box', { brand: 'Late' }, old)));
	refused(409, () => change(edit('Rain jacket', { location: 'Study' }), edit('Blue box', { location: 'Study' }, old)));
	expect(read('Blue box').item.brand).toBe('New');
	expect(read('Rain jacket').item.location).toBe('Hall');
});

test('an edit keeps every imported field that it does not name', () => {
	own();
	change(edit('Head torch', { weight_g: '95', brand: '' }));
	const { fields, text, links, extra, source } = read('Head torch');
	const { brand: _, ...rest } = ITEMS[2]!.fields;
	expect(fields).toEqual({ ...rest, weight_g: 95 });
	expect({ text, links, extra, source }).toEqual({
		text: 'Bright.', links: ITEMS[2]!.links as typeof links, extra: { later: { kept: true } }, source: 'Notes/Head torch.md'
	});
});

test('the revision is the one that an import of the same record would give', () => {
	own();
	change(edit('Head torch', { weight_g: '95' }));
	const { fields } = read('Head torch');
	expect(read('Head torch').item.revision).toBe(hashOf({ ...ITEMS[2]!, fields }));
});

test('a value that the form sends back unchanged is no change', () => {
	own();
	const same = { category: 'outdoor', container: 'Blue box', trip_types: ['hiking'], weight_g: '90', status: 'owned' };
	expect(change(edit('Head torch', same))).toEqual({ batch: '', changed: 0 });
	expect(read('Head torch').fields).toEqual(ITEMS[2]!.fields);
});

test('a new shelf changes the link too, and undo brings both back', () => {
	own();
	const before = read('Head torch');
	const { batch } = change(edit('Head torch', { container: 'tall SHELF' }));
	expect(read('Head torch').fields.container).toBe('[[tall SHELF]]');
	expect(read('Head torch').links).toContainEqual({ in: 'container', text: '[[tall SHELF]]', id: 'id-Tall shelf' });
	expect(read('Head torch').links).toHaveLength(2);
	expect(undoChange(db, 'me@example.com', batch)).toEqual({ undone: 1, kept: 0 });
	expect(read('Head torch')).toEqual(before);
});

test('undo keeps an item that changed again', () => {
	own();
	const { batch } = change(edit('Rain jacket', { location: 'Study' }), edit('Blue box', { location: 'Study' }));
	change(edit('Rain jacket', { color: 'red' }));
	expect(undoChange(db, 'me@example.com', batch)).toEqual({ undone: 1, kept: 1 });
	expect(read('Rain jacket').item).toMatchObject({ location: 'Study', color: 'red' });
	expect(read('Blue box').fields).toEqual(ITEMS[1]!.fields);
	refused(404, () => undoChange(db, 'me@example.com', 'unknown'));
});

test('wrong values are refused, and the text never repeats them', () => {
	own();
	for (const values of [
		{ weight_g: '-1' }, { weight_g: '1.5' }, { weight_g: 5 }, { status: 'sold' }, { shop_url: 'javascript:alert(1)' },
		{ container: 'Blue Box' }, { trip_types: 'secret' }, { trip_types: [1] }, { brand: 'x'.repeat(501) },
		{ unknown_field: 'secret' }, { name: 'secret' }, { __proto__x: 'secret' }, { constructor: 'secret' }
	])
		expect(refused(422, () => change(edit('Blue box', values)))).not.toContain('secret');
	refused(404, () => change({ id: 'id-none', revision: 'x', values: {} }));
	refused(422, () => change(edit('Blue box', {}), edit('Blue box', {})));
	refused(422, () => change());
	// A list in a text field would lose its other entries.
	db.query(`update items set fields = '{"location":["Hall","Study"]}' where id = 'id-Blue box'`).run();
	refused(409, () => change(edit('Blue box', { location: 'Hall' })));
	expect(change(edit('Blue box', { brand: 'Y' })).changed).toBe(1);
	expect(read('Blue box').fields.location).toEqual(['Hall', 'Study']);
});

test('an item is in the room of its shelf, through a box and without an endless loop', () => {
	const items = readItems(db);
	const places = new Places(items);
	const at = (name: string) => places.room(items.find((i) => i.name === name)!);
	expect([at('Head torch'), at('Blue box'), at('Old lamp')]).toEqual(['Study', 'Study', '']);
	own();
	change(edit('Tall shelf', { location: '', container: 'Blue box' }));
	const looped = readItems(db);
	expect(new Places(looped).room(looped.find((i) => i.name === 'Head torch')!)).toBe('');
});

test('the search finds the same items as in the apps', () => {
	db.query('delete from items').run();
	importBundle(db, parseBundle({ ...bundle(), items: gearCases.items.map(({ name, fields }) => item(name, fields)) }), () => {});
	for (const { why, text, found } of gearCases.searches) {
		const { sections } = gearList(readItems(db), { ...none, search: text }, 'none', noPicture);
		const names = sections.flatMap((s) => s.groups.flatMap((g) => g.rows.map((r) => r.name)));
		expect(names.sort(), why).toEqual([...found].sort());
	}
});

test('the filters count what the other filters leave', () => {
	const list = gearList(readItems(db), { ...none, status: 'owned', room: 'Study' }, 'room', noPicture);
	expect([list.count, list.total]).toEqual([3, 9]);
	expect(list.statuses.map((s) => [s.value, s.count])).toEqual([['', 3], ['owned', 3]]);
	expect(list.rooms.map((r) => [r.value, r.count])).toEqual([['Hall', 1], ['Study', 3]]);
	expect(list.sections).toHaveLength(1);
	expect(list.sections[0]!.groups.map((g) => [g.title, g.rows.map((r) => r.name)])).toEqual([
		['Blue box', ['Head torch']],
		['Tall shelf', ['Tall shelf', 'Blue box']]
	]);
	expect(gearList(readItems(db), { ...none, room: NONE }, 'none', noPicture).sections[0]!.groups[0]!.rows.map((r) => r.name)).toEqual([
		'Arm chair', 'Desk mat', 'Drone', 'Old lamp', 'Radio'
	]);
	expect(gearList(readItems(db), { ...none, search: 'lumo' }, 'kind', noPicture).sections.map((s) => s.title)).toEqual(['Outdoor']);
});

test('the wishlist starts with the buying order, then what is watched', () => {
	const list = wishlist(readItems(db), '', '', noPicture);
	expect(list.groups.map((g) => [g.title, g.rows.map((r) => r.name)])).toEqual([
		['Buy next', ['Arm chair', 'Desk mat']],
		['Watching', ['Radio']],
		['Audio', ['Drone']]
	]);
	// A script is no address of a shop.
	expect(list.groups[1]!.rows[0]).toMatchObject({ shop: '', compare: 'https://compare.example/r' });
	expect(wishlist(readItems(db), '', 'black-friday', noPicture).count).toBe(1);
	expect(wishlist(readItems(db), '', 'plan:Study plan', noPicture).groups[0]!.rows.map((r) => r.name)).toEqual(['Arm chair']);
});

test('each answer closes an open wish, and undo opens it again', () => {
	own();
	const open = () => openWishes(readItems(db)).map(({ item }) => item.name);
	expect(open()).toEqual(['Radio']);
	for (const choice of ['buy', 'later', 'drop'] as const) {
		const { batch } = change(edit('Radio', answers(readItems(db))[choice]));
		expect(open()).toEqual([]);
		const groups = wishlist(readItems(db), '', '', noPicture).groups.map((g) => [g.title, g.rows.map((r) => r.name)]);
		if (choice === 'buy') expect(groups[0]).toEqual(['Buy next', ['Arm chair', 'Desk mat', 'Radio']]);
		if (choice === 'later') expect(groups).toContainEqual(['Audio', ['Drone', 'Radio']]);
		if (choice === 'drop') {
			expect(groups.flat(2)).not.toContain('Radio');
			expect(read('Radio').item.status).toBe('retired');
		}
		undoChange(db, 'me@example.com', batch);
		expect(open()).toEqual(['Radio']);
	}
});

test('a wish shows the owned items of its kind, first the ones with a word in common', () => {
	const wish = { ...read('Radio').item, name: 'New rain jacket', kind: 'clothing' };
	const own = (name: string) => ({ ...read('Rain jacket').item, id: name, name });
	const [open] = openWishes([wish, own('Belt'), own('Rain jacket'), { ...own('Rain sensor'), kind: 'audio' }]);
	expect(open!.mine.map((i) => i.name)).toEqual(['Rain jacket', 'Belt']);
});

test('the packing list has what fits the kind of trip, with the weight of each bag', () => {
	expect(packing(readItems(db), ['city'])).toMatchObject({ total: 2, count: 1, weight: { bags: 0, worn: 300, unknown: 0 } });
	const hiking = packing(readItems(db), ['hiking']);
	expect(hiking.bags.map((b) => [b.title, b.weight])).toEqual([['Wearing', 300], ['Main bag', 90]]);
	expect(packingItems(db)).toEqual([
		{ id: 'id-Head torch', name: 'Head torch', category: 'outdoor', weight: 90, bag: 'main', tripTypes: ['hiking'] },
		{ id: 'id-Rain jacket', name: 'Rain jacket', category: 'clothing', weight: 300, bag: 'wearing', tripTypes: ['all'] }
	]);
});

test('the page of an item shows every stored field and what it holds', () => {
	const page = itemPage(readItems(db), read('Head torch'), noPicture);
	expect(page.fields.map((f) => f.name)).toEqual(Object.keys(ITEMS[2]!.fields));
	expect(page.fields.find((f) => f.name === 'unknown_field')!.value).toBe('{"deep":[1,null]}');
	expect(page.extra).toEqual([{ name: 'later', value: '{"kept":true}' }]);
	expect(page).toMatchObject({ room: 'Study', shelf: { name: 'Blue box', id: 'id-Blue box' } });
	expect(itemPage(readItems(db), read('Blue box'), noPicture).holds.map((r) => r.name)).toEqual(['Head torch']);
});

test('a picture needs a known item and a real picture', async () => {
	const png = Buffer.from('89504e470d0a1a0a00000000', 'hex');
	expect(() => storePicture(db, folder, 'id-none', png)).toThrow(RequestError);
	expect(() => storePicture(db, folder, 'id-Radio', Buffer.from('<svg onload="x">'))).toThrow(RequestError);
	expect(pictures(folder, readItems(db))('id-Radio')).toBe('');
	storePicture(db, folder, 'id-Radio', png);
	expect(pictures(folder, readItems(db))('id-Radio')).toBe('/gear/id-Radio/picture');
	expect((await readPicture(folder, 'id-Radio'))!.type).toBe('image/png');
	expect(await readPicture(folder, '../../sjel.sqlite')).toBeNull();
});

test('the picture of the record wins over an earlier file, and undo brings the file back', () => {
	own();
	const id = 'a'.repeat(64);
	storePicture(db, folder, 'id-Radio', Buffer.from('89504e470d0a1a0a00000000', 'hex'));
	const { batch } = change(edit('Radio', { picture: id, picture_source: 'https://maker.example/radio' }));
	expect(read('Radio').item).toMatchObject({ picture: id, pictureSource: 'https://maker.example/radio' });
	expect(pictures(folder, readItems(db))('id-Radio')).toBe(`/api/life/pictures/${id}?size=small`);
	expect(pictures(folder, readItems(db), 'large')('id-Radio')).toBe(`/api/life/pictures/${id}`);
	refused(422, () => change(edit('Radio', { picture: '../secret' })));
	undoChange(db, 'me@example.com', batch);
	expect(pictures(folder, readItems(db))('id-Radio')).toBe('/gear/id-Radio/picture');
});
