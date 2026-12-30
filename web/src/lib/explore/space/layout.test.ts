import { expect, test } from 'bun:test';
import { large } from '../../../../test/large.js';
import { graph } from '../../server/map/map.js';
import { settle, type Body } from './layout.js';

/** Three groups with links inside, and one link between each two of them. */
function groups(size: number): { bodies: Body[]; pairs: Uint32Array } {
	const bodies = Array.from({ length: size * 3 }, (_, i) => ({ id: `r${i}`, area: `area ${i % 3}`, group: '' }));
	const pairs = bodies.flatMap((_, i) => (i >= 3 ? [i - 3, i] : []));
	return { bodies, pairs: Uint32Array.from([...pairs, 0, 1, 1, 2]) };
}
const at = (places: Float32Array, i: number) => places.subarray(i * 3, i * 3 + 3);
const apart = (places: Float32Array, a: number, b: number) => Math.hypot(...[0, 1, 2].map((k) => at(places, a)[k]! - at(places, b)[k]!));

test('the same records always get the same places, in whatever order they come', () => {
	const { bodies, pairs } = groups(20);
	const first = settle(bodies, pairs);
	expect(settle(bodies, pairs)).toEqual(first);
	const count = bodies.length;
	const turned = settle([...bodies].reverse(), pairs.map((i) => count - 1 - i).reverse());
	for (let i = 0; i < count; i++) expect([...at(turned, count - 1 - i)]).toEqual([...at(first, i)]);
});

test('a group stays together, and no two records lie on each other', () => {
	const { bodies, pairs } = groups(20);
	const places = settle(bodies, pairs);
	let [inside, outside, nearest, pairsInside, pairsOutside] = [0, 0, Infinity, 0, 0];
	for (let a = 0; a < bodies.length; a++)
		for (let b = a + 1; b < bodies.length; b++) {
			const far = apart(places, a, b);
			nearest = Math.min(nearest, far);
			if (bodies[a]!.area === bodies[b]!.area) [inside, pairsInside] = [inside + far, pairsInside + 1];
			else [outside, pairsOutside] = [outside + far, pairsOutside + 1];
		}
	expect(nearest).toBeGreaterThan(4);
	expect(inside / pairsInside).toBeLessThan((outside / pairsOutside) * 0.7);
});

test('in the plane every record stays at the depth 0, and the same records get the same places', () => {
	const { bodies, pairs } = groups(20);
	const places = settle(bodies, pairs, true);
	expect(settle(bodies, pairs, true)).toEqual(places);
	expect(bodies.every((_, i) => at(places, i)[2] === 0)).toBe(true);
	let nearest = Infinity;
	for (let a = 0; a < bodies.length; a++) for (let b = a + 1; b < bodies.length; b++) nearest = Math.min(nearest, apart(places, a, b));
	expect(nearest).toBeGreaterThan(1.5);
	const heart = (area: number) => [0, 1].map((k) => bodies.reduce((sum, b, i) => sum + (b.area === `area ${area}` ? at(places, i)[k]! / 20 : 0), 0));
	const own = bodies.filter((_, i) => {
		const far = [0, 1, 2].map((area) => Math.hypot(...[0, 1].map((k) => at(places, i)[k]! - heart(area)[k]!)));
		return Math.min(...far) === far[i % 3];
	});
	expect(own.length).toBeGreaterThan(bodies.length * 0.95);
});

test('nothing, one record, and records with the same ID have a finite place', () => {
	expect(settle([], new Uint32Array())).toHaveLength(0);
	const one = { id: 'a', area: 'Trips', group: '' };
	for (const bodies of [[one], [one, one, one]]) expect([...settle(bodies, new Uint32Array())].every(Number.isFinite)).toBe(true);
});

test('a large graph stays in its bounds and is done in a few seconds', () => {
	const { nodes, edges } = graph(large(1300) as unknown as Parameters<typeof graph>[0]);
	const index = new Map(nodes.map((n, i) => [n.id, i]));
	const start = performance.now();
	const places = settle(nodes.map((n) => ({ id: n.id, area: n.kind, group: n.group })), Uint32Array.from(edges.flatMap((e) => [index.get(e.from)!, index.get(e.to)!])));
	expect(performance.now() - start).toBeLessThan(10_000);
	expect(nodes.length).toBeGreaterThan(1300);
	const reach = nodes.map((_, i) => Math.hypot(...at(places, i)));
	expect(Math.max(...reach)).toBeLessThan(900);
	expect(Math.max(...reach)).toBeGreaterThan(100);
}, 20_000);
