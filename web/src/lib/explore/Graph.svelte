<script lang="ts">
	import { tick } from 'svelte';
	import { groupsWith } from '#lib/search/areas.js';
	import { next, textWidth, zoomAt, type Direction } from '../../routes/map/scene.js';
	import { graphScene, PER_PAGE, positions, type Spot } from './graph.js';
	import type { ExploreNode, ExploreLink } from './types.js';

	let { nodes, links, selected, path, onselect }: {
		nodes: ExploreNode[];
		links: ExploreLink[];
		selected: string;
		path: string[];
		onselect: (id: string) => void;
	} = $props();

	const areas = new Map(groupsWith(false).flatMap((g) => g.areas.map((a) => [a.href, a.icon])));
	const icons: Record<string, string> = {
		trip: areas.get('/trips')!, place: areas.get('/places')!, person: areas.get('/people')!, gear: areas.get('/gear')!,
		project: areas.get('/projects')!, technology: areas.get('/tools')!, mac: areas.get('/mac')!, task: areas.get('/tasks')!, event: areas.get('/events')!, application: areas.get('/applications')!, book: areas.get('/books')!,
		room: areas.get('/rooms')!, flat: areas.get('/')!, footage: areas.get('/places')!,
		scan: 'M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5M4 12h16',
		film: 'M3 5h18v14H3zM7 5v14m10-14v14M3 10h4m10 0h4M3 14h4m10 0h4',
		package: 'M12 2l9 5v10l-9 5-9-5V7zM3 7l9 5 9-5m-9 5v10M8 5l9 5',
		template: 'M8 8h12v12H8zM4 15V4h11',
		pin: 'M8 4h8l-1 7 3 3H6l3-3zM12 14v7',
		goal: 'M12 21a9 9 0 1 1 9-9M12 17a5 5 0 1 1 5-5M12 12l8-8'
	};
	const origin = { x: 0, y: 0, k: 1 };
	let viewport: HTMLDivElement;
	let width = $state(0), height = $state(0);
	let group = $state('');
	let page = $state(0);
	let camera = $state.raw(origin);
	let current = $state('');
	let hover = $state('');
	const scene = $derived(graphScene(nodes, links, selected, path, group, page));
	const shelf = $derived(width < 400 && scene.total > PER_PAGE ? 50 : 0);
	const layout = $derived(positions(scene.marks, scene.tracing, width, height - shelf));
	const spots = $derived(layout.spots.map((p) => ({
		...p, x: p.x * camera.k + camera.x, y: p.y * camera.k + camera.y + shelf,
		w: layout.rail ? p.w : Math.min(p.w * camera.k, 300)
	})));
	const active = $derived(spots.find((p) => p.id === current) ?? spots[0]);
	const preview = $derived(spots.find((p) => p.id === hover));
	const linked = $derived(new Set(scene.edges.filter((e) => e.from === hover || e.to === hover).flatMap((e) => [e.from, e.to])));
	const symbol = (p: Spot) => icons[p.kind] ?? areas.get('/map')!;
	const describe = (p: Spot) => [p.label, p.count ? p.count + ' records' : p.kind, p.detail, p.findings && p.findings + ' findings'].filter(Boolean).join(' · ');
	const traced = $derived(path.join('\n'));

	// Keep the last view while switching to the map. A different record starts fitted.
	$effect(() => {
		void selected;
		void traced;
		group = '';
		page = 0;
	});
	$effect(() => {
		void scene;
		camera = origin;
		hover = '';
		current = '';
	});
	function overview() {
		group = '';
		page = 0;
		if (selected || scene.tracing) onselect('');
	}
	function choose(p: Spot) {
		const refocus = viewport.contains(document.activeElement);
		if (p.count) {
			group = group === p.id ? '' : p.id;
			page = 0;
		} else onselect(p.id);
		if (refocus) void tick().then(() => viewport.querySelector<HTMLButtonElement>('[tabindex="0"]')?.focus({ preventScroll: true }));
	}

	// Captions stay level and at reading size while the space between marks grows.
	// Skip a caption when it would cover a node or an earlier caption.
	const connections = $derived.by(() => {
		const taken = spots.map((s) => ({ x: s.x, y: s.y + 12, w: s.w, h: 72 }));
		return scene.edges.map((edge) => {
			const a = spots.find((p) => p.id === edge.from)!;
			const b = spots.find((p) => p.id === edge.to)!;
			const x = (a.x + b.x) / 2, y = (a.y + b.y) / 2;
			const lit = edge.from === hover || edge.to === hover;
			const label = edge.inferred ? edge.label + ' ?' : edge.label;
			const w = Math.min(scene.tracing && !layout.rail ? Math.abs(a.x - b.x) - 62 : 196, textWidth(label, 12) + 20);
			const free = taken.every((r) => Math.abs(r.x - x) > (r.w + w) / 2 || Math.abs(r.y - y) > (r.h + 24) / 2);
			if (free) taken.push({ x, y, w, h: 24 });
			return { a, b, x, y, lit, w, edge, label: free || scene.tracing ? label : '' };
		});
	});

	function move(view: typeof camera) {
		const clamp = (n: number, dimension: number) => Math.max(-dimension * (view.k - 1), Math.min(0, n));
		camera = { k: view.k, x: clamp(view.x, width), y: clamp(view.y, height - 60) };
	}
	function zoom(factor: number, x = width / 2, y = (height - 60) / 2) {
		move(zoomAt(camera, Math.max(1 / camera.k, factor), x, y));
	}
	function focus(p: Spot) {
		current = p.id;
		hover = p.id;
		const dx = layout.rail ? p.x - 40 : p.x - width / 2;
		if (camera.k > 1 && (p.x < p.w / 2 || p.x > width - p.w / 2 || p.y < 30 || p.y > height - 110))
			move({ ...camera, x: camera.x - dx, y: camera.y + (height - 60) / 2 - p.y });
	}
	const direction: Record<string, Direction> = { ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right' };
	function key(event: KeyboardEvent) {
		if (!active || event.ctrlKey || event.altKey || event.metaKey) return;
		const go = direction[event.key];
		if (go) {
			const boxes = spots.map((p) => ({ x: p.x - 22, y: p.y - 22, w: 44, h: 44 }));
			const i = next(boxes, boxes[spots.indexOf(active)]!, go);
			viewport.querySelectorAll<HTMLButtonElement>('[data-id]')[i]?.focus({ preventScroll: true });
		} else if (event.key === '+' || event.key === '=') zoom(1.4);
		else if (event.key === '-') zoom(1 / 1.4);
		else if (event.key === '0') camera = origin;
		else if (event.key === 'Escape') overview();
		else return;
		event.preventDefault();
		event.stopPropagation();
	}

	/** One finger scrolls the page at fit. After zooming, drag the graph freely. */
	function controls(target: HTMLDivElement) {
		const fingers = new Map<number, PointerEvent>();
		const abort = new AbortController();
		const signal = abort.signal;
		let travel = 0;
		target.addEventListener('pointerdown', (event) => {
			if (event.button !== 0) return;
			travel = fingers.size ? 8 : 0;
			fingers.set(event.pointerId, event);
		}, { signal });
		target.addEventListener('pointermove', (event) => {
			const before = fingers.get(event.pointerId);
			if (!before) return;
			fingers.set(event.pointerId, event);
			const dx = event.clientX - before.clientX, dy = event.clientY - before.clientY;
			travel += Math.hypot(dx, dy);
			if (travel < 6) return;
			target.setPointerCapture(event.pointerId);
			const other = [...fingers.values()].find((e) => e.pointerId !== event.pointerId);
			if (!other) return move({ ...camera, x: camera.x + dx, y: camera.y + dy });
			const rect = target.getBoundingClientRect();
			const spread = (p: PointerEvent) => Math.max(15, Math.hypot(p.clientX - other.clientX, p.clientY - other.clientY));
			zoom(spread(event) / spread(before), other.clientX - rect.left, other.clientY - rect.top);
		}, { signal });
		for (const type of ['pointerup', 'pointercancel', 'lostpointercapture'] as const)
			target.addEventListener(type, (event) => fingers.delete(event.pointerId), { signal });
		target.addEventListener('touchmove', (event) => {
			if (event.touches.length > 1) event.preventDefault();
		}, { signal, passive: false });
		target.addEventListener('click', (event) => {
			if (travel >= 6 && event.detail) event.stopPropagation();
		}, { signal, capture: true });
		target.addEventListener('wheel', (event) => {
			if (!event.ctrlKey && !event.metaKey) return;
			event.preventDefault();
			const rect = target.getBoundingClientRect();
			zoom(Math.exp(-event.deltaY * 0.01), event.clientX - rect.left, event.clientY - rect.top);
		}, { signal, passive: false });
		return () => abort.abort();
	}
</script>

<div class="graph" role="group" aria-label="Connections graph" bind:clientWidth={width} bind:clientHeight={height}>
	<div class={['viewport', { zoomed: camera.k > 1 }]} bind:this={viewport} {@attach controls}>
		{#if width > 0 && height > 0}
			<svg width="100%" height="100%" aria-hidden="true">
				{#each connections as c}
					<line x1={c.a.x} y1={c.a.y} x2={c.b.x} y2={c.b.y}
						class={{ emphasis: c.lit || scene.tracing || (selected && !preview), dashed: c.edge.inferred || c.edge.relation === 'instead' }} />
				{/each}
			</svg>
			{#each connections as c}
				{#if c.label}
					<span class={['relation', { rail: layout.rail }]}
						style:left={(layout.rail ? c.x + 30 : c.x) + 'px'} style:top={c.y + 'px'}
						style:max-width={(layout.rail ? width - 94 : c.w) + 'px'}>
						{c.label}
					</span>
				{/if}
			{/each}
			{#each spots as p (p.id)}
				<button type="button" data-id={p.id} title={describe(p)} aria-label={describe(p)}
					class={['mark', {
						rail: layout.rail, chosen: p.id === selected || p.id === group,
						dim: preview && linked.size && p.id !== hover && !linked.has(p.id) && !scene.tracing
					}]}
					tabindex={active === p ? 0 : -1}
					style:left={p.x + 'px'} style:top={p.y + 'px'} style:--caption={p.w + 'px'}
					onpointerenter={(e) => { if (e.pointerType === 'mouse') hover = p.id; }}
					onpointerleave={() => hover = ''} onfocus={() => focus(p)} onblur={() => hover = ''}
					onkeydown={key} onclick={() => choose(p)}>
					<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d={symbol(p)} /></svg>
					{#if p.count}<span class="count">{p.count}</span>
					{:else if p.findings}<span class={['finding', { urgent: p.urgent }]}>{p.findings}</span>{/if}
					<span class="caption">{p.label}</span>
				</button>
			{/each}
		{/if}
	</div>
	{#if !nodes.length}<p class="empty muted">No matching records</p>{/if}
	{#if nodes.length}<div class="controls">
		{#if group || selected || scene.tracing}
			<button class="button glass" onclick={overview} aria-label="Graph overview">
				<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d={areas.get('/map')} /></svg>
			</button>
		{/if}
		{#if scene.total > PER_PAGE}
			<div class="glass pages">
				<button class="button icon" aria-label="Previous group" disabled={!scene.first}
					onclick={() => page = scene.first - PER_PAGE}>‹</button>
				<span aria-live="polite">{scene.first + 1}–{Math.min(scene.first + PER_PAGE, scene.total)} / {scene.total}</span>
				<button class="button icon" aria-label="Next group" disabled={scene.first + PER_PAGE >= scene.total}
					onclick={() => page = scene.first + PER_PAGE}>›</button>
			</div>
		{/if}
		<div class="glass zoom">
			<button class="button icon" aria-label="Zoom out" disabled={camera.k <= 1} onclick={() => zoom(1 / 1.4)}>−</button>
			<button class="button quiet" onclick={() => camera = origin}>Fit</button>
			<button class="button icon" aria-label="Zoom in" disabled={camera.k >= 2.5} onclick={() => zoom(1.4)}>+</button>
		</div>
	</div>{/if}
</div>

<style>
	.graph {
		position: relative;
		overflow: hidden;
		height: 100%;
		background: radial-gradient(circle, var(--line) 0.8px, transparent 1px) 0 0 / 24px 24px, var(--card);
		border-radius: var(--radius);
		box-shadow: var(--raise);
		container-type: inline-size;
	}
	.empty { padding: 1rem; }
	.viewport {
		position: absolute;
		inset: 0;
		overflow: clip;
		touch-action: pan-y;
		user-select: none;
		-webkit-user-select: none;
	}
	.zoomed, .zoomed .mark { touch-action: none; cursor: grab; }
	.zoomed:active { cursor: grabbing; }
	line { stroke: var(--control-line); stroke-opacity: .68; stroke-width: 1.35; }
	line.emphasis { stroke: var(--accent); stroke-width: 2; stroke-opacity: .92; }
	line.dashed { stroke-dasharray: 4 5; }
	.mark {
		position: absolute;
		display: grid;
		place-content: center;
		width: 44px;
		height: 44px;
		padding: 0;
		border: 0;
		border-radius: 50%;
		background: var(--surface);
		color: var(--accent);
		cursor: pointer;
		box-shadow: var(--raise);
		translate: -50% -50%;
	}
	.mark:is([data-id^='trip:'], [data-id^='project:'], [data-id^='film:'], [data-id^='package:']) { border-radius: 14px; }
	.mark:is(:hover, :focus-visible) { z-index: 1; }
	.mark:not(.chosen):is(:hover, :focus-visible) { background: var(--accent-soft); }
	.mark.chosen {
		background: var(--accent);
		color: var(--on-accent);
		outline: 1.5px solid var(--accent);
		outline-offset: 4px;
	}
	.mark.chosen:focus-visible { outline: 3px solid var(--text); }
	.caption, .relation {
		position: absolute;
		left: 50%;
		top: calc(100% + 5px);
		translate: -50% 0;
		max-width: var(--caption);
		white-space: nowrap;
		text-overflow: ellipsis;
		overflow: hidden;
		width: max-content;
		border-radius: 10px;
		padding: 2px 6px;
		background: var(--glass-strong);
		color: var(--text);
		font-size: .875rem;
		font-weight: 600;
		letter-spacing: -.01em;
		line-height: 1.3;
	}
	.chosen .caption { top: calc(100% + 8px); background: var(--accent); color: var(--on-accent); }
	.mark.rail .caption { left: calc(100% + 12px); top: 50%; translate: 0 -50%; }
	.relation { translate: -50% -50%; pointer-events: none; color: var(--muted); font-size: .75rem; font-weight: 500; }
	.relation.rail { translate: 0 -50%; }
	.count, .finding {
		position: absolute;
		top: -5px;
		left: 72%;
		font-size: .75rem;
		font-weight: 620;
		border-radius: 14px;
		padding: 2px 6px;
		background: var(--accent);
		color: var(--on-accent);
		box-shadow: 0 0 0 2px var(--surface);
	}
	.finding { background: var(--warn-soft); color: var(--warn); }
	.finding.urgent { background: var(--danger-soft); color: var(--danger); }
	.dim { opacity: .46; }
	.controls { position: absolute; inset: auto 8px 8px; display: flex; gap: 6px; justify-content: space-between; }
	.controls .glass {
		background: var(--glass-strong);
		box-shadow: var(--raise);
		border-radius: 26px;
		display: flex;
		align-items: center;
	}
	.controls .button { padding: 0 10px; min-width: var(--target); }
	.controls .icon { font-size: 1.25rem; }
	.zoom { margin-left: auto; }
	.pages { white-space: nowrap; font-size: .75rem; font-variant-numeric: tabular-nums; }
	@container (width < 400px) {
		.pages { position: absolute; inset: 8px 8px auto auto; }
		.controls:has(.pages) { position: static; }
		.controls:has(.pages) .zoom { position: absolute; inset: auto 8px 8px auto; }
		.controls:has(.pages) > button { position: absolute; inset: 8px auto auto 8px; }
	}
	@media (prefers-reduced-motion: no-preference) {
		.mark { transition: background var(--quick), opacity var(--quick), scale var(--quick); }
		.mark:hover { scale: 1.06; }
	}
</style>
