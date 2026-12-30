<script lang="ts">
	import { onMount } from 'svelte';
	import land from 'world-atlas/countries-50m.json?url';
	import { frame, geography, markers, north, wrap, type Camera, type Point } from './geo.js';
	let {
		points,
		stops,
		selected,
		onselect,
		meetings
	}: {
		points: Point[];
		meetings: Map<string, string>;
		stops: { point: Point; order: number }[];
		selected: string;
		onselect: (id: string) => void;
	} = $props();
	const MARKS: Record<string, string> = { footage: '▶', person: '⌂', event: '★' };
	let canvas: HTMLCanvasElement;
	let width = $state(0),
		height = $state(0);
	let countries = $state.raw<ReturnType<typeof geography>>([]);
	let failed = $state(false);
	let manual = $state<Camera | null>(null);
	let choices = $state.raw<Point[]>([]);
	const focus = $derived(points.find((p) => p.id === selected));
	const auto = $derived(frame(points, width, height));
	const camera = $derived(manual ?? auto);
	// Render positions only after measuring the canvas. Server HTML must have no inline styles.
	const groups = $derived(width && height ? markers(points, camera, width, height, selected) : []);
	const signature = $derived(points.map((p) => p.id).join('|'));
	$effect(() => {
		void signature;
		manual = null;
		choices = [];
	});
	let theme = $state(0);
	onMount(() => {
		const controller = new AbortController();
		void fetch(land, { signal: controller.signal })
			.then((response) => response.json())
			.then((data) => (countries = geography(data)))
			.catch(() => (failed = true));
		const observed = new MutationObserver(() => theme++);
		observed.observe(document.documentElement, { attributes: true });
		const media = matchMedia('(prefers-color-scheme: dark)');
		const update = () => theme++;
		media.addEventListener('change', update);
		return () => {
			controller.abort();
			observed.disconnect();
			media.removeEventListener('change', update);
		};
	});
	$effect(() => {
		void theme;
		if (!width || !height) return;
		const ctx = canvas.getContext('2d');
		if (!ctx) return;
		const ratio = Math.min(devicePixelRatio, 2);
		canvas.width = width * ratio;
		canvas.height = height * ratio;
		const { x, y, scale } = camera;
		const dark =
			getComputedStyle(canvas).colorScheme === 'dark' ||
			(getComputedStyle(canvas).colorScheme.includes('light dark') && matchMedia('(prefers-color-scheme: dark)').matches);
		ctx.scale(ratio, ratio);
		ctx.save();
		ctx.translate(width / 2, height / 2);
		ctx.scale(scale, scale);
		ctx.translate(-x, -y);
		ctx.fillStyle = dark ? '#214147' : '#f1f3e8';
		ctx.strokeStyle = dark ? '#547476' : '#96afa8';
		ctx.lineWidth = 0.85 / scale;
		for (const offset of [-360, 0, 360]) {
			if (Math.abs(offset - x) > 180 + width / (2 * scale)) continue;
			ctx.save();
			ctx.translate(offset, 0);
			for (const country of countries) {
				ctx.fill(country.path, 'evenodd');
				ctx.stroke(country.path);
			}
			ctx.restore();
		}
		ctx.restore();
		ctx.fillStyle = dark ? '#b7d0cd' : '#526d6f';
		ctx.textAlign = 'center';
		ctx.font = '500 11px system-ui';
		for (const c of countries) {
			if (c.area * scale * scale < 7000) continue;
			const cx = width / 2 + wrap(c.x - x) * scale,
				cy = height / 2 + (c.y - y) * scale;
			if (cx > 25 && cx < width - 25 && cy > 22 && cy < height - 34) ctx.fillText(c.name, cx, cy);
		}
		ctx.strokeStyle = dark ? '#86efea' : '#03575c';
		ctx.lineWidth = 2.5;
		ctx.setLineDash([6, 5]);
		ctx.beginPath();
		let last: number | undefined,
			previous = 0;
		for (const { point, order } of stops) {
			const sx = width / 2 + wrap(point.lon - x) * scale,
				sy = height / 2 + (north(point.lat) - y) * scale;
			if (last !== undefined && Math.abs(last - sx) < 180 * scale && previous + 1 === order) ctx.lineTo(sx, sy);
			else ctx.moveTo(sx, sy);
			last = sx;
			previous = order;
		}
		ctx.stroke();
	});
	function zoom(by: number, px = width / 2, py = height / 2) {
		const { x, y, scale } = camera;
		const next = Math.min(250000, Math.max(0.5, scale * by));
		manual = {
			x: wrap(x + (px - width / 2) * (1 / scale - 1 / next)),
			y: y + (py - height / 2) * (1 / scale - 1 / next),
			scale: next
		};
		choices = [];
	}
	function open(members: Point[]) {
		if (members.length === 1) {
			choices = [];
			onselect(members[0]!.id);
			return;
		}
		choices = members;
		const fit = frame(members, width, height);
		if (fit.scale > camera.scale) manual = fit;
	}
	const fingers = new Map<number, [number, number]>();
	const distance = () => {
		const [a, b] = [...fingers.values()];
		return a && b ? Math.hypot(a[0] - b[0], a[1] - b[1]) : 0;
	};
	function move(e: PointerEvent) {
		const p = fingers.get(e.pointerId);
		if (!p) return;
		const before = distance();
		fingers.set(e.pointerId, [e.clientX, e.clientY]);
		if (before > 0) zoom(distance() / before);
		else
			manual = {
				...camera,
				x: wrap(camera.x - (e.clientX - p[0]) / camera.scale),
				y: camera.y - (e.clientY - p[1]) / camera.scale
			};
	}
	function wheel(el: HTMLCanvasElement) {
		const change = (e: WheelEvent) => {
			e.preventDefault();
			zoom(Math.exp(-e.deltaY * 0.002), e.offsetX, e.offsetY);
		};
		el.addEventListener('wheel', change, { passive: false });
		return () => el.removeEventListener('wheel', change);
	}
</script>

<div class="world" role="group" aria-label="Travel map" bind:clientWidth={width} bind:clientHeight={height}>
	<canvas
		bind:this={canvas}
		{@attach wheel}
		aria-hidden="true"
		onpointerdown={(e) => {
			canvas.setPointerCapture(e.pointerId);
			fingers.set(e.pointerId, [e.clientX, e.clientY]);
		}}
		onpointermove={move}
		onlostpointercapture={(e) => fingers.delete(e.pointerId)}
	></canvas>
	{#each groups as g}
		{const item = $derived(g.members[0]!)}
		{const order = $derived(stops.find((s) => s.point.id === item.id)?.order)}
		{const chosen = $derived(item.id === selected)}
		{const many = $derived(g.members.length > 1)}
		<button
			class={['dot', { chosen, many, film: item.kind === 'footage', person: !many && item.kind === 'person' }, !many && item.kind === 'event' && `event ${item.status}`]}
			style:left={g.x + 'px'}
			style:top={g.y + 'px'}
			aria-label={many ? g.members.length + ' nearby locations' : item.label}
			title={item.label}
			onclick={() => open(g.members)}
		>
			<span>{many ? g.members.length : (order ?? (meetings.has(item.id) ? '◎' : MARKS[item.kind] ?? '•'))}</span>
			{#if chosen || (!many && groups.length < 10 && !groups.some((o) => o !== g && Math.abs(o.x - g.x) < 86 && o.y > g.y && o.y - g.y < 62))}
				<b style:left={Math.max(-g.x + 64, Math.min(width - g.x - 64, 0)) + 22 + 'px'}>
					{meetings.has(item.id) ? 'Met ' + meetings.get(item.id) : item.label}
				</b>
			{/if}
		</button>
	{/each}
	{#if choices.length}
		<div class="near">
			<button class="button" onclick={() => (choices = [])}>Close nearby</button>
			{#each choices as item}
				<button
					onclick={() => {
						onselect(item.id);
						choices = [];
					}}
				>
					{item.label}
				</button>
			{/each}
		</div>
	{/if}
	<div class="controls glass">
		<button aria-label="Zoom out" onclick={() => zoom(0.5)}>−</button>
		<button
			onclick={() => {
				manual = null;
				choices = [];
			}}
		>
			Fit
		</button>
		<button aria-label="Zoom in" onclick={() => zoom(2)}>+</button>
		{#if focus}<button onclick={() => (manual = frame([focus!], width, height))}>Centre</button>{/if}
	</div>
	<small>{failed ? 'Base map unavailable' : 'Natural Earth'}{stops.length ? ' · Stop order' : ''}</small>
</div>

<style>
	.world {
		height: 100%;
		position: relative;
		overflow: hidden;
		background: light-dark(#b6dce5, #0d3041);
		isolation: isolate;
	}
	canvas {
		display: block;
		width: 100%;
		height: 100%;
		touch-action: none;
		cursor: grab;
	}
	canvas:active {
		cursor: grabbing;
	}
	button {
		background: transparent;
		color: inherit;
		border: 0;
		cursor: pointer;
	}
	.dot {
		position: absolute;
		transform: translate(-50%, -50%);
		width: 44px;
		height: 44px;
		display: grid;
		place-items: center;
		padding: 0;
	}
	.dot span {
		display: grid;
		place-items: center;
		width: 30px;
		height: 30px;
		background: var(--surface);
		color: var(--accent);
		border: 2px solid var(--accent);
		border-radius: 50%;
		box-shadow: 0 2px 6px #14394838;
		font-weight: 700;
	}
	.film span {
		border-radius: 9px;
		font-size: 0.8rem;
	}
	.person span {
		border-style: double;
		border-width: 4px;
	}
	/* The verdict of an event. The star tells it from a place without the colour. */
	.go span {
		color: var(--surface);
		background: var(--ok, var(--accent));
		border-color: transparent;
	}
	.maybe span {
		border-style: dashed;
	}
	.not span {
		opacity: 0.55;
	}
	.many span,
	.chosen span {
		color: var(--surface);
		background: var(--accent);
		width: 36px;
		height: 36px;
	}
	.chosen {
		z-index: 1;
	}
	.chosen span {
		outline: 2px solid var(--accent);
		outline-offset: 3px;
	}
	.dot b {
		position: absolute;
		top: 44px;
		transform: translateX(-50%);
		width: max-content;
		max-width: 118px;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
		font-size: 0.78rem;
		padding: 2px 5px;
		border-radius: 6px;
		background: var(--glass-strong);
		pointer-events: none;
	}
	.controls,
	small,
	.near {
		position: absolute;
		background: var(--glass-strong);
		box-shadow: var(--shadow);
		border-radius: 2rem;
		z-index: 2;
	}
	.controls {
		display: flex;
		bottom: 1rem;
		left: 1rem;
	}
	.controls button,
	.near button {
		min-width: 44px;
		min-height: 44px;
		padding: 0 0.6rem;
		color: var(--accent);
		font-weight: 600;
	}
	small {
		top: 0.75rem;
		right: 0.75rem;
		font-size: 0.73rem;
		padding: 0.25rem 0.55rem;
		pointer-events: none;
	}
	.near {
		inset: 1rem auto auto 1rem;
		max-width: 80%;
		max-height: 62%;
		overflow: auto;
		display: grid;
		padding: 0.55rem;
		border-radius: 1rem;
		background: var(--surface);
	}
	.near button {
		text-align: left;
	}
	.near button:hover,
	.controls button:hover {
		background: var(--fill);
		border-radius: 2rem;
	}
</style>
