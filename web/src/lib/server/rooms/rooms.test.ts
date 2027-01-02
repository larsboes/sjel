import type { Database } from 'bun:sqlite';
import planCases from '../../../../test/phone/plan-cases.json';
import { beforeEach, expect, test } from 'bun:test';
import { bundle, scan } from '../../../../test/fixtures.js';
import { changesOf, compareGaps, freePlace, frontOf, gaps, gapWords, mainAngle, problems, snap, type Piece } from '../../../routes/rooms/plan.js';
import { RequestError } from '../body.js';
import { migrate, openDatabase } from '../database.js';
import { createRecord } from '../records/edit.js';
import { importBundle, parseBundle } from '../records/import.js';
import { records } from '../records/migrations.js';
import { rooms } from './migrations.js';
import { ceilingHeight, headroom, holesOf, hull, outward, standing } from '../../../routes/rooms/space.js';
import { Box3 } from 'three';
import { bodyOf, kindOf } from '../../../routes/rooms/[flat]/[stamp]/furniture.js';
import { changeLayout, createLayout, deleteLayout, gearInRoom, listScans, readLayout, readArranged, readPlan, readRoom, storeFronts, storeScan, tasksInRoom, thingsToTry } from './store.js';

let db: Database;
beforeEach(() => {
	db = openDatabase(':memory:');
	migrate(db, [records, rooms]);
});
const ME = 'me@example.com';
const [FLAT, STAMP] = ['Demo flat', '2026-01-31_1830'];
const plan = () => readPlan(db, FLAT, STAMP)!;
const dump = () => ['room_scans', 'room_layouts'].map((t) => db.query(`select * from ${t}`).all());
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
const near = (a: number, b: number) => expect(Math.abs(a - b)).toBeLessThan(1e-6);

test('a scan becomes a plan from above, and an object without a place is named', () => {
	expect(storeScan(db, ME, scan())).toEqual({ stored: true });
	const { walls, doors, pieces, unplaced } = plan();
	expect([walls.length, doors.length, pieces.length]).toEqual([4, 1, 2]);
	expect(walls[0]).toEqual({ x1: 0, y1: 0, x2: 4, y2: 0 });
	const sofa = pieces[0]!;
	expect(sofa).toMatchObject({ label: 'Sofa', w: 2, d: 0.9, h: 0.8, x: 2, y: 0.5, turn: 0 });
	expect(pieces[1]!.turn).toBe(90);
	expect(unplaced).toMatchObject([{ id: 'chair-1', label: 'Office chair' }]);
	expect(listScans(db)).toEqual([{ flat: FLAT, stamp: STAMP, layouts: [] }]);
});

test('headroom needs consistent walls and a measured height, and uses the right starting height', () => {
	storeScan(db, ME, scan());
	const { space } = readRoom(db, FLAT, STAMP)!;
	const shelf = { ...plan().pieces[0]!, h: 1.8 };
	space.low[shelf.id] = 0.9;
	const ceiling = ceilingHeight(space);
	expect(ceiling).toBe(2.5);
	expect(headroom(shelf, space, ceiling)).toBe(-20);
	expect(headroom({ ...shelf, added: true }, space, ceiling)).toBe(70);
	expect(headroom({ ...shelf, added: true, h: 2.5 }, space, ceiling)).toBe(0);
	expect(headroom({ ...shelf, h: 0 }, space, ceiling)).toBeNull();
	expect(headroom({ ...shelf, away: true }, space, ceiling)).toBeNull();
	expect(ceilingHeight({ ...space, walls: space.walls.slice(0, 2) })).toBeNull();
	space.walls[0]!.high -= 0.3;
	expect(headroom(shelf, space, ceilingHeight(space))).toBeNull();
	space.walls[0]!.high += 0.3;
	space.walls[0]!.low += 0.3;
	expect(ceilingHeight(space)).toBeNull();
});

test('the heights of a scan give walls with holes and furniture above the floor', () => {
	const hung = scan();
	hung.plan.objects[1]!.transform[13] = 2;
	storeScan(db, ME, hung);
	const { space } = readRoom(db, FLAT, STAMP)!;
	near(space.floor, 1.2 - 2.5 / 2);
	near(space.walls[0]!.high, 1.2 + 2.5 / 2);
	near(space.low['table-1']!, 2 - 0.74 / 2 - space.floor);
	const holes = [...space.doors, ...space.windows];
	// The window is in the first wall and the door in the third.
	expect(space.walls.map((w) => holesOf(w, holes).length)).toEqual([1, 0, 1, 0]);
	const [door] = holesOf(space.walls[2]!, space.doors);
	near(door!.to - door!.from, 0.9);
	expect(door!.low).toBeGreaterThan(space.walls[2]!.low);
});

test('the floor has the outline of the scan, and an older scan has none', () => {
	storeScan(db, ME, scan());
	expect(readRoom(db, FLAT, STAMP)!.space.ground).toEqual([]);
	// RoomPlan lays the floor on its back: its own y runs along the depth of the room.
	const floors = [{ dimensions: [4, 3, 0], transform: [1, 0, 0, 0, 0, 0, 1, 0, 0, 1, 0, 0, 2, 0, 1.5, 1], polygonCorners: [[-2, -1.5, 0], [2, -1.5, 0], [2, 1.5, 0]] }];
	const other = scan();
	storeScan(db, ME, { ...other, stamp: '2026-02-01_1000', plan: { ...other.plan, floors } });
	expect(readRoom(db, FLAT, '2026-02-01_1000')!.space.ground).toEqual([[{ x: 0, y: 0 }, { x: 4, y: 0 }, { x: 4, y: 3 }]]);
});

test('a sofa has its back to the wall, a chair looks at its table, and a visitor stands free', () => {
	storeScan(db, ME, scan());
	const { walls, pieces } = plan();
	const [sofa, table] = pieces as [Piece, Piece];
	expect(frontOf(sofa, 'sofa', walls, [table])).toEqual({ x: 0, y: 1 });
	expect(frontOf({ ...sofa, y: 2.5 }, 'sofa', walls, [table])).toEqual({ x: 0, y: -1 });
	const chair = { ...table, id: 'c', w: 0.5, d: 0.5, x: 1.5, y: 2, turn: 0 };
	expect(frontOf(chair, 'chair', walls, [table])).toEqual({ x: -1, y: 0 });
	const spot = standing(walls, pieces)!;
	expect(spot.x > 0 && spot.x < 4 && spot.y > 0 && spot.y < 3).toBe(true);
	near(Math.hypot(spot.way.x, spot.way.y), 1);
	expect(standing(walls, [{ ...sofa, w: 4, d: 3, x: 2, y: 1.5 }])).toBeNull();
});

test('a layout is read with its room for the pictures', () => {
	storeScan(db, ME, scan());
	const asScanned = readArranged(db, FLAT, STAMP, null);
	expect([asScanned.layout, asScanned.pieces]).toEqual([null, asScanned.plan.pieces]);
	const { id } = createLayout(db, ME, { flat: FLAT, stamp: STAMP, name: 'Free', content: { moved: [{ id: 'sofa-1', x: 1, y: 1, turn: 0, away: true }], added: [] } });
	const arranged = readArranged(db, FLAT, STAMP, id);
	expect(arranged.layout).toEqual({ id, name: 'Free', revision: 1 });
	expect(arranged.pieces.find((p) => p.id === 'sofa-1')!.away).toBe(true);
	expect(() => readArranged(db, FLAT, STAMP, 'other')).toThrow('layout does not exist');
	expect(() => readArranged(db, FLAT, '2000-01-01', null)).toThrow('scan does not exist');
});

test('the front that the points show replaces the guess', () => {
	storeScan(db, ME, scan());
	expect(readRoom(db, FLAT, STAMP)!.space.fronts).toEqual({});
	expect(storeFronts(db, ME, FLAT, STAMP, { 'sofa-1': { x: 0, y: -1 } })).toEqual({ stored: 1 });
	expect(readRoom(db, FLAT, STAMP)!.space.fronts).toEqual({ 'sofa-1': { x: 0, y: -1 } });
	for (const wrong of [{ other: { x: 0, y: 1 } }, { 'sofa-1': { x: 1, y: 1 } }, { 'sofa-1': { x: 0, y: 2 } }, { 'sofa-1': {} }])
		expect(() => storeFronts(db, ME, FLAT, STAMP, wrong)).toThrow();
	expect(() => storeFronts(db, ME, FLAT, '2000-01-01', {})).toThrow('does not exist');
	expect(readRoom(db, FLAT, STAMP)!.space.fronts).toEqual({ 'sofa-1': { x: 0, y: -1 } });
	storeFronts(db, ME, FLAT, STAMP, { 'table-1': { x: 1, y: 0 } });
	storeFronts(db, ME, FLAT, STAMP, { 'sofa-1': { x: 0, y: 1 } });
	expect(storeFronts(db, ME, FLAT, STAMP, {})).toEqual({ stored: 0 });
	expect(readRoom(db, FLAT, STAMP)!.space.fronts).toEqual({ 'sofa-1': { x: 0, y: 1 }, 'table-1': { x: 1, y: 0 } });
});

test('furniture fills the box of the scan and hardly leaves it', () => {
	const words = ['Bed', 'Sofa', 'Office chair', 'Table', 'Storage', 'Refrigerator', 'Oven', 'Stove', 'Sink', 'Toilet', 'Bathtub', 'Washer dryer', 'Television', 'Something else'];
	expect(words.map(kindOf).filter((kind) => !kind)).toHaveLength(1);
	for (const word of words)
		for (const size of [{ w: 1.4, h: 0.8, d: 0.7 }, { w: 0.4, h: 2, d: 0.5 }, { w: 0.6, h: 0.03, d: 0.6 }]) {
			const { min, max } = new Box3().setFromObject(bodyOf(word, size, false));
			expect(min.y).toBeGreaterThan(-0.001);
			for (const [low, high, limit] of [[min.x, max.x, size.w / 2], [min.z, max.z, size.d / 2]] as const) {
				expect(-low).toBeLessThan(limit + 0.03);
				expect(high).toBeLessThan(limit + 0.03);
			}
			// A tap stands on a sink, and a low bed still has a head and pillows.
			expect(max.y).toBeLessThan(size.h + 0.65);
		}
});

test('a wall knows the way out, and a wall between two rooms has none', () => {
	storeScan(db, ME, scan());
	const { walls } = readRoom(db, FLAT, STAMP)!.space;
	expect(outward(walls[0]!, walls)!.y).toBeCloseTo(-1);
	expect(outward(walls[1]!, walls)!.x).toBeCloseTo(1);
	const between = { x1: 2, y1: 0, x2: 2, y2: 3 };
	expect(outward(between, [...walls, between])).toBeNull();
	expect(hull(walls)).toHaveLength(4);
});

test('a scan of several rooms can have its walls in each room', () => {
	const whole = scan();
	const { walls, ...rest } = whole.plan;
	storeScan(db, ME, { ...whole, plan: { walls: [], rooms: [{ walls, ...rest }] } });
	expect(plan().walls).toHaveLength(4);
	expect(plan().pieces).toHaveLength(2);
});

test('the same scan again is fine, another one under its name is refused', () => {
	storeScan(db, ME, scan());
	expect(storeScan(db, ME, scan())).toEqual({ stored: false });
	const other = scan();
	other.objects.objects[0]!.dimensions_m = [3, 1, 1];
	refused(409, () => storeScan(db, ME, other));
});

test('an invalid upload stores nothing, and the message has no content', () => {
	type S = ReturnType<typeof scan>;
	const broken: ((s: S) => unknown)[] = [
		() => null,
		() => [],
		(s) => ({ ...s, schema_version: 2 }),
		(s) => ({ ...s, flat: '../secret' }),
		(s) => ({ ...s, flat: '' }),
		(s) => ({ ...s, stamp: 'secret' }),
		(s) => ({ ...s, plan: undefined }),
		(s) => ({ ...s, plan: { ...s.plan, walls: [] } }),
		(s) => ({ ...s, objects: { ...s.objects, units: 'feet' } }),
		(s) => ((s.objects.objects[0]!.dimensions_m = [1, 2]), s),
		(s) => ((s.objects.objects[0]!.dimensions_m = [1, -2, 1]), s),
		(s) => ((s.objects.objects[0]!.dimensions_m = [1, 1e9, 1]), s),
		(s) => ((s.objects.objects[1]!.id = s.objects.objects[0]!.id), s),
		(s) => ((s.objects.objects[1]!.source_id = s.objects.objects[0]!.source_id), s),
		(s) => ((s.plan.walls[0]!.transform = [1, 0, 0]), s),
		(s) => ((s.plan.walls[0]!.transform = Array(16).fill(0)), s),
		(s) => ((s.plan.walls[0]!.transform[12] = Infinity), s),
		(s) => ((s.plan.objects[1]!.identifier = s.plan.objects[0]!.identifier), s)
	];
	for (const breakIt of broken) expect(refused(422, () => storeScan(db, ME, breakIt(scan())))).not.toContain('secret');
});

test('a layout keeps the scan as it was, and a stale revision changes nothing', () => {
	storeScan(db, ME, scan());
	const before = db.query('select * from room_scans').all();
	const pieces: Piece[] = plan().pieces.map((p, i) => (i ? { ...p, away: true } : { ...p, x: 3, turn: 45 }));
	pieces.push({ id: 'new', label: 'Low case', item: 'item-1', x: 1, y: 1, turn: 0, w: 1.2, d: 0.3, h: 0.8, away: false, added: true });
	const content = changesOf(pieces, plan().pieces);
	expect([content.moved.length, content.added.length]).toEqual([2, 1]);
	const { id } = createLayout(db, ME, { flat: FLAT, stamp: STAMP, name: 'Window side', content });
	expect(readLayout(db, plan(), FLAT, STAMP, id)).toEqual({ id, name: 'Window side', revision: 1, pieces });
	expect(changeLayout(db, ME, id, { revision: 1, name: 'Door side', content }).revision).toBe(2);
	refused(409, () => changeLayout(db, ME, id, { revision: 1, name: 'Late', content }));
	refused(409, () => deleteLayout(db, id, { revision: 1 }));
	refused(409, () => createLayout(db, ME, { flat: FLAT, stamp: STAMP, name: 'door SIDE', content }));
	expect(db.query('select * from room_scans').all()).toEqual(before);
	expect(deleteLayout(db, id, { revision: 2 })).toEqual({ deleted: true });
});

test('a layout with unknown, double or impossible furniture is refused', () => {
	storeScan(db, ME, scan());
	const moved = { id: 'sofa-1', x: 1, y: 1, turn: 0, away: false };
	const added = { id: 'n', x: 1, y: 1, turn: 0, label: 'L', item: '', w: 1, d: 1, h: 1 };
	const make = (content: unknown, name = 'A') => () => createLayout(db, ME, { flat: FLAT, stamp: STAMP, name, content });
	for (const content of [
		{ moved: [{ ...moved, id: 'other' }], added: [] },
		{ moved: [moved, moved], added: [] },
		{ moved: [], added: [{ ...added, id: 'sofa-1' }] },
		{ moved: [], added: [{ ...added, w: 0 }] },
		{ moved: [{ ...moved, x: 1e6 }], added: [] },
		{ moved: [] },
		null
	])
		refused(422, make(content));
	refused(422, make({ moved: [], added: [] }, ' '));
	refused(404, () => createLayout(db, ME, { flat: 'None', stamp: STAMP, name: 'A', content: { moved: [], added: [] } }));
});

test('only things with a size can be tried, wishes first', () => {
	const [a, b] = bundle().items;
	const item = (id: string, fields: Record<string, unknown>) => ({ ...a!, id, source: `Notes/${id}.md`, name: id, fields });
	importBundle(
		db,
		parseBundle({
			...bundle(),
			items: [b, item('Desk', { width_cm: 160, depth_cm: '80' }), item('Case', { width_cm: 120, depth_cm: 30, status: 'wishlist', color: 'black', material: 'oak', price_eur: '80' }), item('Gone', { width_cm: 9, depth_cm: 9, status: 'Retired' })]
		}),
		() => {}
	);
	expect(thingsToTry(db, 'Case').map((t) => t.id)).toEqual(['Case']);
	expect(thingsToTry(db, 'Gone')).toEqual([]);
	expect(thingsToTry(db).map((t) => [t.tint, t.price])).toEqual([['#26282a', 80], ['', null]]);
	expect(thingsToTry(db).map((t) => [t.name, t.wish, t.w, t.d])).toEqual([['Case', true, 1.2, 0.3], ['Desk', false, 1.6, 0.8]]);
});

const box = (over: Partial<Piece> = {}): Piece => ({ id: 'a', label: 'Box', item: '', x: 2, y: 1.5, w: 1, d: 0.5, h: 1, turn: 0, away: false, added: false, ...over });

test('the distances go from each side to the next wall or piece', () => {
	storeScan(db, ME, scan());
	const { walls } = plan();
	const metres = gaps(box(), walls, []).map((g) => g.metres);
	[1.5, 1.5, 1.25, 1.25].forEach((wanted, i) => near(metres[i]!, wanted));
	near(gaps(box(), walls, [box({ id: 'b', x: 3.2 })])[0]!.metres, 0.2);
	// A piece that is put away is no obstacle.
	near(gaps(box(), walls, [box({ id: 'b', x: 3.2, away: true })])[0]!.metres, 1.5);
});

test('a piece close to a wall snaps to it and turns with it, one in the room does not', () => {
	storeScan(db, ME, scan());
	const { walls } = plan();
	const at = snap(box({ x: 0.56, y: 0.31, turn: 3 }), walls, []);
	near(at.turn, 0);
	near(at.x, 0.5);
	near(at.y, 0.25);
	expect(snap(box(), walls, [])).toEqual(box());
	near(snap(box({ x: 1.95 }), walls, [box({ id: 'b', x: 3 })]).x, 2);
});

test('the checks find an overlap, a wall and a door, and touching is fine', () => {
	storeScan(db, ME, scan());
	const room = plan();
	expect(problems(box(), room, [box({ id: 'b', x: 3 })])).toEqual([]);
	expect(problems(box(), room, [box({ id: 'b', x: 2.8, label: 'Sofa' })])).toEqual(['Overlaps Sofa']);
	expect(problems(box({ x: 0.2 }), room, [])).toEqual(['Goes through a wall']);
	expect(problems(box({ x: 3, y: 2.6 }), room, [])).toEqual(['Is in the way of a door']);
	expect(problems(box({ x: 0.2, away: true }), room, [])).toEqual([]);
});

test('two pieces overlap in the same cases as on the Mac', () => {
	const piece = ([x, y, w, d, turn]: number[], id: string) => box({ x, y, w, d, turn, id, label: id });
	for (const { why, a, b, overlaps } of planCases.overlaps)
		for (const [one, two] of [[a, b], [b, a]])
			expect(problems(piece(one!, 'a'), { walls: [], doors: [] }, [piece(two!, 'b')]), why).toEqual(overlaps ? ['Overlaps b'] : []);
});

test('a plan that stands at an angle is turned straight', () => {
	near(mainAngle([{ x1: 0, y1: 0, x2: 1, y2: 1 }, { x1: 0, y1: 0, x2: 0.1, y2: 0 }]), 45 - Math.round(45 / 90) * 90);
	near(mainAngle([{ x1: 0, y1: 0, x2: 0, y2: 5 }]), 0);
});

test('a tried piece starts where it fits, close to the middle', () => {
	storeScan(db, ME, scan());
	const room = plan();
	const start = freePlace(box({ id: 'new' }), room, room.pieces);
	expect(problems(start, room, room.pieces)).toEqual([]);
	expect(Math.hypot(start.x - 2, start.y - 1.5)).toBeLessThan(1);
	// Too large for the room: it starts in the middle and says what is wrong.
	expect(freePlace(box({ w: 9 }), room, [])).toMatchObject({ x: 2, y: 1.5 });
	expect(gapWords(box(), room, [])).toEqual(['1.50 m right', '1.25 m below', '1.50 m left', '1.25 m above']);
});

test('the comparison ignores the original piece but measures a nearby obstacle and a wall overlap', () => {
	storeScan(db, ME, scan());
	const here = box();
	const rows = compareGaps(here, { ...here, w: 2, d: 3.2 }, plan(), [here, box({ id: 'b', x: 3.2 })]);
	expect(rows[0]).toEqual({ side: 'right', before: 20, after: -30 });
	expect(rows[1]).toEqual({ side: 'below', before: 125, after: -10 });
	expect(rows[2]).toEqual({ side: 'left', before: 150, after: 100 });
});

test('gearInRoom links items by scan_object piece id and room name while ignoring retired items', () => {
	const [a] = bundle().items;
	const item = (id: string, fields: Record<string, unknown>) => ({ ...a!, id, source: `Notes/${id}.md`, name: id, fields });
	importBundle(
		db,
		parseBundle({
			...bundle(),
			items: [
				item('Camera', { scan_object: `${FLAT}/${STAMP}/sofa-1` }),
				item('Lamp', { location: FLAT }),
				item('OldBox', { location: FLAT, status: 'retired' }),
				item('Elsewhere', { location: 'Garage' })
			]
		}),
		() => {}
	);
	const found = gearInRoom(db, FLAT, STAMP);
	expect(found.map((g) => [g.name, g.pieceId])).toEqual([['Camera', 'sofa-1'], ['Lamp', '']]);
	createRecord(db, 'tasks', ME, { id: '88888888-0000-4000-8000-000000000001', name: 'Replace Lamp bulb', values: { status: 'open', due: '2027-02-01' }, text: '' });
	createRecord(db, 'tasks', ME, { id: '88888888-0000-4000-8000-000000000002', name: 'Vacuum sofa', values: { status: 'done' }, text: '' });
	const tasks = tasksInRoom(db, FLAT, found);
	expect(tasks.map((t) => [t.name, t.matched])).toEqual([['Replace Lamp bulb', 'Lamp']]);
});
