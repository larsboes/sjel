<script lang="ts">
	import { onMount, type Snippet } from 'svelte';
	import type { Direction } from '../../routes/map/scene.js';
	import Graph from './Graph.svelte';
	import type { Region } from './arrange.js';
	import './hues.css';
	import { reason } from './relations.js';
	import type { Colours, Glance, SpaceScene } from './space/scene.js';
	import { bodiesOf, weave, type Point, type Web } from './space/view.js';
	import type { ExploreLink, ExploreNode } from './types.js';

	let { nodes, links, regions, shown, sources, found, selected, path, ways, flat = $bindable(), onselect, onback, children }: {
		nodes: ExploreNode[];
		links: ExploreLink[];
		/** Where the records stand, when it is not by their kind. */
		regions?: ReadonlyMap<string, Region>;
		/** The records and the sources of links that the filters let through. The others keep their places. */
		shown: ReadonlySet<string>;
		sources: number;
		/** What a search found. The rest recedes. */
		found?: ReadonlySet<string>;
		selected: string;
		path: string[];
		/** From the selected tool to what it reaches. */
		ways?: string[][];
		flat: boolean;
		onselect: (id: string) => void;
		onback: () => void;
		/** What the page puts into the upper left corner. */
		children?: Snippet;
	} = $props();

	/** Pixels of the picture from which the buttons do not cover it. */
	const WIDE = 640;
	/** Names in the list of a drawn area before its last line counts the rest. */
	const LISTED = 60;
	let canvas = $state<HTMLCanvasElement>();
	let names = $state<HTMLElement>();
	let probe = $state<HTMLElement>();
	let card = $state<HTMLElement>();
	let controls = $state<HTMLElement>();
	let depth = $state<HTMLElement>();
	let corner = $state<HTMLElement>();
	let list = $state<HTMLElement>();
	let scene = $state.raw<SpaceScene>();
	let placed = $state.raw<{ web: Web; places: Float32Array; flat: boolean }>();
	let problem = $state('');
	let glance = $state.raw<Glance | null>(null);
	let drawing = $state(false);
	let shape = $state.raw<Point[]>([]);
	/** The records inside of the drawn area. */
	let area = $state.raw<string[]>([]);

	const web = $derived(weave(nodes, links, regions));
	const kinds = $derived([...new Set(web.areas)]);
	/** The scene counts in the records that it shows, which can be older than the ones that are still being arranged. */
	const drawn = $derived(placed?.web ?? web);
	const pointed = $derived(glance && 'node' in glance ? drawn.nodes[glance.node] : undefined);
	const held = $derived(glance && 'line' in glance ? drawn.links[glance.line] : undefined);
	const around = $derived(pointed ? drawn.around[drawn.index.get(pointed.id)!]!.filter(({ line }) => drawn.sources[line]! & sources).length : 0);
	const inside = $derived(area.flatMap((id) => { const at = web.index.get(id); return at === undefined || !shown.has(id) ? [] : [{ ...web.nodes[at]!, area: web.areas[at]! }]; }));
	const linked = (count: number) => (count === 1 ? '1 link' : `${count} links`);
	const labelOf = (id: string) => drawn.nodes[drawn.index.get(id)!]?.label;

	/** The browser resolves light and dark. The scene needs plain numbers. */
	function colours(): Colours {
		const read = (value: string, area = '') => {
			probe!.dataset.area = area;
			probe!.style.color = value;
			return getComputedStyle(probe!).color;
		};
		return {
			accent: read('var(--accent)'), warn: read('var(--warn)'), danger: read('var(--danger)'), text: read('var(--text)'),
			areas: new Map(kinds.map((name) => [name, read('var(--hue)', name)])),
			dark: read('light-dark(#ffffff, #000000)') === 'rgb(0, 0, 0)'
		};
	}
	const fail = (reason: string) => {
		scene?.dispose();
		scene = undefined;
		problem = reason;
	};

	onMount(() => {
		let gone = false;
		const dark = matchMedia('(prefers-color-scheme: dark)');
		const repaint = () => scene?.setColours(colours());
		const theme = new MutationObserver(repaint);
		(async () => {
			const { SpaceScene } = await import('./space/scene.js');
			if (gone) return;
			scene = new SpaceScene(canvas!, names!, colours(), {
				select: (id) => onselect(id),
				glance: show,
				drawing: (points) => (shape = [...points]),
				drawn: (ids) => ([area, drawing] = [ids, false]),
				lost: () => fail('The graphics card stopped the picture, so this is the small graph.')
			});
			dark.addEventListener('change', repaint);
			theme.observe(document.documentElement, { attributeFilter: ['data-theme'] });
		})().catch((error) => {
			console.warn(error);
			if (!gone) fail('This browser cannot draw the whole graph, so this is the small one.');
		});
		return () => {
			gone = true;
			dark.removeEventListener('change', repaint);
			theme.disconnect();
			scene?.dispose();
		};
	});

	/** The places of the plane and of the space, so that a change between them does not work them out again. */
	const known = new WeakMap<Web, Map<boolean, Float32Array>>();
	/** The places come from a worker, so the page answers while it works. The same records keep their places. */
	$effect(() => {
		const [now, plane] = [web, flat];
		const places = known.get(now)?.get(plane);
		if (places) {
			placed = { web: now, places, flat: plane };
			return;
		}
		const worker = new Worker(new URL('./space/layout.worker.ts', import.meta.url), { type: 'module' });
		worker.onmessage = ({ data }: MessageEvent<Float32Array>) => {
			known.set(now, (known.get(now) ?? new Map()).set(plane, data));
			placed = { web: now, places: data, flat: plane };
		};
		worker.onerror = () => fail('The page could not arrange the records, so this is the small graph.');
		worker.postMessage({ bodies: bodiesOf(now), pairs: now.pairs, flat: plane });
		return () => worker.terminate();
	});
	$effect(() => {
		if (!scene || !placed) return;
		scene.setColours(colours());
		scene.setWeb(placed.web, placed.places, placed.flat);
	});
	/** On a phone the buttons lie over the picture, so it leaves them some room. A selection can change them. */
	$effect(() => {
		if (!scene || !controls || !depth || !corner) return;
		const box = ({ offsetLeft, offsetTop, offsetWidth: w, offsetHeight: h }: HTMLElement, key: string) => ({ key, x: offsetLeft + w / 2, y: offsetTop, w, h });
		void [flat, selected, nodes];
		scene.setCovered(canvas!.clientWidth >= WIDE ? 76 : 124, [box(controls, '@controls'), box(depth, '@depth'), box(list ?? corner, '@corner')]);
	});
	$effect(() => scene?.setLook({ selected, path, ways, shown, sources, found: area.length ? new Set(area) : found }));
	$effect(() => scene?.setDrawing(drawing && flat));

	/** Follows the record while the view moves. */
	function show(next: Glance | null) {
		glance = next;
		if (!next || !card || !canvas) return;
		const { clientWidth: width, clientHeight: height } = canvas;
		const left = next.x + next.r + 12 + 260 > width;
		const x = left ? Math.max(8, next.x - next.r - 12) : next.x + next.r + 12;
		card.style.transform = `translate(${x.toFixed(1)}px, ${Math.min(height - 60, Math.max(48, next.y)).toFixed(1)}px) translate(${left && next.x > 280 ? '-100%' : '0'}, -50%)`;
	}
	function choose(id: string) {
		area = [];
		onselect(id);
	}

	const arrows: Record<string, Direction> = { ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right' };
	function key(event: KeyboardEvent) {
		if (!scene || event.ctrlKey || event.altKey || event.metaKey) return;
		const way = arrows[event.key];
		// Without a record in this direction, the page scrolls.
		if (way) {
			if (!scene.walk(way)) return;
		} else if (event.key === 'Enter') scene.enter();
		else if (event.key === '+' || event.key === '=') scene.zoom(1.4);
		else if (event.key === '-') scene.zoom(1 / 1.4);
		else if (event.key === '0') scene.reset();
		else if (event.key === 'Escape') {
			if (drawing || area.length) [drawing, area] = [false, []];
			else onback();
		} else return;
		event.preventDefault();
		event.stopPropagation();
	}
</script>

{#if problem}
	<div class="small-graph">
		<p class="small" role="status">{problem}</p>
		<Graph nodes={nodes.filter((n) => shown.has(n.id))} links={links.filter((l) => shown.has(l.from) && shown.has(l.to))} {selected} {path} {onselect} />
	</div>
{:else}
	<div class="space hues" data-ready={scene && placed?.flat === flat ? '' : undefined}>
		<span bind:this={probe} hidden></span>
		<!-- An application, so that a screen reader leaves the arrow keys to it. The list has the same records and links. -->
		<!-- svelte-ignore a11y_no_noninteractive_tabindex, a11y_no_interactive_element_to_noninteractive_role -->
		<canvas bind:this={canvas} tabindex="0" role="application" aria-label="{nodes.length} records and their links{flat ? '' : ' in 3D'}" aria-describedby="space-help" onkeydown={key}></canvas>
		<div class="names" bind:this={names} aria-hidden="true"></div>
		{#if shape.length}<svg class="shape" aria-hidden="true"><path d="M{shape.map((p) => `${p.x.toFixed(1)} ${p.y.toFixed(1)}`).join('L')}Z" /></svg>{/if}
		<div class={['card glass', { on: held || (pointed && pointed.id !== selected) }]} bind:this={card} aria-hidden="true">
			{#if pointed}
				<strong>{pointed.label}</strong>
				<span class="small"><i data-area={drawn.areas[drawn.index.get(pointed.id)!]}></i>{pointed.kind}{#if pointed.detail}&ensp;{pointed.detail}{/if}</span>
				<span class="small muted">
					{linked(around)}{#if pointed.findings}&ensp;·&ensp;{pointed.findings} {pointed.findings === 1 ? 'finding' : 'findings'}{pointed.urgent ? ', urgent' : ''}{/if}
				</span>
			{:else if held}
				{#each held.slice(0, 4) as link}<strong>{reason(link)}</strong>{/each}
				{#if held.length > 4}<span class="small muted">and {held.length - 4} more</span>{/if}
				<span class="small muted">{labelOf(held[0]!.from)} → {labelOf(held[0]!.to)}</span>
			{/if}
		</div>
		{#if !placed}<p class="over small muted" role="status">Arranging {nodes.length} records…</p>
		{:else if !shown.size}<p class="over small muted" role="status">The filter hides every record.</p>
		{:else if drawing}<p class="hint small glass" role="status">Draw around records</p>{/if}

		<div class="corner" bind:this={corner}>{#if !area.length}{@render children?.()}{/if}</div>
		{#if area.length}
			<section class="inside glass" bind:this={list} aria-label="Inside the drawn area">
				<header>
					<h3>{inside.length} {inside.length === 1 ? 'record' : 'records'}</h3>
					<button class="button icon" aria-label="Close the list" onclick={() => (area = [])}>
						<svg viewBox="0 0 24 24" class="icon" aria-hidden="true"><path d="m6 6 12 12M18 6 6 18" /></svg>
					</button>
				</header>
				<ul>
					{#each inside.slice(0, LISTED) as one (one.id)}
						<li><button onclick={() => choose(one.id)}><i data-area={one.area}></i><span>{one.label}</span></button></li>
					{/each}
					{#if inside.length > LISTED}<li class="small muted">and {inside.length - LISTED} more</li>{/if}
				</ul>
			</section>
		{/if}
		<div class="segments glass depth" bind:this={depth} role="radiogroup" aria-label="Dimensions">
			<label><input type="radio" name="depth" value={true} bind:group={flat} />2D</label>
			<label><input type="radio" name="depth" value={false} bind:group={flat} />3D</label>
		</div>
		<div class="controls glass" bind:this={controls}>
			{#if flat}
				<button class="button icon" aria-label="Draw around records" title="Draw around records (Shift and drag)" aria-pressed={drawing} onclick={() => (drawing = !drawing)}>
					<svg viewBox="0 0 24 24" class="icon" aria-hidden="true"><ellipse cx="12.5" cy="10" rx="8.5" ry="5.5" stroke-dasharray="3.2 2.6" /><path d="M7 14.5c-2 .6-2.6 2-1.3 2.8s2.3.9 1.800 3.200" /></svg>
				</button>
			{/if}
			<button class="button icon" aria-label="Zoom out" onclick={() => scene?.zoom(1 / 1.6)}>−</button>
			<button class="button quiet" onclick={() => scene?.reset()}>Fit</button>
			<button class="button icon" aria-label="Zoom in" onclick={() => scene?.zoom(1.6)}>+</button>
		</div>
		<p id="space-help" class="visually-hidden">
			The arrow keys go to the next record along the links, Enter selects it and Escape goes back. Plus, minus and 0 zoom. The List view has the same records.
		</p>
		<p class="visually-hidden" role="status">{pointed ? `${pointed.label}, ${pointed.kind}, ${linked(around)}` : ''}</p>
	</div>
{/if}

<style>
	.small-graph {
		display: grid;
		grid-template-rows: auto minmax(0, 1fr);
		height: 100%;
	}
	.small-graph p {
		padding: 0.75rem 1rem;
	}
	.space {
		/* What surrounds a name, so that it reads on points and lines. */
		--halo: light-dark(#f4f9fa, #0b1a20);
		position: relative;
		overflow: hidden;
		height: 100%;
		border-radius: var(--radius);
		background: radial-gradient(ellipse 75% 70% at 50% 46%, light-dark(rgb(255 255 255 / 0.62), rgb(70 140 170 / 0.12)), transparent),
			linear-gradient(155deg, light-dark(rgb(255 255 255 / 0.2), rgb(6 34 42 / 0.62)), light-dark(rgb(255 255 255 / 0.2), rgb(13 14 38 / 0.66)));
		box-shadow: var(--raise);
	}
	canvas {
		position: absolute;
		inset: 0;
		width: 100%;
		height: 100%;
		/* A finger moves the view. The page around it scrolls, and the stage always leaves some of it. */
		touch-action: none;
		user-select: none;
		-webkit-user-select: none;
		cursor: grab;
	}
	canvas:active {
		cursor: grabbing;
	}
	canvas:focus-visible {
		border-radius: var(--radius);
		outline-offset: -2px;
	}
	.names {
		position: absolute;
		inset: 0;
		overflow: hidden;
		border-radius: inherit;
		pointer-events: none;
	}
	.names :global(span) {
		position: absolute;
		top: 0;
		left: 0;
		max-width: 11.875rem;
		padding: 0 0.4375rem;
		overflow: hidden;
		border-radius: 0.6875rem;
		color: var(--text);
		font-size: 0.8125rem;
		font-weight: 560;
		line-height: 1.3125rem;
		letter-spacing: -0.005em;
		text-overflow: ellipsis;
		white-space: nowrap;
		opacity: 0;
		text-shadow: 0 0 2px var(--halo), 0 0 5px var(--halo), 0 0 9px var(--halo);
	}
	.names :global(span[data-on]) {
		opacity: 1;
	}
	.names :global(span[data-on][data-quiet]) {
		opacity: 0.45;
	}
	.names :global(span[data-group]) {
		color: color-mix(in oklab, var(--hue) 38%, var(--text));
		font-size: 0.875rem;
		font-weight: 660;
		line-height: 1.5;
		letter-spacing: -0.015em;
		text-shadow: 0 0 2px var(--halo), 0 0 5px var(--halo), 0 0 9px var(--halo), 0 0 16px var(--halo);
	}
	.names :global(span[data-chosen]) {
		background: var(--accent);
		color: var(--on-accent);
		font-weight: 620;
		text-shadow: none;
	}
	.card {
		position: absolute;
		top: 0;
		left: 0;
		display: grid;
		gap: 0.125rem;
		width: max-content;
		max-width: 15rem;
		padding: 0.625rem 0.875rem;
		border-radius: 1.125rem;
		background: var(--glass-strong);
		box-shadow: var(--shadow);
		opacity: 0;
		pointer-events: none;
	}
	.card.on {
		opacity: 1;
	}
	.card strong {
		font-weight: 620;
		line-height: 1.25;
		overflow-wrap: anywhere;
	}
	.card .small {
		font-size: 0.8125rem;
	}
	.card i {
		margin-right: 0.375rem;
	}
	.over {
		position: absolute;
		inset: 48% 1rem auto;
		text-align: center;
		pointer-events: none;
	}
	.shape {
		position: absolute;
		inset: 0;
		width: 100%;
		height: 100%;
		pointer-events: none;
	}
	.shape path {
		fill: color-mix(in oklab, var(--accent) 9%, transparent);
		stroke: var(--accent);
		stroke-width: 1.5;
		stroke-dasharray: 5 4;
		stroke-linejoin: round;
	}
	.hint {
		position: absolute;
		top: 0.625rem;
		left: 50%;
		translate: -50%;
		padding: 0.375rem 0.875rem;
		border-radius: 2rem;
		background: var(--glass-strong);
		box-shadow: var(--raise);
	}
	.inside {
		position: absolute;
		top: 0.625rem;
		bottom: 4rem;
		left: 0.625rem;
		display: grid;
		grid-template-rows: auto minmax(0, 1fr);
		width: min(15.5rem, 62%);
		height: fit-content;
		max-height: calc(100% - 4.625rem);
		border-radius: 1.375rem;
		background: var(--glass-strong);
		box-shadow: var(--shadow);
	}
	.inside header {
		display: flex;
		align-items: center;
		justify-content: space-between;
		padding: 0.25rem 0.25rem 0 1rem;
	}
	.inside ul {
		overflow: auto;
		padding: 0 0.375rem 0.5rem;
		scrollbar-width: thin;
	}
	.inside li.small {
		padding: 0.5rem 0.625rem;
	}
	.inside li button {
		display: flex;
		align-items: center;
		gap: 0.625rem;
		width: 100%;
		min-height: var(--target);
		padding: 0.25rem 0.625rem;
		border: 0;
		border-radius: 0.875rem;
		background: none;
		text-align: left;
		font-size: 0.9375rem;
		line-height: 1.25;
		cursor: pointer;
	}
	.inside li button:hover {
		background: var(--fill);
	}
	.corner {
		position: absolute;
		top: 0.625rem;
		left: 0.625rem;
		max-width: calc(100% - 9.5rem);
	}
	.depth {
		position: absolute;
		top: 0.625rem;
		right: 0.625rem;
		border-radius: 1.5rem;
		background: var(--glass);
		box-shadow: var(--raise);
	}
	.controls {
		position: absolute;
		right: 0.625rem;
		bottom: 0.625rem;
		display: flex;
		align-items: center;
		border-radius: 1.625rem;
		background: var(--glass);
		box-shadow: var(--raise);
	}
	.controls .button {
		min-width: var(--target);
		padding: 0 0.625rem;
	}
	.controls .icon {
		font-size: 1.25rem;
	}
	.controls [aria-pressed='true'] {
		background: var(--accent);
		color: var(--on-accent);
	}
	.names :global(span),
	.card {
		transition: opacity 200ms ease-out;
	}
</style>
