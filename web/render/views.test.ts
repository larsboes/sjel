import { expect, test } from 'bun:test';
import { scan } from '../test/fixtures.js';
import { planOf, parseScan, spaceOf } from '../src/lib/server/rooms/scan.js';
import { hit, type Piece } from '../src/routes/rooms/plan.js';
import { isWood, plan as model } from './model.js';
import { viewsOf } from './views.js';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const upload = parseScan(scan());
const [plan, space] = [planOf(upload), spaceOf(upload)];
const shelf: Piece = { id: 'n', label: 'Shelf', item: 'i', w: 0.8, d: 0.3, h: 1.2, x: 3.2, y: 2.8, turn: 180, away: false, added: true };

test('a changed piece is seen from its front, and every picture from inside has a free line to what it shows', () => {
	const pieces = [...plan.pieces, shelf];
	const views = viewsOf(plan, space, pieces, [shelf], () => ({ x: 0, y: 1 }), 0);
	const names = views.map((v) => v.name);
	expect(names[0]).toBe('front');
	// It stands with its back to a wall, so nobody can look at its back.
	expect(names).not.toContain('behind');
	expect(names.at(-1)).toBe('above');
	expect(views[0]!.eye.y).toBeLessThan(shelf.y - 1);
	for (const { eye, at, open } of views.filter((v) => !v.open)) {
		expect(eye.x > 0 && eye.x < 4 && eye.y > 0 && eye.y < 3 && !open).toBe(true);
		const way = { x: at.x - eye.x, y: at.y - eye.y };
		expect(plan.walls.every((w) => (hit(eye, way, w) ?? 1) >= 0.99)).toBe(true);
	}
});

test('a room without changes or a free place still has the picture from above', () => {
	expect(viewsOf(plan, space, plan.pieces, [], () => ({ x: 0, y: 1 }), 0).map((v) => v.name)).not.toContain('front');
	const full = { ...shelf, x: 2, y: 1.5, w: 4, d: 3 };
	expect(viewsOf(plan, space, [full], [full], () => ({ x: 0, y: 1 }), 0).map((v) => v.name)).toEqual(['above']);
	expect(viewsOf(plan, space, [], [], () => ({ x: 0, y: 1 }), 0).map((v) => v.name)).toEqual(['above']);
});

test('the model names a look and a colour for each part, and an unknown view is an error', async () => {
	const folder = mkdtempSync(join(tmpdir(), 'sjel-model-'));
	try {
		const room = { flat: 'Demo flat', stamp: '2026-01-31_1830', layout: null, plan, space: { ...space, fronts: {} }, pieces: [...plan.pieces, shelf], tints: { i: '#7a4a2c' } };
		const order = { room, before: true, views: [], measured: { 'sofa-1': '#404244' }, colours: { 'table-1': { wood: '#d0d0d0' }, room: { door: '#a9774b' } } };
		const made = await model(order, folder);
		expect(made.files.map((f) => f.suffix)).toEqual(['', '-before']);
		expect(made.lights).toHaveLength(1);
		// Blender looks into the room from its window, which is at the far wall there.
		expect(made.lights[0]!.way[1]).toBeCloseTo(-1);
		const text = async (file: string) => {
			const bytes = Buffer.from(await Bun.file(file).arrayBuffer());
			const json = JSON.parse(bytes.subarray(20, 20 + bytes.readUInt32LE(12)).toString()) as { materials: { name: string }[] };
			return json.materials.map((m) => m.name).join('\n');
		};
		const [now, before] = [await text(made.files[0]!.file), await text(made.files[1]!.file)];
		expect(now).toContain('wood|n ');
		expect(now).toContain('cloth|sofa-1 cloth');
		expect(now).toContain('paint|table-1 wood');
		expect(now).toContain('wood|door');
		expect(before).not.toContain('|n ');
		await expect(model({ ...order, views: ['cellar'] }, folder)).rejects.toThrow('no view cellar');
	} finally {
		rmSync(folder, { recursive: true });
	}
});

test('only brown counts as wood', () => {
	expect(['#a98258', '#6f4c36', '#8b5535'].every(isWood)).toBe(true);
	expect(['#3b3c3e', '#f1eee8', '#2b6fa8', '#1d1b1a'].some(isWood)).toBe(false);
});
