import { expect, test } from 'bun:test';
import { frame, markers } from './geo.js';
import { journey } from './journey.js';
import type { ExploreLink } from './types.js';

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
	const stop: ExploreLink = { from: 't', to: 'a', label: 'Stop', relation: 'stop' };
	const links: ExploreLink[] = [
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
	const links: ExploreLink[] = [
		{ from: trip.id, to: a.id, label: 'First', relation: 'stop', order: 1 },
		{ from: film.id, to: b.id, label: 'Area', relation: 'footage' }
	];
	const link: ExploreLink = { from: film.id, to: trip.id, label: 'Film of trip', relation: 'film' };
	expect(journey(nodes, [...links, { ...link, inferred: true }], film.id, '', '', '').places).toEqual([b]);
	for (const id of [trip.id, film.id]) {
		const map = journey(nodes, [...links, link], id, '', '', '');
		expect(map.places).toEqual([a, b]);
		expect(map.line.map((p) => p.point)).toEqual([a]);
	}
});

test('named destinations fill gaps without adding a scheduled stop', () => {
	const trip = { id: 'trip:a', kind: 'trip', label: 'East', detail: '' };
	const dest = { ...a, kind: 'destination' };
	const nodes = [dest, b, trip];
	const links: ExploreLink[] = [{ from: trip.id, to: a.id, label: 'Named', relation: 'destination' }];
	const show = (layer: string) => journey(nodes, links, trip.id, '', layer, '');
	expect(show('').places).toEqual([dest]);
	expect(show('').line).toEqual([]);
	links.push({ from: trip.id, to: b.id, label: 'Scheduled', relation: 'stop' });
	expect(show('').places).toEqual([b]);
	expect(show('destination').places).toEqual([dest]);
});
