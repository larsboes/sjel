import { expect, test } from 'bun:test';
import { focusOn, orderedStopsOf, routeOf, tripDaysOf } from './connect.js';
import { worldOf } from './layers.js';
import type { ExploreLink, ExploreNode } from '../types.js';

const nodes: ExploreNode[] = [
	{ id: 'trip:alps', kind: 'trip', label: 'Alps', detail: '' },
	{ id: 'place:a', kind: 'place', label: 'Zurich', detail: '', lat: 47.37, lon: 8.54 },
	{ id: 'place:b', kind: 'place', label: 'Zermatt', detail: '', lat: 46.02, lon: 7.75 },
	{ id: 'place:c', kind: 'place', label: 'Milan', detail: '', lat: 45.46, lon: 9.19 }
];

const links: ExploreLink[] = [
	{ from: 'trip:alps', to: 'place:a', relation: 'stop', label: 'Stop 1', order: 1, day: '2027-07-01' },
	{ from: 'trip:alps', to: 'place:b', relation: 'stop', label: 'Stop 2', order: 2, day: '2027-07-01' },
	{ from: 'trip:alps', to: 'place:c', relation: 'stop', label: 'Stop 3', order: 3, day: '2027-07-02' }
];

const world = worldOf(nodes, links, '2027-07-01');

test('tripDaysOf groups dated stops chronologically', () => {
	expect(tripDaysOf(world, 'trip:alps')).toEqual([
		{ day: '2027-07-01', count: 2 },
		{ day: '2027-07-02', count: 1 }
	]);
});

test('orderedStopsOf and focusOn filter cleanly to one day', () => {
	expect(orderedStopsOf(world, 'trip:alps', '2027-07-01').map((s) => s.label)).toEqual(['Zurich', 'Zermatt']);
	const dayOne = focusOn(world, 'trip:alps', [], '2027-07-01');
	expect([...dayOne.points.keys()]).toEqual(['place:a', 'place:b']);
	expect(dayOne.routes).toHaveLength(1);
});

test('a stop without a position makes the line over it unsure, also within one day', () => {
	const open = worldOf(nodes.map((node) => (node.id === 'place:b' ? { ...node, lat: undefined, lon: undefined } : node)), links.map((link) => ({ ...link, day: '2027-07-01' })), '2027-07-01');
	expect(routeOf(open, 'trip:alps', '2027-07-01').map(({ sure }) => sure)).toEqual([false]);
	expect(routeOf(world, 'trip:alps', '2027-07-01').map(({ sure }) => sure)).toEqual([true]);
});
