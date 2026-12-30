import type * as GeoJSON from 'geojson';
import type { ExpressionSpecification, LayerSpecification, StyleSpecification } from 'maplibre-gl';
import type { Tiles } from './tiles.js';

/**
 * The quiet ground under the records. It reads the layers of the Protomaps basemap (OpenStreetMap data) and draws few of them.
 * The text comes from the font of the system, so the style needs no fonts and no sprites.
 */
type Ground = { sea: string; land: string; wood: string; field: string; dry: string; ice: string; town: string; river: string; road: string; highway: string; rail: string; border: string; region: string; country: string; city: string; faint: string; seaText: string; halo: string };
const LIGHT: Ground = {
	sea: '#c5dfe5', land: '#f3f5f1', wood: '#dbe8dc', field: '#ebf1e6', dry: '#f1ede1', ice: '#fbfdfd', town: '#e7eae8', river: '#b9d8df',
	road: '#dde3e1', highway: '#cfd9d8', rail: '#d3dbda', border: '#8ba3a6', region: '#c3d0cf', country: '#40595d', city: '#4b6265', faint: '#75898b', seaText: '#6d97a3', halo: 'rgba(247,249,246,0.86)'
};
const DARK: Ground = {
	sea: '#0b1f29', land: '#1a2e35', wood: '#1a3533', field: '#1c3236', dry: '#222f35', ice: '#2a414a', town: '#22393f', river: '#0f2833',
	road: '#294249', highway: '#35535a', rail: '#2a444b', border: '#5d7f85', region: '#2f4a54', country: '#a3bcbf', city: '#92acaf', faint: '#6a868a', seaText: '#3f6874', halo: 'rgba(12,26,31,0.82)'
};

const SOURCE = 'ground';
/** The names say the weight, because MapLibre reads it there. The font behind them is the one of the system. */
export const MEDIUM = ['Sjel medium', 'system-ui', '-apple-system'];
export const BOLD = ['Sjel semibold', 'system-ui', '-apple-system'];
const ITALIC = ['Sjel italic', 'system-ui', '-apple-system'];
const NAME: ExpressionSpecification = ['coalesce', ['get', 'name:en'], ['get', 'name']];
const isKind = (...kinds: string[]): ExpressionSpecification => ['in', ['get', 'kind'], ['literal', kinds]];
const byZoom = (...stops: number[]): ExpressionSpecification => ['interpolate', ['exponential', 1.5], ['zoom'], ...stops] as unknown as ExpressionSpecification;

function detailed(c: Ground): LayerSpecification[] {
	const from = (layer: string) => ({ source: SOURCE, 'source-layer': layer });
	const text = (color: string) => ({ 'text-color': color, 'text-halo-color': c.halo, 'text-halo-width': 1.4, 'text-halo-blur': 0.6 });
	return [
		{ id: 'land', type: 'fill', ...from('earth'), filter: ['==', ['geometry-type'], 'Polygon'], paint: { 'fill-color': c.land } },
		{
			id: 'cover', type: 'fill', ...from('landcover'),
			paint: {
				'fill-color': ['match', ['get', 'kind'], 'forest', c.wood, 'grassland', c.field, 'farmland', c.field, 'scrub', c.field, 'barren', c.dry, 'glacier', c.ice, 'urban_area', c.town, c.land],
				'fill-opacity': ['interpolate', ['linear'], ['zoom'], 5, 1, 7.5, 0]
			}
		},
		{
			id: 'green', type: 'fill', ...from('landuse'), minzoom: 6, filter: isKind('park', 'national_park', 'nature_reserve', 'forest', 'wood', 'protected_area', 'grass', 'golf_course'),
			paint: { 'fill-color': c.wood, 'fill-opacity': ['interpolate', ['linear'], ['zoom'], 6, 0, 8, 0.75] }
		},
		{ id: 'water', type: 'fill', ...from('water'), filter: ['==', ['geometry-type'], 'Polygon'], paint: { 'fill-color': c.sea } },
		{ id: 'river', type: 'line', ...from('water'), minzoom: 7, filter: isKind('river'), paint: { 'line-color': c.river, 'line-width': byZoom(7, 0.6, 12, 3) } },
		{ id: 'region', type: 'line', ...from('boundaries'), minzoom: 5, filter: ['==', ['get', 'kind'], 'region'], paint: { 'line-color': c.region, 'line-width': 0.8, 'line-dasharray': [3, 3] } },
		{ id: 'rail', type: 'line', ...from('roads'), minzoom: 9, filter: ['==', ['get', 'kind'], 'rail'], paint: { 'line-color': c.rail, 'line-width': byZoom(9, 0.5, 14, 1.6) } },
		{ id: 'street', type: 'line', ...from('roads'), minzoom: 11, filter: isKind('minor_road'), layout: { 'line-cap': 'round' }, paint: { 'line-color': c.road, 'line-width': byZoom(11, 0.5, 15, 5) } },
		{ id: 'road', type: 'line', ...from('roads'), minzoom: 8, filter: isKind('major_road'), layout: { 'line-cap': 'round', 'line-join': 'round' }, paint: { 'line-color': c.road, 'line-width': byZoom(8, 0.6, 11, 1.8, 15, 9), 'line-opacity': ['interpolate', ['linear'], ['zoom'], 8, 0, 9, 1] } },
		{ id: 'highway', type: 'line', ...from('roads'), minzoom: 6, filter: isKind('highway'), layout: { 'line-cap': 'round', 'line-join': 'round' }, paint: { 'line-color': c.highway, 'line-width': byZoom(6, 0.5, 11, 2.8, 15, 12), 'line-opacity': ['interpolate', ['linear'], ['zoom'], 6, 0, 7.5, 1] } },
		{ id: 'house', type: 'fill', ...from('buildings'), minzoom: 13, paint: { 'fill-color': c.town, 'fill-opacity': 0.8 } },
		{ id: 'border', type: 'line', ...from('boundaries'), filter: ['==', ['get', 'kind'], 'country'], layout: { 'line-join': 'round' }, paint: { 'line-color': c.border, 'line-width': byZoom(1, 0.5, 6, 1.1, 10, 1.6), 'line-opacity': 0.55 } },
		{
			id: 'sea-name', type: 'symbol', ...from('water'), filter: isKind('ocean', 'sea', 'bay', 'strait', 'fjord'),
			layout: { 'text-field': NAME, 'text-font': ITALIC, 'text-size': byZoom(2, 10.5, 7, 14), 'text-max-width': 7, 'text-letter-spacing': 0.08 }, paint: { 'text-color': c.seaText }
		},
		{
			id: 'town-name', type: 'symbol', ...from('places'), minzoom: 5, filter: ['==', ['get', 'kind'], 'locality'],
			layout: {
				'text-field': NAME, 'text-font': MEDIUM, 'text-max-width': 8, 'text-padding': 12, 'symbol-sort-key': ['-', 0, ['coalesce', ['get', 'population_rank'], 0]],
				'text-size': ['interpolate', ['linear'], ['zoom'], 5, ['case', ['>=', ['coalesce', ['get', 'population_rank'], 0], 11], 11.5, 10], 11, ['case', ['>=', ['coalesce', ['get', 'population_rank'], 0], 10], 15, 11.5]]
			},
			paint: { ...text(c.city), 'text-color': ['case', ['>=', ['coalesce', ['get', 'population_rank'], 0], 9], c.city, c.faint] }
		},
		{
			id: 'country-name', type: 'symbol', ...from('places'), maxzoom: 7.5, filter: ['==', ['get', 'kind'], 'country'],
			layout: { 'text-field': NAME, 'text-font': BOLD, 'text-size': ['interpolate', ['linear'], ['zoom'], 1.5, 10, 6, 14.5], 'text-max-width': 7, 'text-letter-spacing': 0.02, 'text-padding': 6 },
			paint: { ...text(c.country), 'text-opacity': ['interpolate', ['linear'], ['zoom'], 6.500, 0.85, 7.5, 0] }
		}
	];
}
/** Without a base map: the bundled outlines of Natural Earth. */
const outlined = (c: Ground): LayerSpecification[] => [
	{ id: 'land', type: 'fill', source: SOURCE, paint: { 'fill-color': c.land } },
	{ id: 'border', type: 'line', source: SOURCE, layout: { 'line-join': 'round' }, paint: { 'line-color': c.border, 'line-width': byZoom(1, 0.5, 6, 1.1), 'line-opacity': 0.55 } },
	{
		id: 'country-name', type: 'symbol', source: SOURCE,
		layout: { 'text-field': ['get', 'name'], 'symbol-sort-key': ['-', 0, ['get', 'size']], 'text-font': BOLD, 'text-size': ['interpolate', ['linear'], ['zoom'], 1.5, 10, 6, 14.5], 'text-max-width': 7, 'text-padding': 6 },
		paint: { 'text-color': c.country, 'text-halo-color': c.halo, 'text-halo-width': 1.4, 'text-opacity': 0.85 }
	}
];

/** `outlines` is the address of the world-atlas file, already decoded. The space around the globe stays empty, so the sky of the page shows there. */
export function groundStyle(dark: boolean, tiles: Tiles | null, outlines: GeoJSON.FeatureCollection | null): StyleSpecification {
	const c = dark ? DARK : LIGHT;
	return {
		version: 8,
		projection: { type: 'globe' },
		sky: { 'atmosphere-blend': ['interpolate', ['linear'], ['zoom'], 0, dark ? 0.55 : 0.8, 5, dark ? 0.35 : 0.5, 7, 0] },
		sources: {
			[SOURCE]: tiles
				? { type: 'vector', tiles: [tiles.address], sparse: true, minzoom: tiles.minzoom, maxzoom: tiles.maxzoom }
				: { type: 'geojson', data: outlines ?? { type: 'FeatureCollection', features: [] } }
		},
		layers: [{ id: 'sea', type: 'background', paint: { 'background-color': c.sea } }, ...(tiles ? detailed(c) : outlined(c))]
	};
}
