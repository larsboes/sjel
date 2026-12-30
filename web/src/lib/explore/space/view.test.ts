import { expect, test } from 'bun:test';
import type { ExploreLink, ExploreNode } from '../types.js';
import { AWAY, fit, Follow, hit, light, LIT, PLAIN, step, weave, type Look } from './view.js';

const record = (id: string, kind = 'place'): ExploreNode => ({ id, kind, label: id, detail: '' });
const link = (from: string, to: string, more: Partial<ExploreLink> = {}): ExploreLink => ({ from, to, relation: 'stop', label: 'Stop', ...more });
const plain: Look = { selected: '', path: [], hidden: new Set(), linkedOnly: false };
const web = weave(
	[record('trip', 'trip'), record('port'), record('hill'), record('film', 'film'), record('alone')],
	[link('trip', 'port'), link('port', 'trip'), link('trip', 'hill', { inferred: true }), link('film', 'trip'), link('port', 'port'), link('port', 'missing')]
);
const shown = (look: Partial<Look>) => web.nodes.filter((_, i) => light(web, { ...plain, ...look }).shown[i]).map((n) => n.id);

test('each linked pair gets one line, and a guess is loose', () => {
	expect(web.pairs).toHaveLength(6);
	expect([...web.loose]).toEqual([0, 1, 0]);
	expect(web.around[0]!.map((n) => web.nodes[n.node]!.id)).toEqual(['port', 'hill', 'film']);
	expect(web.around[4]).toEqual([]);
});

test('a selection lights its neighbours and the rest recedes', () => {
	const none = light(web, plain);
	expect([...none.nodes]).toEqual([PLAIN, PLAIN, PLAIN, PLAIN, PLAIN]);
	expect(none.focus).toEqual([]);
	const port = light(web, { ...plain, selected: 'port' });
	expect([...port.nodes]).toEqual([LIT, LIT, AWAY, AWAY, AWAY]);
	expect([...port.lines]).toEqual([LIT, AWAY, AWAY]);
	expect(port.focus).toEqual([1, 0]);
});

test('a path lights only its own records and lines', () => {
	const way = light(web, { ...plain, selected: 'port', path: ['port', 'trip', 'film'] });
	expect([...way.nodes]).toEqual([LIT, LIT, AWAY, LIT, AWAY]);
	expect([...way.lines]).toEqual([LIT, AWAY, LIT]);
	expect(way.focus).toEqual([1, 0, 3]);
});

test('the filters hide kinds and what has no visible link, but never the selection', () => {
	expect(shown({ hidden: new Set(['Places']) })).toEqual(['trip', 'film']);
	expect(shown({ linkedOnly: true })).toEqual(['trip', 'port', 'hill', 'film']);
	expect(shown({ linkedOnly: true, hidden: new Set(['Trips']) })).toEqual([]);
	expect(shown({ selected: 'port', hidden: new Set(['Places']) })).toEqual(['trip', 'port', 'film']);
});

const spot = (x: number, y: number, far = 100) => ({ x, y, r: 5, far });
test('an arrow key follows a link first, then goes to any record, and stays when there is none', () => {
	const spots = [spot(200, 200), spot(400, 200), spot(200, 400), spot(0, 200), spot(260, 200)];
	const all = light(web, plain);
	expect(step(web, all, spots, 0, 'right')).toBe(1);
	expect(step(web, all, spots, 0, 'down')).toBe(2);
	expect(step(web, all, spots, 0, 'left')).toBe(3);
	expect(step(web, all, spots, 0, 'up')).toBe(-1);
	expect(step(web, all, spots, 4, 'right')).toBe(1);
	expect(step(web, light(web, { ...plain, hidden: new Set(['Places']) }), spots, 0, 'right')).toBe(-1);
	expect(step(web, all, spots.with(1, null as never), 0, 'right')).toBe(4);
});

test('a tap finds the record in front, with some slack, and prefers what leads', () => {
	const spots = [spot(100, 100, 50), spot(100, 100, 20), spot(140, 100), null, null];
	expect(hit(light(web, plain), spots, 102, 100, 5)).toBe(1);
	expect(hit(light(web, plain), spots, 152, 100, 5)).toBe(-1);
	expect(hit(light(web, plain), spots, 152, 100, 18)).toBe(2);
	expect(hit(light(web, { ...plain, selected: 'hill' }), spots, 102, 100, 5)).toBe(0);
});

test('labels keep apart, inside the picture and off the large records', () => {
	const label = (key: string, x: number, y: number) => ({ key, x, y, w: 80, h: 20 });
	const space = { left: 0, right: 400, bottom: 300 };
	const keys = (...rest: [number, ReturnType<typeof label>[]?]) =>
		fit([label('a', 100, 100), label('b', 120, 110), label('c', 300, 100), label('d', 10, 200), label('e', 100, 290)], rest[0], space, rest[1]).map((l) => l.key);
	expect(keys(9)).toEqual(['a', 'c']);
	expect(keys(1)).toEqual(['a']);
	expect(keys(9, [label('x', 300, 110)])).toEqual(['a']);
	expect(keys(9, [label('c', 300, 110)])).toEqual(['a', 'c']);
	expect(fit([{ ...label('a', 100, 100), leads: true }], 9, space, [label('x', 100, 100)])).toHaveLength(1);
});

test('the camera arrives without going past its goal, and can turn on the way', () => {
	const eye = new Follow(0);
	eye.goal = 100;
	let most = 0;
	for (let i = 0; i < 20; i++) eye.step(1 / 60, 0.6), (most = Math.max(most, eye.now));
	expect(eye.now).toBeGreaterThan(20);
	expect(eye.rests(0.01)).toBe(false);
	const before = eye.now;
	eye.goal = 0;
	eye.step(1 / 60, 0.6);
	expect(Math.abs(eye.now - before)).toBeLessThan(6);
	for (let i = 0; i < 300; i++) eye.step(1 / 60, 0.6);
	expect(eye.rests(0.01)).toBe(true);
	expect([eye.now, eye.speed]).toEqual([0, 0]);
	expect(most).toBeLessThan(100);
});
