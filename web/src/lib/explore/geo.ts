import type { ExploreNode } from './types.js';

export type Point = ExploreNode & { lat: number; lon: number };
export const located = (node: ExploreNode): node is Point => node.lat !== undefined && node.lon !== undefined;
export const north = (lat: number) =>
	(-Math.asinh(Math.tan((Math.max(-85, Math.min(85, lat)) * Math.PI) / 180)) * 180) / Math.PI;
export const wrap = (delta: number) => delta - Math.round(delta / 360) * 360;
export type Camera = { x: number; y: number; scale: number };

/** Cut the longitude circle at its largest empty gap. A trip over the date line stays together. */
export function frame(points: Point[], width: number, height: number): Camera {
	if (!points.length) return { x: 0, y: -25, scale: Math.max(1, width / 360) };
	const xs = points.map((n) => n.lon).sort((a, b) => a - b);
	let left = xs[0]!,
		gap = left + 360 - xs.at(-1)!;
	for (let i = 1; i < xs.length; i++) {
		const d = xs[i]! - xs[i - 1]!;
		if (d > gap) {
			gap = d;
			left = xs[i]!;
		}
	}
	const ys = points.map((n) => north(n.lat));
	const top = Math.min(...ys),
		bottom = Math.max(...ys);
	return {
		x: wrap(left + (360 - gap) / 2),
		y: (top + bottom) / 2,
		scale: Math.max(
			0.5,
			Math.min(6200, (width - 105) / Math.max(0.01, 360 - gap), (height - 195) / Math.max(0.01, bottom - top))
		)
	};
}

export function markers(points: Point[], camera: Camera, w: number, h: number, selected: string) {
	const groups: { x: number; y: number; members: Point[] }[] = [];
	for (const node of points) {
		const x = w / 2 + wrap(node.lon - camera.x) * camera.scale;
		const y = h / 2 + (north(node.lat) - camera.y) * camera.scale;
		if (x < -20 || x > w + 20 || y < -20 || y > h + 20) continue;
		const near = groups.find((g) => Math.hypot(g.x - x, g.y - y) < 44);
		if (!near) groups.push({ x, y, members: [node] });
		else if (node.id === selected) {
			near.members.unshift(node);
			near.x = x;
			near.y = y;
		} else near.members.push(node);
	}
	return groups;
}

type Topology = {
	transform: { scale: [number, number]; translate: [number, number] };
	arcs: [number, number][][];
	objects: { countries: { geometries: { type: string; arcs: number[][] | number[][][]; properties: { name: string } }[] } };
};
/** Decode the local Natural Earth polygons once. No external tile or location requests. */
export function geography(data: Topology) {
	const { scale, translate } = data.transform;
	const arcs = data.arcs.map((arc) => {
		let x = 0,
			y = 0;
		return arc.map(([dx, dy]) => {
			x += dx;
			y += dy;
			return [x * scale[0] + translate[0], north(y * scale[1] + translate[1])] as const;
		});
	});
	return data.objects.countries.geometries.map((country) => {
		const parts = (country.type === 'Polygon' ? [country.arcs] : country.arcs) as number[][][];
		const path = new Path2D();
		let largest = 0,
			x = 0,
			y = 0;
		for (const rings of parts)
			for (const ring of rings) {
				let minX = Infinity,
					maxX = -Infinity,
					minY = Infinity,
					maxY = -Infinity,
					first = true;
				for (const a of ring) {
					const arc = a < 0 ? arcs[~a]!.toReversed() : arcs[a]!;
					for (const [px, py] of arc) {
						if (first) path.moveTo(px, py);
						else path.lineTo(px, py);
						first = false;
						minX = Math.min(minX, px);
						maxX = Math.max(maxX, px);
						minY = Math.min(minY, py);
						maxY = Math.max(maxY, py);
					}
				}
				path.closePath();
				const area = (maxX - minX) * (maxY - minY);
				if (area > largest) {
					largest = area;
					x = (minX + maxX) / 2;
					y = (minY + maxY) / 2;
				}
			}
		return { path, x, y, name: country.properties.name, area: largest };
	});
}
