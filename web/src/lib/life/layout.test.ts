import { expect, test } from 'bun:test';
import { areaAt, fields, makeRoom, placeFor, sizeFor, tidy, type Placed } from './layout.js';

const pin = (id: string, area: string, x: number, y: number, width = 240, height = 200): Placed => ({ id, area, box: { x, y, width, height } });
const touches = (list: { box: Placed['box'] }[]) =>
	list.some((a, i) => list.some((b, j) => j > i && a.box.x < b.box.x + b.box.width && b.box.x < a.box.x + a.box.width && a.box.y < b.box.y + b.box.height && b.box.y < a.box.y + a.box.height));

test('tidy up leaves no pin and no area on another, and keeps the shapes', () => {
	const heap = Array.from({ length: 60 }, (_, i) => pin(`p${i}`, ['home', 'work', '', 'travel', 'people'][i % 5]!, 0, 0, 300, 150 + (i % 7) * 60));
	const tidied = tidy(heap);
	expect(tidied.map((p) => p.id).sort()).toEqual(heap.map((p) => p.id).sort());
	expect(touches(tidied)).toBe(false);
	expect(touches(fields(tidied))).toBe(false);
	for (const { id, box } of tidied) {
		const before = heap.find((p) => p.id === id)!.box;
		expect(Math.abs(box.height / box.width - before.height / before.width)).toBeLessThan(0.01);
	}
	expect(tidy([])).toEqual([]);
	// Tidy pins stay where they are, and the upper pin stays the upper one.
	const same = tidy([pin('low', 'home', 0, 500), pin('high', 'home', 30, 10), pin('right', 'home', 300, 10)]);
	expect(same.map(({ id }) => id)).toEqual(['high', 'right', 'low']);
	expect(tidy(same)).toEqual(same);
});

test('new pins find a free place, and the areas below make room', () => {
	let pins: Placed[] = [];
	for (let i = 0; i < 30; i++) {
		const area = ['home', 'work', ''][i % 3]!;
		const fresh = { id: `p${i}`, area, box: placeFor(pins, area, sizeFor(0.5 + (i % 5) * 0.4)) };
		pins.push(fresh);
		const moved = makeRoom(pins, area);
		pins = pins.map((p) => moved.find(({ id }) => id === p.id) ?? p);
		expect(touches(pins)).toBe(false);
		expect(touches(fields(pins))).toBe(false);
	}
	expect(makeRoom(pins, 'home')).toEqual([]);
	expect(makeRoom(pins, 'nothing')).toEqual([]);
});

test('a pin takes the area that it is dropped on', () => {
	const pins = [pin('a', 'home', 0, 0), pin('b', 'home', 260, 0), pin('c', 'work', 2000, 0), pin('d', '', 0, 3000)];
	expect(areaAt(pins, pin('a', 'home', 2010, 40))).toBe('work');
	expect(areaAt(pins, pin('a', 'home', 270, 40))).toBe('home');
	expect(areaAt(pins, pin('a', 'home', 900, 900))).toBe('home');
	// The pins without an area have no visible field, so nothing loses its area there.
	expect(areaAt(pins, pin('a', 'home', 0, 3000))).toBe('home');
});
