import type * as GeoJSON from 'geojson';

/** The bundled Natural Earth outlines of world-atlas as GeoJSON, for a homelab without a base map. */
type Topology = {
	transform: { scale: [number, number]; translate: [number, number] };
	arcs: [number, number][][];
	objects: { countries: { geometries: { type: string; arcs: number[][] | number[][][]; properties: { name: string } }[] } };
};
export function outlines({ transform: { scale, translate }, arcs, objects }: Topology): GeoJSON.FeatureCollection {
	const decoded = arcs.map((arc) => {
		let [x, y] = [0, 0];
		return arc.map(([dx, dy]) => [(x += dx) * scale[0] + translate[0], (y += dy) * scale[1] + translate[1]] as [number, number]);
	});
	/** The data goes round the globe without a cut. On a flat map a step over the date line would draw a band across the world. */
	const ring = (ids: number[]) => {
		let turn = 0;
		let before: number | undefined;
		const points = ids.flatMap((id, i) => (id < 0 ? decoded[~id]!.toReversed() : decoded[id]!).slice(i ? 1 : 0)).map(([lon, lat]): [number, number] => {
			if (before !== undefined && Math.abs(lon - before) > 180) turn += lon > before ? -360 : 360;
			before = lon;
			return [lon + turn, lat];
		});
		// Only the land around the south pole goes round once, so it closes along the pole.
		return turn ? [...points, [points.at(-1)![0], -90] as [number, number], [points[0]![0], -90] as [number, number], points[0]!] : points;
	};
	const features: GeoJSON.Feature[] = [];
	for (const { type, arcs: own, properties } of objects.countries.geometries) {
		const parts = ((type === 'Polygon' ? [own] : own) as number[][][]).map((rings) => rings.map(ring));
		features.push({ type: 'Feature', properties: {}, geometry: { type: 'MultiPolygon', coordinates: parts } });
		// One name for a country, on its largest part.
		let size = 0;
		let middle = [0, 0];
		for (const [edge] of parts) {
			const [lons, lats] = [edge!.map(([lon]) => lon), edge!.map(([, lat]) => lat)];
			const [west, east, south, north] = [Math.min(...lons), Math.max(...lons), Math.min(...lats), Math.max(...lats)];
			const area = (east - west) * (north - south) * Math.cos((((south + north) / 2) * Math.PI) / 180);
			if (area > size) [size, middle] = [area, [(west + east) / 2, (south + north) / 2]];
		}
		features.push({ type: 'Feature', properties: { name: properties.name, size }, geometry: { type: 'Point', coordinates: middle } });
	}
	return { type: 'FeatureCollection', features };
}
