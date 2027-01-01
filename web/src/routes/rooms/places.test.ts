import { expect, test } from 'bun:test';
import { scan } from '../../../test/fixtures.js';
import { parseScan, planOf, spaceOf } from '#lib/server/rooms/scan.js';
import { corners, problems, type Piece } from './plan.js';
import { WALK, wallPlaces } from './places.js';
import type { Space } from './space.js';

/** A room of 4 by 3 metres. A window is in the wall above, 0.6 m over the floor, and a door in the wall below. */
const stored = parseScan(scan());
const [plan, space] = [planOf(stored), spaceOf(stored)];
const piece = (over: Partial<Piece> = {}): Piece => ({ id: 'new', label: 'New', item: '', x: 0, y: 0, w: 0.8, d: 0.3, h: 1.8, turn: 0, away: false, added: true, ...over });
const empty: Space = { ...space, doors: [], windows: [] };

test('a free place has its back at a wall, no problem and space to walk in front', () => {
	const found = wallPlaces(piece(), space, plan.pieces);
	expect(found.length).toBeGreaterThan(1);
	for (const place of found) {
		const there = { ...piece(), ...place };
		expect(problems(there, plan, plan.pieces)).toEqual([]);
		expect(place.blockers).toEqual([]);
		expect(place.front).toBeGreaterThan(WALK - 0.07);
		// The back is the side at -y of the piece.
		const [a, b] = corners(there) as [{ x: number; y: number }, { x: number; y: number }];
		const atWall = [Math.max(Math.abs(a.x), Math.abs(b.x)), Math.max(Math.abs(a.y), Math.abs(b.y)), Math.max(Math.abs(4 - a.x), Math.abs(4 - b.x)), Math.max(Math.abs(3 - a.y), Math.abs(3 - b.y))];
		expect(Math.min(...atWall)).toBeLessThan(1e-6);
	}
	expect(found.map((p) => p.front)).toEqual(found.map((p) => p.front).sort((a, b) => b - a));
});

test('only something low stands below a window, and nothing stands at an opening', () => {
	const above = (h: number, room: Space) => wallPlaces(piece({ w: 3.4, h }), room, []).some((p) => Math.abs(p.turn) < 1);
	expect(above(0.5, space)).toBe(true);
	expect(above(1.8, space)).toBe(false);
	// Nobody knows how tall it is, so the window does not decide.
	expect(above(0, space)).toBe(true);
	expect(above(0.5, { ...space, openings: space.windows })).toBe(false);
});

test('without a free wall it names the least that has to move, and nothing that is fixed', () => {
	const block = (id: string, label: string, over: Partial<Piece>) => piece({ id, label, added: false, h: 1, ...over });
	const room = [
		block('a', 'Sofa', { x: 2, y: 0.5, w: 4, d: 1 }),
		block('b', 'Toilet', { x: 2, y: 2.5, w: 4, d: 1 }),
		block('c', 'Chair', { x: 2, y: 1.2, w: 0.5, d: 0.5 })
	];
	const found = wallPlaces(piece({ w: 2.8 }), empty, room);
	expect(found.map((p) => p.blockers)).toEqual([['Sofa', 'Chair']]);
	expect(wallPlaces(piece({ w: 2.8 }), empty, [room[1]!, { ...room[1]!, id: 'd', y: 0.5 }])).toEqual([]);
	expect(wallPlaces(piece({ w: 2.8 }), { ...empty, low: { a: 1.4 } }, room)).toEqual([]);
	// What is put away is not in the way, and a piece is never in its own way.
	expect(wallPlaces(piece({ id: 'a', w: 2.8 }), empty, [room[0]!]).every((p) => !p.blockers.length)).toBe(true);
	expect(wallPlaces(piece({ w: 2.8 }), empty, room.map((p) => ({ ...p, away: true }))).every((p) => !p.blockers.length)).toBe(true);
	expect(wallPlaces(piece({ w: 5 }), empty, [])).toEqual([]);
});
