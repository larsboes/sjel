import type * as GeoJSON from 'geojson';
import type { ExpressionSpecification, LayerSpecification, StyleSpecification, SymbolLayerSpecification } from 'maplibre-gl';
import { wrap, type Point } from '../geo.js';
import { BOLD, MEDIUM } from './basemap.js';
import { bow, type Focus, type Line } from './connect.js';
import { layers, type Drawn, type LayerId, type Look } from './layers.js';

/** The records over the ground, as sources and layers of MapLibre. */
export type Route = Line & { colour: string };
type Features = GeoJSON.FeatureCollection;
const collection = (features: GeoJSON.Feature[]): Features => ({ type: 'FeatureCollection', features });
const EMPTY = collection([]);

export type MarkProperties = { id: string; opens: string; label: string; layer: LayerId; look: Look; sign: string };
/** The name of a picture says what is on it, so `signs.ts` can draw it when the map asks for it. */
export const signName = (layer: LayerId, look: Look, chosen = false, number = '') => ['mark', layer, look, chosen ? 'chosen' : '', number].join('|');
const feature = (mark: Drawn, chosen = false, number = ''): GeoJSON.Feature => {
	const { point, opens, label, layer, look } = mark;
	const properties: MarkProperties = { id: point.id, opens, label, layer: layer.id, look, sign: signName(layer.id, look, chosen, number) };
	return { type: 'Feature', geometry: { type: 'Point', coordinates: [point.lon, point.lat] }, properties };
};
const line = (one: Line, properties: object): GeoJSON.Feature => ({ type: 'Feature', geometry: { type: 'LineString', coordinates: bow(one) }, properties: { sure: one.sure, ...properties } });

export const markData = (marks: Drawn[]) => collection(marks.map((mark) => feature(mark)));
export const routeData = (routes: Route[], dark: boolean) => collection(routes.map(({ colour, ...one }) => line(one, { colour: colour || (dark ? '#74dbd8' : '#0b666d') })));
/** `faces` says how a place looks. It also knows the places of layers that are off. */
export function focusData(focus: Focus | null, faces: Map<string, Drawn>, colour: string): { points: Features; lines: Features } {
	if (!focus) return { points: EMPTY, lines: EMPTY };
	const points = [...focus.points.keys()].flatMap((id) => {
		const face = faces.get(id);
		const number = focus.order.get(id)?.join('·') ?? '';
		return face ? [feature(face, focus.own.has(id) && focus.own.size === 1, number.length > 4 ? number.split('·')[0] + '…' : number)] : [];
	});
	// The chosen one lies on top.
	points.sort((a, b) => Number(focus.own.has(a.properties!.id as string)) - Number(focus.own.has(b.properties!.id as string)));
	return { points: collection(points), lines: collection([...focus.routes.map((one) => line(one, { colour, way: true })), ...focus.lines.map((one) => line(one, { colour, way: false }))]) };
}

/** West, south, east, north. The box leaves out the widest empty part of the globe, so a trip over the date line stays together. */
export function boxOf(points: Pick<Point, 'lat' | 'lon'>[]): [number, number, number, number] | null {
	if (!points.length) return null;
	const lons = points.map((point) => point.lon).sort((a, b) => a - b);
	const lats = points.map((point) => point.lat);
	let west = lons[0]!;
	let gap = west + 360 - lons.at(-1)!;
	for (let i = 1; i < lons.length; i++) if (lons[i]! - lons[i - 1]! > gap) [gap, west] = [lons[i]! - lons[i - 1]!, lons[i]!];
	west = wrap(west);
	return [west, Math.min(...lats), lons.length === 1 ? west : west + 360 - gap, Math.max(...lats)];
}

const EDGE = 0.04;
/** The places without the few far ones at each edge, so one island does not make the first picture small. */
export function core<T extends Pick<Point, 'lat' | 'lon'>>(points: T[]): T[] {
	if (points.length < 12) return points;
	const cut = Math.max(1, Math.floor(points.length * EDGE));
	const range = (of: (point: T) => number) => {
		const sorted = points.map(of).sort((a, b) => a - b);
		return [sorted[cut]!, sorted.at(-1 - cut)!] as const;
	};
	const [west, east] = range((point) => point.lon);
	const [south, north] = range((point) => point.lat);
	return points.filter(({ lat, lon }) => lat >= south && lat <= north && lon >= west && lon <= east);
}

export const MARKS = 'marks';
export const FOCUS = 'focus';
export const CLUSTERS = 'clusters';
/** The layers that answer a tap, the upper ones first. */
export const TOUCHED = [FOCUS, MARKS, CLUSTERS];
export const CLUSTER_ZOOM = 13;
const DIM = 0.16;

const count = (id: string): ExpressionSpecification => ['+', ['case', ['==', ['get', 'layer'], id], 1, 0]];
const wide = (...stops: number[]): ExpressionSpecification => ['interpolate', ['linear'], ['zoom'], ...stops] as unknown as ExpressionSpecification;

export function overlay(dark: boolean): Pick<StyleSpecification, 'sources' | 'layers'> {
	const text = dark ? '#eaf4f4' : '#0f2529';
	const halo = dark ? 'rgba(10,22,27,0.9)' : 'rgba(255,255,255,0.94)';
	const casing = dark ? 'rgba(8,20,25,0.55)' : 'rgba(255,255,255,0.8)';
	const round = { 'line-cap': 'round', 'line-join': 'round' } as const;
	const label: SymbolLayerSpecification['layout'] = {
		'text-field': ['get', 'label'], 'text-size': 12.5, 'text-max-width': 9, 'text-variable-anchor': ['top', 'bottom', 'right', 'left'], 'text-radial-offset': 1.45,
		'text-justify': 'auto', 'text-optional': true, 'icon-allow-overlap': true, 'icon-image': ['get', 'sign']
	};
	const ink = { 'text-color': text, 'text-halo-color': halo, 'text-halo-width': 1.7, 'text-halo-blur': 0.4 };
	const sure: ExpressionSpecification = ['==', ['get', 'sure'], true];
	const colour: ExpressionSpecification = ['get', 'colour'];
	const list: LayerSpecification[] = [
		{ id: 'route-edge', type: 'line', source: 'routes', layout: round, paint: { 'line-color': casing, 'line-width': wide(3, 3, 9, 6) } },
		{ id: 'route', type: 'line', source: 'routes', filter: sure, layout: round, paint: { 'line-color': colour, 'line-width': wide(3, 1.4, 9, 2.6), 'line-opacity': 0.8 } },
		{ id: 'route-open', type: 'line', source: 'routes', filter: ['!', sure], layout: round, paint: { 'line-color': colour, 'line-width': wide(3, 1.4, 9, 2.4), 'line-opacity': 0.75, 'line-dasharray': [0.2, 2.4] } },
		{ id: CLUSTERS, type: 'symbol', source: MARKS, filter: ['has', 'point_count'], layout: { 'icon-allow-overlap': true, 'icon-image': ['concat', 'cluster', ...layers.flatMap(({ id }) => ['|', ['to-string', ['get', id]]])] as unknown as ExpressionSpecification } },
		{
			id: MARKS, type: 'symbol', source: MARKS, filter: ['!', ['has', 'point_count']],
			layout: { ...label, 'text-font': MEDIUM, 'icon-size': wide(2, 0.74, 6, 1) }, paint: { ...ink, 'text-opacity': wide(4.5, 0, 5.5, 1) }
		},
		{ id: 'link-edge', type: 'line', source: 'links', layout: round, paint: { 'line-color': casing, 'line-width': 7 } },
		{ id: 'link', type: 'line', source: 'links', filter: sure, layout: round, paint: { 'line-color': colour, 'line-width': ['case', ['get', 'way'], 3.2, 2.2] } },
		{ id: 'link-open', type: 'line', source: 'links', filter: ['!', sure], layout: round, paint: { 'line-color': colour, 'line-width': 2.4, 'line-dasharray': [0.2, 2.4] } },
		{ id: FOCUS, type: 'symbol', source: FOCUS, layout: { ...label, 'text-font': BOLD, 'text-size': 13, 'icon-ignore-placement': true }, paint: ink }
	];
	return {
		sources: {
			routes: { type: 'geojson', data: EMPTY },
			links: { type: 'geojson', data: EMPTY },
			[FOCUS]: { type: 'geojson', data: EMPTY },
			[MARKS]: { type: 'geojson', data: EMPTY, cluster: true, clusterRadius: 46, clusterMaxZoom: CLUSTER_ZOOM, clusterProperties: Object.fromEntries(layers.map(({ id }) => [id, count(id)])) }
		},
		layers: list
	};
}

/** While a record is chosen, everything that does not belong to it steps back. */
export const dimmed = (on: boolean): [layer: string, property: string, value: unknown][] => [
	['route-edge', 'line-opacity', on ? 0 : 1],
	['route', 'line-opacity', on ? DIM : 0.8],
	['route-open', 'line-opacity', on ? DIM : 0.75],
	[CLUSTERS, 'icon-opacity', on ? DIM * 1.6 : 1],
	[MARKS, 'icon-opacity', on ? DIM * 1.6 : 1],
	[MARKS, 'text-opacity', on ? 0 : wide(4.5, 0, 5.5, 1)]
];
