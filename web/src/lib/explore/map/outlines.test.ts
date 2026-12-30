import { expect, test } from 'bun:test';
import land from 'world-atlas/countries-50m.json';
import { outlines } from './outlines.js';

const { features } = outlines(land as never);
test('no outline jumps across the world', () => {
	for (const { geometry } of features) {
		if (geometry.type !== 'MultiPolygon') continue;
		for (const ring of geometry.coordinates.flat())
			for (let i = 1; i < ring.length; i++) if (ring[i]![1]! > -89.9) expect(Math.abs(ring[i]![0]! - ring[i - 1]![0]!)).toBeLessThan(180);
	}
});
test('each country has one name', () => {
	const names = features.filter(({ geometry }) => geometry.type === 'Point').map(({ properties }) => properties!.name as string);
	expect(names.length).toBeGreaterThan(200);
	expect(names.filter((name) => name === 'Norway')).toHaveLength(1);
});
