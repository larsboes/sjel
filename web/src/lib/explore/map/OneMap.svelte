<script lang="ts">
	import type * as GeoJSON from 'geojson';
	import type { GeoJSONSource, Map as MapLibreMap, MapMouseEvent, PointLike, StyleSpecification } from 'maplibre-gl';
	import { onMount, untrack } from 'svelte';
	import worker from 'maplibre-gl/dist/maplibre-gl-worker.mjs?url';
	import land from 'world-atlas/countries-50m.json?url';
	import { north, type Point } from '../geo.js';
	import { groundStyle } from './basemap.js';
	import { south, type Focus } from './connect.js';
	import { layerOf, layers, type Drawn, type LayerId, type Look } from './layers.js';
	import { boxOf, CLUSTER_ZOOM, CLUSTERS, dimmed, FOCUS, focusData, markData, MARKS, overlay, routeData, TOUCHED, type MarkProperties, type Route } from './overlay.js';
	import { outlines } from './outlines.js';
	import { clusterSign, markSign, SIGN_RATIO } from './signs.js';
	import { openTiles, type Tiles } from './tiles.js';
	import type { Camera } from './view.js';

	export type Pointed = { x: number; y: number; ids: string[]; total: number };
	export type Ground = 'tiles' | 'outlines' | 'nothing';
	type Inset = { top: number; right: number; bottom: number; left: number };

	let { files, marks, faces, routes, focus, colour, dark, camera, start, keep, inset, onopen, onpoint, onmove, onmoving, onready, onfail }: {
		files: { href: string }[];
		marks: Drawn[];
		/** How each place looks, also in a layer that is off. */
		faces: Map<string, Drawn>;
		routes: Route[];
		focus: Focus | null;
		/** Of the lines of the chosen record. */
		colour: string;
		dark: boolean;
		camera: Camera | undefined;
		/** What the first picture shows without a camera. */
		start: Point[];
		/** What the map must show without a network, the first ones first. */
		keep: () => Point[];
		/** The pixels at each edge that the panels cover. */
		inset: () => Inset;
		/** One record, several at one spot, or nothing: a tap on the empty map. */
		onopen: (ids: string[]) => void;
		onpoint: (pointed: Pointed | null) => void;
		onmove: (camera: Camera) => void;
		onmoving: (moving: boolean) => void;
		onready: (ground: Ground) => void;
		onfail: () => void;
	} = $props();

	const KEEP_AFTER = 4000;
	let box: HTMLElement;
	let map = $state.raw<MapLibreMap>();
	let ground = $state.raw<{ tiles: Tiles | null; land: GeoJSON.FeatureCollection | null }>();
	/** Grows with each new style, because a new style starts without records. */
	let styled = $state(0);

	const styleOf = (isDark: boolean): StyleSpecification => {
		const base = groundStyle(isDark, ground!.tiles, ground!.land);
		const own = overlay(isDark);
		return { ...base, sources: { ...base.sources, ...own.sources }, layers: [...base.layers, ...own.layers] };
	};
	const shade = (pair: [string, string]) => pair[Number(dark)]!;

	/** Draws a picture when the map asks for it the first time. */
	function sign(id: string) {
		if (!map || map.hasImage(id)) return;
		const [what, ...parts] = id.split('|');
		if (what === 'mark') {
			const [name, look, chosen, number] = parts as [LayerId, Look, string, string];
			const { icon, colour } = layerOf(name);
			map.addImage(id, markSign({ icon, colour: shade(colour), look, dark, chosen: Boolean(chosen), number }), { pixelRatio: SIGN_RATIO });
		} else if (what === 'cluster')
			map.addImage(id, clusterSign(layers.map(({ colour }, i) => ({ colour: shade(colour), count: Number(parts[i]) })), dark), { pixelRatio: SIGN_RATIO });
	}

	/** A finger covers more than the point below it. */
	/** How far from a pin the pointer may be, in pixels. A card shows exactly where a click opens its record. */
	const REACH = 12;
	function under({ x, y }: { x: number; y: number }, reach: number) {
		const area: [PointLike, PointLike] = [[x - reach, y - reach], [x + reach, y + reach]];
		const found = map!.queryRenderedFeatures(area, { layers: TOUCHED });
		const far = (feature: (typeof found)[number]) => {
			const at = map!.project((feature.geometry as GeoJSON.Point).coordinates as [number, number]);
			return Math.hypot(at.x - x, at.y - y);
		};
		return found.sort((a, b) => TOUCHED.indexOf(a.layer.id) - TOUCHED.indexOf(b.layer.id) || far(a) - far(b))[0];
	}
	const members = async (cluster: number, total: number) => (await map!.getSource<GeoJSONSource>(MARKS)!.getClusterLeaves(cluster, total, 0)).map((leaf) => leaf as GeoJSON.Feature<GeoJSON.Point, MarkProperties>);
	const opened = (list: { properties: MarkProperties }[]) => [...new Set(list.map((one) => one.properties.opens))];

	async function tap(event: MapMouseEvent) {
		const hit = under(event.point, matchMedia('(pointer: coarse)').matches ? 16 : REACH);
		if (!hit) return onopen([]);
		if (hit.layer.id !== CLUSTERS) return onopen([(hit.properties as MarkProperties).opens]);
		const leaves = await members(hit.properties.cluster_id as number, hit.properties.point_count as number);
		const [west, south, east, north] = boxOf(leaves.map(({ geometry: { coordinates } }) => ({ lon: coordinates[0]!, lat: coordinates[1]! })))!;
		// At one spot no zoom takes them apart, so they open as a list.
		if (Math.max(east - west, north - south) < 0.0005 || map!.getZoom() >= CLUSTER_ZOOM) return onopen(opened(leaves));
		map!.fitBounds([west, south, east, north], { padding: roomy(70), maxZoom: CLUSTER_ZOOM + 1, duration: 700 });
	}
	let asked = 0;
	async function point(event: MapMouseEvent) {
		const now = ++asked;
		const hit = event.originalEvent.buttons ? undefined : under(event.point, REACH);
		map!.getCanvas().style.cursor = hit ? 'pointer' : '';
		if (!hit) return onpoint(null);
		const { x, y } = map!.project((hit.geometry as GeoJSON.Point).coordinates as [number, number]);
		if (hit.layer.id !== CLUSTERS) return onpoint({ x, y, ids: [(hit.properties as MarkProperties).opens], total: 1 });
		const total = hit.properties.point_count as number;
		const leaves = await members(hit.properties.cluster_id as number, Math.min(total, 40)).catch(() => []);
		if (now === asked && leaves.length) onpoint({ x, y, ids: opened(leaves), total });
	}

	/** The share of the map that panels and air may take. */
	const MOST = 0.8;
	/** The free part of the map with some air. The panels never take more than the map can give. */
	function roomy(air: number): Inset {
		const { clientWidth, clientHeight } = box;
		const { top, right, bottom, left } = inset();
		const across = Math.min(1, (clientWidth * MOST) / (left + right + 2 * air));
		const down = Math.min(1, (clientHeight * MOST) / (top + bottom + 2 * air));
		return { left: (left + air) * across, right: (right + air) * across, top: (top + air) * down, bottom: (bottom + air) * down };
	}
	type Edges = NonNullable<ReturnType<typeof boxOf>>;
	/** Below a few metres. Two records at one spot are one, and sums of degrees are not exact. */
	const SPOT = 0.0001;
	const isOne = ([west, south, east, north]: Edges) => east - west < SPOT && north - south < SPOT;
	/** The camera that puts one place into the middle of the free part. The globe cannot fit an area without a size. */
	function around([lon, lat]: Edges, zoom: number) {
		const { top, right, bottom, left } = roomy(0);
		const pixel = 360 / (512 * 2 ** zoom);
		return { center: [lon - ((left - right) / 2) * pixel, south(north(lat) - ((top - bottom) / 2) * pixel)] as [number, number], zoom };
	}
	/** One place needs its surroundings. Several need the space between them. */
	const closest = (edges: Edges) => (isOne(edges) ? 9.5 : 11.5);
	/** The places that the camera flies to now, or could not reach because the map was too small. */
	let flight: Parameters<typeof show> | undefined;
	/** Moves the camera to the places. `gentle` stays when all of them are in the free part already. */
	export function show(points: Pick<Point, 'lat' | 'lon'>[], gentle = false) {
		const edges = boxOf(points);
		if (!map || !edges) return;
		if (gentle) {
			const { top, right, bottom, left } = roomy(24);
			const inside = points.every(({ lon, lat }) => {
				const { x, y } = map!.project([lon, lat]);
				return x >= left && x <= box.clientWidth - right && y >= top && y <= box.clientHeight - bottom;
			});
			if (inside) return;
		}
		flight = [points];
		if (isOne(edges)) map.flyTo({ ...around(edges, Math.max(closest(edges), map.getZoom())), duration: 1100, essential: false });
		else map.fitBounds(edges, { padding: roomy(56), maxZoom: closest(edges), duration: 1100, essential: false });
		// The end of the flight before also clears it.
		if (map.isMoving()) flight = [points];
	}
	export const zoomBy = (levels: number) => map?.easeTo({ zoom: map.getZoom() + levels, duration: 260 });
	export const focusMap = () => map?.getCanvas().focus();
	/** The records in the free part of the map from left to right, for the keyboard. */
	export function inView(): string[] {
		if (!map) return [];
		const { top, right, bottom, left } = inset();
		return marks
			.map((mark) => ({ mark, at: map!.project([mark.point.lon, mark.point.lat]) }))
			.filter(({ at }) => at.x >= left && at.x <= box.clientWidth - right && at.y >= top && at.y <= box.clientHeight - bottom)
			.sort((a, b) => a.at.x - b.at.x || a.at.y - b.at.y)
			.map(({ mark }) => mark.opens);
	}

	onMount(() => {
		let gone = false;
		let keeping: ReturnType<typeof setTimeout>;
		(async () => {
			const gl = await import('maplibre-gl');
			gl.setWorkerUrl(worker);
			const tiles = files.length ? await openTiles(files, gl) : null;
			const shapes = tiles ? null : await fetch(land).then((response) => response.json()).then(outlines, () => null);
			if (gone) return;
			ground = { tiles, land: shapes };
			const edges = boxOf(start);
			map = new gl.Map({
				container: box, style: styleOf(dark), attributionControl: false, dragRotate: false, pitchWithRotate: false, touchPitch: false, maxPitch: 0,
				minZoom: 0.6, maxZoom: 17, fadeDuration: matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : 200, pixelRatio: Math.min(devicePixelRatio, 2),
				locale: { 'Map.Title': 'Map. Arrow keys move it, plus and minus zoom, N and P go from record to record.' },
				...(camera ? { center: [camera.lon, camera.lat] as [number, number], zoom: camera.zoom } : edges && isOne(edges) ? around(edges, closest(edges)) : edges ? { bounds: edges, fitBoundsOptions: { padding: roomy(48), maxZoom: closest(edges) } } : { center: [12, 30] as [number, number], zoom: 1.6 })
			});
			map.touchZoomRotate.disableRotation();
			map.keyboard.disableRotation();
			map.setMissingStyleImageResolver(sign);
			map.on('click', (event) => void tap(event));
			map.on('mousemove', (event) => void point(event));
			map.on('mouseout', () => (asked++, onpoint(null)));
			map.on('movestart', () => (asked++, onpoint(null), onmoving(true)));
			map.on('moveend', () => {
				flight = undefined;
				onmoving(false);
				const { lng, lat } = map!.getCenter();
				onmove({ lat, lon: lng, zoom: map!.getZoom() });
			});
			// Without a listener every lost tile would be an error of the page.
			map.on('error', ({ error }) => console.warn('Map:', error.message));
			map.once('load', () => {
				styled++;
				map!.once('idle', () => (box.dataset.ready = ''));
				// Only a page that opens without a network needs them, and never while the map still draws.
				if (navigator.serviceWorker?.controller) keeping = setTimeout(() => void tiles?.keep(keep()), KEEP_AFTER);
				onready(tiles ? 'tiles' : shapes ? 'outlines' : 'nothing');
			});
		})().catch((error) => {
			console.warn(error);
			if (!gone) onfail();
		});
		// MapLibre skips the first change of size that it sees. The app hides its bar at that moment, and the map would stay too short.
		const size = new ResizeObserver(() => {
			const canvas = map?.getCanvas();
			if (canvas && (canvas.clientHeight !== box.clientHeight || canvas.clientWidth !== box.clientWidth)) {
				map!.resize();
				// The flight was worked out for the old size. An app gives a kept page its size only when it shows again.
				if (flight) show(...flight);
			}
		});
		size.observe(box);
		return () => {
			gone = true;
			clearTimeout(keeping);
			size.disconnect();
			map?.remove();
		};
	});

	let shown = untrack(() => dark);
	$effect(() => {
		if (!styled || dark === shown) return;
		shown = dark;
		untrack(() => {
			for (const id of map!.listImages()) if (/^(mark|cluster)\|/.test(id)) map!.removeImage(id);
			map!.setStyle(styleOf(dark), { diff: false });
			map!.once('style.load', () => styled++);
		});
	});
	const set = (name: string, data: GeoJSON.FeatureCollection) => void map!.getSource<GeoJSONSource>(name)?.setData(data);
	$effect(() => {
		if (styled) set(MARKS, markData(marks));
	});
	$effect(() => {
		if (styled) set('routes', routeData(routes, dark));
	});
	$effect(() => {
		if (!styled) return;
		const { points, lines } = focusData(focus, faces, colour);
		set(FOCUS, points);
		set('links', lines);
		for (const [layer, property, value] of dimmed(Boolean(focus?.points.size))) map!.setPaintProperty(layer, property as never, value as never);
	});
</script>

<div class="map" bind:this={box}></div>

<style>
	/* The parts of MapLibre's own sheet that a map without its controls needs. The sheet itself has pictures as `data:`, which the policy blocks. */
	.map {
		position: absolute;
		inset: 0;
		overflow: hidden;
		-webkit-touch-callout: none;
	}
	.map :global(.maplibregl-canvas) {
		position: absolute;
		top: 0;
		left: 0;
	}
	.map :global(.maplibregl-canvas:focus-visible) {
		outline-offset: -4px;
		border-radius: 1rem;
	}
	.map :global(.maplibregl-canvas-container) {
		width: 100%;
		height: 100%;
		cursor: grab;
		user-select: none;
		-webkit-user-select: none;
		touch-action: none;
	}
	.map :global(.maplibregl-canvas-container:active) {
		cursor: grabbing;
	}
	.map :global(.maplibregl-canvas) {
		touch-action: none;
	}
	.map :global(.maplibregl-control-container) {
		display: none;
	}
	/* MapLibre looks for this colour to know that its sheet is there. */
	.map :global(.maplibregl-canary) {
		background-color: salmon;
	}
</style>
