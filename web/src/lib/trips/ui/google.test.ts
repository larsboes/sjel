import { expect, test } from 'bun:test';
import { formatDistance, locateAll, PlaceSearch, travel, type Google } from './google.js';

/** Stands in for Google, and notes what it was asked. No test sends a request. */
function fake() {
	const calls: { name: string; request: Record<string, unknown> }[] = [];
	class Place {
		location: { lat(): number; lng(): number } | null = null;
		id: string;
		constructor({ id }: { id: string }) {
			this.id = id;
		}
		async fetchFields(request: { fields: string[] }) {
			calls.push({ name: 'details', request: { id: this.id, ...request } });
			if (this.id === 'gone') throw new Error('NOT_FOUND');
			this.location = { lat: () => 1, lng: () => 2 };
		}
	}
	class AutocompleteSessionToken {}
	const libraries = {
		places: {
			Place,
			AutocompleteSessionToken,
			AutocompleteSuggestion: {
				fetchAutocompleteSuggestions: async (request: Record<string, unknown>) => {
					calls.push({ name: 'autocomplete', request });
					return { suggestions: [{ placePrediction: { placeId: 'pier', mainText: { text: 'Pier' }, secondaryText: null, text: { text: 'Pier' }, toPlace: () => new Place({ id: 'pier' }) } }, { placePrediction: null }] };
				}
			}
		},
		routes: {
			Route: {
				computeRoutes: async (request: Record<string, unknown>) => {
					calls.push({ name: 'route', request });
					const legs = Array.from({ length: (request.intermediates as unknown[]).length + 1 }, () => ({ durationMillis: 60_000, distanceMeters: 100 }));
					return { routes: [{ legs, warnings: ['Take care'], createPolylines: () => [{ setMap() {} }] }] };
				}
			}
		}
	};
	return { calls, google: { importLibrary: async (name: keyof typeof libraries) => libraries[name] } as unknown as Google };
}

test('a search is one session that asks only for the position', async () => {
	const { calls, google } = fake();
	const search = new PlaceSearch(google);
	expect(await search.suggest('pi', undefined)).toEqual([]);
	expect(calls).toEqual([]);
	await search.suggest('pie', undefined);
	expect(await search.suggest('pier', { lat: 1, lng: 1 })).toEqual([{ id: 'pier', name: 'Pier', where: '' }]);
	expect(await search.choose('pier')).toEqual({ lat: 1, lng: 2 });
	await search.suggest('harbour', undefined);
	const tokens = calls.filter((c) => c.name === 'autocomplete').map((c) => c.request.sessionToken);
	expect([tokens[0] === tokens[1], tokens[1] === tokens[2]]).toEqual([true, false]);
	expect(calls.find((c) => c.name === 'details')!.request).toEqual({ id: 'pier', fields: ['location'] });
});

test('a place that Google does not know does not stop the others', async () => {
	const { calls, google } = fake();
	const spots = await locateAll(google, ['a', 'gone', 'b', 'a']);
	expect([...spots.keys()].sort()).toEqual(['a', 'b']);
	expect(calls).toHaveLength(3);
});

test('a route stays in the cheapest tier', async () => {
	const { calls, google } = fake();
	const stops = Array.from({ length: 14 }, (_, lat) => ({ lat, lng: 0 }));
	const { legs, warnings, lines } = await travel(google, stops, 'DRIVING');
	expect([legs.length, warnings, lines.length]).toEqual([13, ['Take care'], 2]);
	expect(calls.map((c) => (c.request.intermediates as unknown[]).length)).toEqual([10, 1]);
	// The second part starts where the first one ends.
	expect(calls[0]!.request.destination).toEqual(calls[1]!.request.origin);
	for (const { request } of calls) {
		expect(request.fields).toEqual(['path', 'legs', 'warnings']);
		expect(Object.keys(request)).not.toContain('routingPreference');
	}
	expect([formatDistance(114), formatDistance(1260), formatDistance(12_400)]).toEqual(['110 m', '1.3 km', '12 km']);
});
