import { expect, test } from 'bun:test';
import { blankItem, blankOption, blankPlan, type TripView } from '#lib/trips/model.js';
import { mapPolicy, outlineOf, PointStore } from './google.js';
import { parsePoints } from './shapes.js';

const ID = 'ChIJ_invented-place-1';

test('coordinates of Google stay for less than 30 days', () => {
	const store = new PointStore();
	const day = 24 * 3600_000;
	store.put([{ id: ID, lat: 1, lon: 2 }], 0);
	expect(store.get([ID, 'other'], 28 * day)).toEqual([{ id: ID, lat: 1, lon: 2 }]);
	// Reading does not make them last longer.
	expect(store.get([ID], 29 * day)).toEqual([]);
	store.put(Array.from({ length: PointStore.MOST + 5 }, (_, i) => ({ id: `${i}`, lat: 0, lon: 0 })), 0);
	expect([store.get(['4'], 1).length, store.get(['5'], 1).length]).toEqual([0, 1]);
});

test('sent coordinates are checked', () => {
	expect(parsePoints({ points: [{ id: ID, lat: -90, lon: 180 }] })).toHaveLength(1);
	for (const point of [{ id: ID, lat: 91, lon: 0 }, { id: 'a b', lat: 0, lon: 0 }, { id: ID, lat: '1', lon: 0 }, { id: ID, lat: 1, lon: 0, name: 'Pier' }])
		expect(() => parsePoints({ points: [point] })).toThrow();
});

test('the map page gets no bookings, notes or prices', () => {
	const currency = { currency: 'EUR' };
	const plan = blankPlan({
		title: 'Trip', timezone: 'UTC', currency: 'EUR', notes: 'SECRET',
		days: [
			{ id: 'd', date: null, title: 'One', notes: 'SECRET', origin: null, items: [blankItem('hut', currency, { kind: 'stay', title: 'Hut', booking: 'SECRET', notes: 'SECRET', directions: 'SECRET', cost_minor: 424242, end_days: 1, google_place_id: ID }), blankItem('n', currency, { kind: 'note', title: 'SECRET' })] },
			{ id: 'e', date: null, title: '', notes: '', origin: null, items: [blankItem('m', currency, { place_id: 'p' })] }
		],
		shortlist: [blankOption('o', currency, { title: 'Boat', note: 'SECRET', price_minor: 424242 }), blankOption('x', currency, { title: 'SECRET', status: 'out' })]
	});
	const view = { id: 't', plan, revision: 1, locked: null, places: { p: { id: 'p', name: 'Museum', kind: '', lat: 1, lon: 2 } } } as unknown as TripView;
	const outline = outlineOf(view);
	expect(JSON.stringify(outline)).not.toMatch(/SECRET|424242/);
	expect(outline.stops.map((s) => [s.name, s.google, s.own])).toEqual([['Hut', ID, null], ['Museum', null, { lat: 1, lon: 2 }]]);
	expect(outline.days.map((d) => d.stays)).toEqual([[], ['hut']]);
	expect(outline.ideas.map((s) => s.name)).toEqual(['Boat']);
});

test('only the listed parts of the policy get wider', () => {
	const strict = "default-src 'none'; script-src 'self' 'nonce-abc'; style-src 'self'; frame-ancestors 'none'; base-uri 'none'";
	const parts = mapPolicy(strict).split('; ');
	expect(parts).toContain("script-src 'self' 'nonce-abc' 'strict-dynamic' 'unsafe-eval' blob:");
	for (const same of ["default-src 'none'", "frame-ancestors 'none'", "base-uri 'none'"]) expect(parts).toContain(same);
	expect(mapPolicy(strict)).not.toContain('unsafe-inline');
	expect(mapPolicy("script-src 'self'")).toBe("script-src 'self'");
});
