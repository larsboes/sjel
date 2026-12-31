import { expect, test } from 'bun:test';
import type { ExploreLink, ExploreNode } from '../types.js';
import { AWAY, bodiesOf, fit, Follow, hit, inside, light, lineAt, LIT, PLAIN, step, weave, type Look } from './view.js';

const record = (id: string, kind = 'place'): ExploreNode => ({ id, kind, label: id, detail: '' });
const link = (from: string, to: string, more: Partial<ExploreLink> = {}): ExploreLink => ({ from, to, relation: 'stop', label: 'Stop', ...more });
const plain: Look = { selected: '', path: [], sources: 15 };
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

test('the ways from a tool lead instead of its neighbours, without what the filters hide', () => {
	const look = { ...plain, selected: 'port', ways: [['port', 'trip', 'film'], ['port', 'not drawn', 'alone']] };
	const far = light(web, look);
	expect([...far.nodes]).toEqual([LIT, LIT, AWAY, LIT, LIT]);
	expect([...far.lines]).toEqual([LIT, AWAY, LIT]);
	expect(far.focus).toEqual([1, 0, 3, 4]);
	expect(light(web, { ...look, shown: new Set(['trip', 'alone']) }).focus).toEqual([1, 4]);
	expect(light(web, { ...look, ways: [] }).focus).toEqual([1, 0]);
});

test('an arrangement moves the records and keeps their colours', () => {
	const own = weave(web.nodes, [], new Map([['port', { title: 'Shared tools', part: 'A' }]]));
	expect(bodiesOf(own).map((b) => [b.area, b.group]).slice(0, 2)).toEqual([['Trips', ''], ['Shared tools', 'A']]);
	expect(own.areas).toEqual(web.areas);
	expect([web.least, own.least]).toEqual([4, 1]);
});

test('the filters hide records and lines, but never the selection', () => {
	const some = new Set(['trip', 'film']);
	expect(shown({ shown: some })).toEqual(['trip', 'film']);
	expect(shown({ shown: some, selected: 'port' })).toEqual(['trip', 'port', 'film']);
	expect(light(web, { ...plain, shown: some, selected: 'trip' }).focus).toEqual([0, 3]);
	// Without what the app only worked out, the hill is no neighbour any more.
	const sure = light(web, { ...plain, sources: 1, selected: 'trip' });
	expect(sure.focus).toEqual([0, 1, 3]);
	expect([...sure.lines]).toEqual([LIT, AWAY, LIT]);
	expect([...light(web, { ...plain, sources: 1 }).lines]).toEqual([PLAIN, AWAY, PLAIN]);
});

test('a search dims the rest in its place, also with a selection', () => {
	const some = light(web, { ...plain, selected: 'trip', found: new Set(['hill', 'gone']) });
	expect([...some.nodes]).toEqual([AWAY, AWAY, PLAIN, AWAY, AWAY]);
	expect([...some.shown]).toEqual([1, 1, 1, 1, 1]);
	expect(some.focus).toEqual([]);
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
	expect(step(web, light(web, { ...plain, shown: new Set(['trip', 'film']) }), spots, 0, 'right')).toBe(-1);
	expect(step(web, all, spots.with(1, null as never), 0, 'right')).toBe(4);
});

test('a tap finds the record in front, with some slack, and prefers what leads', () => {
	const spots = [spot(100, 100, 50), spot(100, 100, 20), spot(140, 100), null, null];
	expect(hit(light(web, plain), spots, 102, 100, 5)).toBe(1);
	expect(hit(light(web, plain), spots, 152, 100, 5)).toBe(-1);
	expect(hit(light(web, plain), spots, 152, 100, 18)).toBe(2);
	expect(hit(light(web, { ...plain, selected: 'hill' }), spots, 102, 100, 5)).toBe(0);
});

test('only a lit line answers, and the line knows its links', () => {
	const spots = [spot(100, 100), spot(300, 100), spot(100, 300), spot(0, 0), spot(500, 500)];
	const chosen = light(web, { ...plain, selected: 'port' });
	expect(lineAt(web, chosen, spots, 200, 104, 7)).toBe(0);
	expect(lineAt(web, chosen, spots, 200, 120, 7)).toBe(-1);
	expect(lineAt(web, chosen, spots, 100, 200, 7)).toBe(-1);
	expect(lineAt(web, light(web, plain), spots, 200, 100, 7)).toBe(-1);
	expect(web.links[0]!.map((l) => l.from)).toEqual(['trip', 'port']);
});

test('a drawn area has what is inside, also when it bends', () => {
	const shape = [{ x: 0, y: 0 }, { x: 100, y: 0 }, { x: 100, y: 100 }, { x: 50, y: 20 }, { x: 0, y: 100 }];
	expect(inside(shape, { x: 10, y: 50 })).toBe(true);
	expect(inside(shape, { x: 50, y: 60 })).toBe(false);
	expect(inside(shape, { x: 150, y: 50 })).toBe(false);
	expect(inside([], { x: 0, y: 0 })).toBe(false);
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
	// The second place counts only when the first one has no room.
	const places = fit([label('b', 100, 100), label('a', 100, 105), label('a', 100, 130), label('a', 100, 160)], 9, space);
	expect(places.map((l) => [l.key, l.y])).toEqual([['b', 100], ['a', 130]]);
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
