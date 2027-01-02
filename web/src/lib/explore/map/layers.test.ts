import { expect, test } from 'bun:test';
import type { ExploreLink, ExploreNode } from '../types.js';
import { bow, focusOn, isSure, routeOf } from './connect.js';
import { contentOf, drawn, GROUPS, layerOf, layers, usual, worldOf, yearsOf } from './layers.js';
import { boxOf, core } from './overlay.js';
import { graphHref, mapHref, readLens, readView, writeView } from './view.js';

const TODAY = '2030-06-01';
const node = (id: string, more: Partial<ExploreNode> = {}): ExploreNode => ({ id, kind: id.split(':')[0]!, label: id, detail: '', href: '/', ...more }) as ExploreNode;
const link = (from: string, relation: string, to: string, more: Partial<ExploreLink> = {}): ExploreLink => ({ from, to, relation, label: relation, ...more }) as ExploreLink;
const nodes = [
	node('trip:past', { start: '2028-12-30', end: '2029-01-02' }),
	node('trip:next', { start: '2030-08-01' }),
	node('trip:off', { start: '2029-05-01', status: 'cancelled' }),
	node('place:a', { lat: 10, lon: 10 }), node('place:b', { lat: 11, lon: 12 }), node('place:lost'), node('place:c', { lat: 12, lon: 15 }),
	node('place:hut', { lat: 20, lon: 20, use: 'stay' }),
	node('footage:1', { lat: 10.1, lon: 10.1 }), node('film:f', { start: '2029-01' }),
	node('event:go', { start: '2030-07-01', status: 'go', lat: 1, lon: 1 }), node('event:new', { start: '2030-07-02', status: '', lat: 2, lon: 2 }),
	node('person:h', { status: 'yes', lat: 50, lon: 5 })
];
const links = [
	link('trip:past', 'stop', 'place:a', { order: 1 }), link('trip:past', 'stop', 'place:b', { order: 2 }), link('trip:past', 'stop', 'place:lost', { order: 3 }),
	link('trip:past', 'stop', 'place:c', { order: 4 }), link('trip:past', 'visit', 'place:a'), link('film:f', 'footage', 'footage:1'),
	link('trip:past', 'film', 'film:f'), link('trip:next', 'stop', 'place:c', { order: 1 })
];
const world = worldOf(nodes, links, TODAY);
const ids = (id: Parameters<typeof layerOf>[0], year = '') => contentOf(layerOf(id), world, year).records.map((record) => record.id);

test('each layer is complete, has its own name and belongs to a question', () => {
	expect(new Set(layers.map((layer) => layer.id)).size).toBe(layers.length);
	expect(new Set(layers.map((layer) => layer.label)).size).toBe(layers.length);
	const groups = new Set<string>(GROUPS.map((group) => group.id));
	for (const layer of layers) {
		expect(groups.has(layer.group)).toBe(true);
		expect(layer.colour.every((colour) => /^#[0-9a-f]{6}$/.test(colour))).toBe(true);
		expect(layer.icon).toStartWith('M');
	}
	for (const group of groups) expect(layers.some((layer) => layer.group === group)).toBe(true);
});
test('people and events that are out start hidden', () => {
	for (const layer of layers) if (layer.source === 'people') expect(layer.on).toBe(false);
	expect(usual().has('not')).toBe(false);
	expect(usual().has('maybe')).toBe(true);
});
test('a record goes to the layer that answers its question', () => {
	expect(ids('trips')).toEqual(['trip:past']);
	expect(ids('plans')).toEqual(['trip:next']);
	expect(ids('visits')).toEqual(['place:a']);
	expect(ids('stays')).toEqual(['place:hut']);
	expect(ids('places')).not.toContain('place:hut');
	expect(ids('go')).toEqual(['event:go']);
	expect(ids('maybe')).toEqual(['event:new']);
	expect(contentOf(layerOf('places'), world).missing.map((one) => one.id)).toEqual(['place:lost']);
});
test('a year holds each trip that touches it, and never hides a place without days', () => {
	expect(ids('trips', '2028')).toEqual(['trip:past']);
	expect(ids('trips', '2029')).toEqual(['trip:past']);
	expect(ids('trips', '2027')).toEqual([]);
	expect(ids('places', '2027')).toEqual(ids('places'));
	expect(yearsOf(world)).toEqual(['2030', '2029', '2028']);
});
test('a place in several layers is drawn once', () => {
	const marks = drawn(layers.map((layer) => contentOf(layer, world)));
	expect(marks.filter((mark) => mark.point.id === 'place:a').map((mark) => mark.layer.id)).toEqual(['visits']);
	expect(marks.find((mark) => mark.point.id === 'footage:1')?.look).toBe('dashed');
});
test('the way is not sure across a stop without a position', () => {
	expect(routeOf(world, 'trip:past').map(({ from, to, sure }) => [from.id, to.id, sure])).toEqual([['place:a', 'place:b', true], ['place:b', 'place:c', false]]);
});
test('a chosen record brings its places, lines and the ones without a position', () => {
	const focus = focusOn(world, 'trip:past');
	expect(focus.order.get('place:c')).toEqual([4]);
	expect(focus.points.has('footage:1')).toBe(true);
	expect(focus.missing.map((one) => one.id)).toEqual(['place:lost']);
	expect(isSure(link('trip:past', 'film', 'film:f'))).toBe(true);
	expect(isSure(link('trip:past', 'film', 'film:f', { inferred: true }))).toBe(false);
	expect(focusOn(world, 'nothing').points.size).toBe(0);
});
test('lines and views cross the date line on the short side', () => {
	const west = node('place:w', { lat: 0, lon: 179 }) as never, east = node('place:e', { lat: 0, lon: -179 }) as never;
	expect(bow({ from: west, to: east, sure: true }).at(-1)![0]).toBeCloseTo(181);
	const box = boxOf([{ lat: 0, lon: 179 }, { lat: 0, lon: -179 }])!;
	expect(box[2] - box[0]).toBeCloseTo(2);
	expect(boxOf([{ lat: 48.39, lon: -4.49 }])).toEqual([-4.49, 48.39, -4.49, 48.39]);
	const near = Array.from({ length: 30 }, (_, i) => ({ lat: 40 + i / 10, lon: 10 + i / 10 }));
	expect(core([...near, { lat: -60, lon: -150 }]).some((point) => point.lat < 0)).toBe(false);
});
test('the address keeps the view and never a person', () => {
	const view = { camera: { lat: 46.12345, lon: 13.5, zoom: 9 }, on: new Set([...usual(), 'hosts' as const]), at: 'trip:past', year: '2029' };
	const written = writeView(view);
	expect(written).toBe('?c=46.123,13.500,9.0&at=trip:past&year=2029');
	expect(readView(new URLSearchParams(written))).toEqual({ camera: { lat: 46.123, lon: 13.5, zoom: 9 }, on: usual(), at: 'trip:past', year: '2029', mode: 'timeline', day: '' });
	expect(writeView({ on: new Set(['hosts']), at: 'person:h', year: '' })).toBe('?layers=none');
	const asked = readView(new URLSearchParams('layers=hosts,places&at=person:h&c=900,1,2&year=x'));
	expect(asked).toEqual({ camera: undefined, on: new Set(['places']), at: '', year: '', mode: 'all', day: '' });
	const trip = { on: usual(), at: 'trip:past', year: '', mode: 'trips' as const, day: '2029-05-02' };
	expect(writeView(trip)).toBe('?mode=trips&at=trip:past&day=2029-05-02');
	expect(readView(new URLSearchParams(writeView(trip)))).toEqual({ camera: undefined, ...trip });
	// Only the timeline shows its year, so nothing hides records by a year that the page does not name.
	expect(readView(new URLSearchParams('mode=all&year=2029'))).toMatchObject({ mode: 'all', year: '' });
	expect(readView(new URLSearchParams('mode=x&at=person:h&day=2029-05-02'))).toMatchObject({ mode: 'all', day: '' });
	expect(mapHref('circle:x')).toBe('/explore/map');
	expect(mapHref('place:a')).toBe('/explore/map?at=place:a');
	expect(mapHref('place:a', { scope: 'All', q: 'tokyo' })).toBe('/explore/map?at=place:a&scope=all&q=tokyo');
	expect(readLens(new URLSearchParams('scope=all&q=tokyo'))).toEqual({ scope: 'all', q: 'tokyo' });
	expect(graphHref('place:a', { scope: 'all', q: 'tokyo' })).toBe('/explore?at=place:a&scope=all&q=tokyo');
	expect(graphHref('person:p1', { scope: 'life', q: '' })).toBe('/explore?view=graph&scope=life');
});
test('a section stays the same text when it opens again, also where the number of digits changes', () => {
	for (let zoom = 0; zoom <= 22; zoom += 0.013) {
		const text = writeView({ camera: { lat: 60.6049, lon: 6.3951, zoom }, on: usual(), at: '', year: '' });
		expect(writeView(readView(new URLSearchParams(text)))).toBe(text);
	}
});
