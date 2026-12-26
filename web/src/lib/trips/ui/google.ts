/**
 * The only code that talks to Google, and only on the map page. The types cover what it uses. Each call asks for
 * the cheapest fields: a map load, autocomplete requests with one token for each search, `location` of a place,
 * and a route without live traffic and with at most ten stops between its ends.
 */
export type Spot = { lat: number; lng: number };
type LatLng = { lat(): number; lng(): number };
export type GoogleMap = { fitBounds(bounds: unknown, padding?: number): void; setCenter(spot: Spot): void; setZoom(zoom: number): void; panTo(spot: Spot): void };
export type Marker = HTMLElement & { map: GoogleMap | null; zIndex: number | null };
type Line = { setMap(map: GoogleMap | null): void };
type GooglePlace = { id: string; location?: LatLng | null; fetchFields(request: { fields: string[] }): Promise<unknown> };
type Prediction = { placeId: string; mainText: { text: string } | null; secondaryText: { text: string } | null; text: { text: string }; toPlace(): GooglePlace };
type Leg = { durationMillis: number | null; distanceMeters: number };
type RouteAnswer = { legs?: Leg[]; warnings?: string[]; createPolylines(): Line[] };
type Libraries = {
	core: { LatLngBounds: new () => { extend(spot: Spot): void } };
	maps: { Map: new (element: HTMLElement, options: object) => GoogleMap };
	marker: { AdvancedMarkerElement: new (options: object) => Marker };
	places: {
		Place: new (options: { id: string }) => GooglePlace;
		AutocompleteSessionToken: new () => object;
		AutocompleteSuggestion: { fetchAutocompleteSuggestions(request: object): Promise<{ suggestions: { placePrediction: Prediction | null }[] }> };
	};
	routes: { Route: { computeRoutes(request: object): Promise<{ routes?: RouteAnswer[] }> } };
};
export type Google = { importLibrary<N extends keyof Libraries>(name: N): Promise<Libraries[N]> };

const SCRIPT = 'https://maps.googleapis.com/maps/api/js';
type Globals = { google?: { maps: Google }; gm_authFailure?: () => void; sjelMapReady?: () => void };

/** Loads Google's script once for this page. `onrefused` runs when Google does not accept the key, also later. */
export function loadGoogle(browserKey: string, onrefused: () => void): Promise<Google> {
	const globals = globalThis as unknown as Globals;
	globals.gm_authFailure = onrefused;
	if (globals.google) return Promise.resolve(globals.google.maps);
	return new Promise((resolve, reject) => {
		// Google puts the nonce of the first script and the first style on the elements that it adds.
		// It must be an attribute: a selector does not find the property.
		const nonce = document.querySelector<HTMLScriptElement>('script[nonce]')?.nonce ?? '';
		const style = document.createElement('style');
		style.setAttribute('nonce', nonce);
		document.head.prepend(style);
		const script = document.createElement('script');
		script.setAttribute('nonce', nonce);
		script.async = true;
		script.src = `${SCRIPT}?${new URLSearchParams({ key: browserKey, v: 'quarterly', loading: 'async', callback: 'sjelMapReady', auth_referrer_policy: 'origin' })}`;
		const timer = setTimeout(() => reject(new Error('timeout')), 20_000);
		globals.sjelMapReady = () => {
			clearTimeout(timer);
			resolve(globals.google!.maps);
		};
		script.onerror = () => {
			clearTimeout(timer);
			script.remove();
			reject(new Error('no script'));
		};
		document.head.append(script);
	});
}

export type Found = { id: string; name: string; where: string };
/** One search: any number of requests while typing, then one place. Google bills it as one session. */
export class PlaceSearch {
	#google: Google;
	#token: object | undefined;
	#found = new Map<string, Prediction>();
	/** Shorter texts find nothing useful, and each request counts. */
	static readonly LEAST = 3;
	constructor(google: Google) {
		this.#google = google;
	}
	async suggest(text: string, near: Spot | undefined): Promise<Found[]> {
		if (text.trim().length < PlaceSearch.LEAST) return [];
		const { AutocompleteSuggestion, AutocompleteSessionToken } = await this.#google.importLibrary('places');
		this.#token ??= new AutocompleteSessionToken();
		const { suggestions } = await AutocompleteSuggestion.fetchAutocompleteSuggestions({
			input: text.trim(),
			sessionToken: this.#token,
			...(near && { locationBias: { center: near, radius: 50_000 } })
		});
		const all = suggestions.flatMap((s) => s.placePrediction ?? []);
		for (const p of all) this.#found.set(p.placeId, p);
		return all.map((p) => ({ id: p.placeId, name: p.mainText?.text ?? p.text.text, where: p.secondaryText?.text ?? '' }));
	}
	/** Ends the session. The next search gets a new token. */
	async choose(id: string): Promise<Spot> {
		const place = this.#found.get(id)!.toPlace();
		this.#token = undefined;
		return locate(place);
	}
}
async function locate(place: GooglePlace): Promise<Spot> {
	await place.fetchFields({ fields: ['location'] });
	if (!place.location) throw new Error('no location');
	return { lat: place.location.lat(), lng: place.location.lng() };
}
/** Coordinates of stored place IDs. One that Google does not answer is left out. */
export async function locateAll(google: Google, ids: string[]): Promise<Map<string, Spot>> {
	const { Place } = await google.importLibrary('places');
	const spots = new Map<string, Spot>();
	const rest = [...new Set(ids)];
	const work = async () => {
		for (let id = rest.shift(); id !== undefined; id = rest.shift())
			try {
				spots.set(id, await locate(new Place({ id })));
			} catch {
				// The page names the entries that have no pin.
			}
	};
	await Promise.all([work(), work(), work(), work()]);
	return spots;
}

export const WAYS = { WALKING: 'On foot', DRIVING: 'By car', BICYCLING: 'By bike' } as const;
export type Way = keyof typeof WAYS;
export type Travel = { legs: { ms: number | null; metres: number }[]; warnings: string[]; lines: Line[] };
/** A request with more stops between its ends is in a more expensive tier. */
const BETWEEN = 10;
export async function travel(google: Google, stops: Spot[], way: Way): Promise<Travel> {
	const { Route } = await google.importLibrary('routes');
	const result: Travel = { legs: [], warnings: [], lines: [] };
	for (let from = 0; from < stops.length - 1; from += BETWEEN + 1) {
		const part = stops.slice(from, from + BETWEEN + 2);
		const { routes } = await Route.computeRoutes({
			origin: part[0],
			destination: part.at(-1),
			intermediates: part.slice(1, -1).map((location) => ({ location })),
			travelMode: way,
			fields: ['path', 'legs', 'warnings']
		});
		const route = routes?.[0];
		if (!route || route.legs?.length !== part.length - 1) throw new Error('no route');
		result.legs.push(...route.legs.map((l) => ({ ms: l.durationMillis, metres: l.distanceMeters })));
		result.warnings.push(...(route.warnings ?? []));
		result.lines.push(...route.createPolylines());
	}
	result.warnings = [...new Set(result.warnings)];
	return result;
}
export const formatDistance = (metres: number) =>
	metres < 950 ? `${Math.round(metres / 10) * 10} m` : `${(metres / 1000).toLocaleString('en-GB', { maximumFractionDigits: metres < 9950 ? 1 : 0 })} km`;
