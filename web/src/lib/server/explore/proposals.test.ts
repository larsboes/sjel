import type { ExploreLink, ExploreNode } from '#lib/explore/types.js';
import { geography } from './geography.js';
import { expect, test } from 'bun:test';
import { proposals } from './proposals.js';

test('a possible trip is explained, and a conflicting date rules it out', () => {
	const film = { id: 'film:b', kind: 'film', label: 'East coast', start: '2025-03', detail: '' };
	const trip = { id: 'trip:a', kind: 'trip', label: 'East coast by rail', detail: '' };
	const links: ExploreLink[] = [
		{ from: film.id, to: 'x', relation: 'footage', label: 'Area' },
		{ from: 'x', to: 'p', relation: 'near', label: 'Near' },
		{ from: trip.id, to: 'p', relation: 'stop', label: 'Stop' }
	];
	expect(proposals([film, trip], links)[0]?.reason).toBe('Similar title · Film area near a stop');
	expect(proposals([film, { ...trip, start: '2024-03-10' }], links)).toEqual([]);
	expect(proposals([trip, film], [...links, { from: film.id, to: trip.id, relation: 'film', label: 'Linked' }])).toEqual([]);
});

test('sample trips, cancelled trips and duplicate place names stay out of automatic suggestions', () => {
	const film = { id: 'film:f', kind: 'film', label: 'Old Port', detail: '', start: '2030-07' };
	const trip = { ...film, id: 'trip:t', kind: 'trip' };
	const place = { ...film, id: 'place:a', kind: 'place' };
	expect(
		proposals(
			[film, { ...trip, sample: true }, { ...trip, id: 'trip:b', status: 'cancelled' }, place, { ...place, id: 'place:b' }],
			[]
		)
	).toEqual([]);
});

test('area matches explain the link without making a visit or exposing notes', () => {
	const trip = { id: 'trip:a', kind: 'trip', label: 'Old Port', detail: '' };
	const place = { ...trip, kind: 'place', id: 'place:b', label: 'Stone Arch', lat: 20, lon: 12 };
	const area = { ...place, kind: 'footage', id: 'footage:a', lon: 12.01 };
	const nodes = new Map<string, ExploreNode>([trip, place, area].map(n => [n.id, n]));
	const edges: ExploreLink[] = [];
	const records = new Map([[trip.id, { names: [], notes: ['private: stop at Stone Arch'] }]]);
	geography(nodes, edges, records, [
		{ id: 'one', name: 'Old Port', level: 'city', country: 'ZZ', terms: ['old port'], lat: 20, lon: 12 },
		{ id: 'two', name: 'Port', level: 'city', country: 'YY', terms: ['port'], lat: 2, lon: 14 }
	]);
	expect(edges.map(e => e.relation).sort()).toEqual(['destination', 'mentions', 'near', 'nearCity']);
	expect(nodes.has('destination:two')).toBe(false);
	expect(JSON.stringify(edges)).not.toContain('private');
});
