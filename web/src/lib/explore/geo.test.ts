import { expect, test } from 'bun:test';
import { frame, markers } from './geo.js';
import { journey, suggestions } from './journey.js';

const a = { id: 'a', kind: 'place', label: 'East', detail: '', lat: 20, lon: 179.8 };
const b = { ...a, id: 'b', label: 'West', lon: -179.9 };
test('cluster nearby markers without moving a date-line trip across the globe', () => {
	const camera = frame([a, b], 380, 450);
	expect(camera.scale).toBeGreaterThan(100);
	const groups = markers([a, b], { ...camera, scale: 10 }, 380, 450, 'b');
	expect(groups).toHaveLength(1);
	expect(groups[0]?.members[0]?.id).toBe('b');
});
test('a repeated stop has two visits and an alternative never enters the itinerary', () => {
	const nodes = [a, b, { id: 't', kind: 'trip', label: 'Trip', start: '2025-01-02', detail: '' }];
	const stop = { from: 't', to: 'a', label: 'Stop', relation: 'stop' };
	const links = [
		{ ...stop, order: 1, day: '2025-01-02' },
		{ ...stop, order: 2, day: '2025-01-03' },
		{ ...stop, to: 'b', relation: 'alternative' }
	];
	expect(journey(nodes, links, 't', '', '', '').line.map((p) => p.order)).toEqual([1, 2]);
	expect(journey(nodes, links, 't', '', '', '2025-01-03').line.map((p) => p.order)).toEqual([2]);
	expect(journey(nodes, links, '', '', 'visit', '').places).toEqual([]);
});

test('a confirmed film shares the route of a single trip, never an inferred one', () => {
	const trip = { id: 'trip:a', kind: 'trip', label: 'Journey', detail: '' };
	const film = { id: 'film:a', kind: 'film', label: 'Film', detail: '' };
	const nodes = [a, b, trip, film];
	const links = [
		{ from: trip.id, to: a.id, label: 'First', relation: 'stop', order: 1 },
		{ from: film.id, to: b.id, label: 'Area', relation: 'footage' }
	];
	const link = { from: film.id, to: trip.id, label: 'Film of trip', relation: 'film' };
	expect(journey(nodes, [...links, { ...link, inferred: true }], film.id, '', '', '').places).toEqual([b]);
	for (const id of [trip.id, film.id]) {
		const map = journey(nodes, [...links, link], id, '', '', '');
		expect(map.places).toEqual([a, b]);
		expect(map.line.map((p) => p.point)).toEqual([a]);
	}
});

test('a possible trip is explained, and a conflicting date rules it out', () => {
	const film = { id: 'film:b', kind: 'film', label: 'East coast', start: '2025-03', detail: '' };
	const trip = { id: 'trip:a', kind: 'trip', label: 'East coast by rail', detail: '' };
	const links = [
		{ from: film.id, to: 'x', relation: 'footage', label: 'Area' },
		{ from: 'x', to: 'p', relation: 'near', label: 'Near' },
		{ from: trip.id, to: 'p', relation: 'stop', label: 'Stop' }
	];
	expect(suggestions(film, [trip], links)[0]?.reason).toBe('Similar title · Footage near a stop');
	expect(suggestions(film, [{ ...trip, start: '2024-03-10' }], links)).toEqual([]);
	expect(suggestions(trip, [film], [...links, { from: film.id, to: trip.id, relation: 'film', label: 'Linked' }])).toEqual([]);
});
