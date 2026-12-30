<script lang="ts">
	import { onMount } from 'svelte';
	import type { Direction } from '../../routes/map/scene.js';
	import Graph from './Graph.svelte';
	import type { Colours, Glance, SpaceScene } from './space/scene.js';
	import { bodiesOf, weave, type Web } from './space/view.js';
	import type { ExploreLink, ExploreNode } from './types.js';

	let { nodes, links, selected, path, onselect, onback }: {
		nodes: ExploreNode[];
		links: ExploreLink[];
		selected: string;
		path: string[];
		onselect: (id: string) => void;
		onback: () => void;
	} = $props();

	/** Pixels of the picture from which the legend has room beside it. */
	const WIDE = 640;
	let canvas = $state<HTMLCanvasElement>();
	let names = $state<HTMLElement>();
	let probe = $state<HTMLElement>();
	let card = $state<HTMLElement>();
	let scene = $state.raw<SpaceScene>();
	let placed = $state.raw<{ web: Web; places: Float32Array }>();
	let problem = $state('');
	let hidden = $state.raw<ReadonlySet<string>>(new Set());
	let linkedOnly = $state(false);
	let open = $state(false);
	let legend = $state<HTMLElement>();
	let at = $state(-1);

	const web = $derived(weave(nodes, links));
	const areas = $derived.by(() => {
		const counts = new Map<string, number>();
		for (const area of web.areas) counts.set(area, (counts.get(area) ?? 0) + 1);
		return [...counts].map(([name, count]) => ({ name, count })).sort((a, b) => b.count - a.count || a.name.localeCompare(b.name));
	});
	const alone = $derived(web.around.some((a) => !a.length));
	const findings = $derived(nodes.some((n) => n.findings && !n.urgent));
	const urgent = $derived(nodes.some((n) => n.urgent));
	/** The scene counts in the records that it shows, which can be older than the ones that are still being arranged. */
	const drawn = $derived(placed?.web ?? web);
	const pointed = $derived(drawn.nodes[at]);
	const empty = $derived(areas.length > 0 && areas.every((a) => hidden.has(a.name)));
	const linked = (count: number) => (count === 1 ? '1 link' : `${count} links`);

	/** The browser resolves light and dark. The scene needs plain numbers. */
	function colours(): Colours {
		const read = (value: string, area = '') => {
			probe!.dataset.area = area;
			probe!.style.color = value;
			return getComputedStyle(probe!).color;
		};
		return {
			accent: read('var(--accent)'), warn: read('var(--warn)'), danger: read('var(--danger)'), text: read('var(--text)'),
			areas: new Map(areas.map(({ name }) => [name, read('var(--hue)', name)])),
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
		open = canvas!.clientWidth >= WIDE;
		const dark = matchMedia('(prefers-color-scheme: dark)');
		const repaint = () => scene?.setColours(colours());
		const theme = new MutationObserver(repaint);
		(async () => {
			const { SpaceScene } = await import('./space/scene.js');
			if (gone) return;
			scene = new SpaceScene(canvas!, names!, colours(), {
				select: (id) => onselect(id),
				glance: show,
				lost: () => fail('The graphics card stopped the 3D view, so this is the flat graph.')
			});
			dark.addEventListener('change', repaint);
			theme.observe(document.documentElement, { attributeFilter: ['data-theme'] });
		})().catch((error) => {
			console.warn(error);
			if (!gone) fail('This browser cannot draw in 3D, so this is the flat graph.');
		});
		return () => {
			gone = true;
			dark.removeEventListener('change', repaint);
			theme.disconnect();
			scene?.dispose();
		};
	});

	/** The places come from a worker, so the page answers while it works. The same records keep their places. */
	$effect(() => {
		const now = web;
		const worker = new Worker(new URL('./space/layout.worker.ts', import.meta.url), { type: 'module' });
		worker.onmessage = ({ data }: MessageEvent<Float32Array>) => (placed = { web: now, places: data });
		worker.onerror = () => fail('The 3D view could not arrange the records, so this is the flat graph.');
		worker.postMessage({ bodies: bodiesOf(now), pairs: now.pairs });
		return () => worker.terminate();
	});
	$effect(() => {
		if (!scene || !placed) return;
		scene.setColours(colours());
		scene.setWeb(placed.web, placed.places);
	});
	/** An open legend beside the picture needs its own room. On a phone it lies over it, and the buttons get the room. */
	$effect(() => {
		if (!scene || !legend || !canvas) return;
		const wide = canvas.clientWidth >= WIDE;
		scene.setInset({ left: wide && open ? legend.offsetLeft + legend.offsetWidth : 0, bottom: wide ? 0 : 52 });
	});
	$effect(() => scene?.setLook({ selected, path, hidden, linkedOnly }));

	/** Follows the record while the view turns. */
	function show(glance: Glance | null) {
		at = glance?.node ?? -1;
		if (!glance || !card || !canvas) return;
		const { clientWidth: width, clientHeight: height } = canvas;
		const left = glance.x + glance.r + 12 + 240 > width;
		const x = left ? Math.max(8, glance.x - glance.r - 12) : glance.x + glance.r + 12;
		card.style.transform = `translate(${x.toFixed(1)}px, ${Math.min(height - 60, Math.max(48, glance.y)).toFixed(1)}px) translate(${left ? '-100%' : '0'}, -50%)`;
	}
	function toggle(area: string) {
		const next = new Set(hidden);
		if (!next.delete(area)) next.add(area);
		hidden = next;
	}

	const ways: Record<string, Direction> = { ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right' };
	function key(event: KeyboardEvent) {
		if (!scene || event.ctrlKey || event.altKey || event.metaKey) return;
		const way = ways[event.key];
		// Without a record in this direction, the page scrolls.
		if (way) {
			if (!scene.walk(way)) return;
		} else if (event.key === 'Enter') scene.enter();
		else if (event.key === '+' || event.key === '=') scene.zoom(1.4);
		else if (event.key === '-') scene.zoom(1 / 1.4);
		else if (event.key === '0') scene.reset();
		else if (event.key === 'Escape') onback();
		else return;
		event.preventDefault();
		event.stopPropagation();
	}
</script>

{#if problem}
	<div class="flat">
		<p class="small" role="status">{problem}</p>
		<Graph {nodes} {links} {selected} {path} {onselect} />
	</div>
{:else}
	<div class="space" data-ready={scene && placed ? '' : undefined}>
		<span bind:this={probe} hidden></span>
		<!-- An application, so that a screen reader leaves the arrow keys to it. The list has the same records and links. -->
		<!-- svelte-ignore a11y_no_noninteractive_tabindex, a11y_no_interactive_element_to_noninteractive_role -->
		<canvas bind:this={canvas} tabindex="0" role="application" aria-label="{nodes.length} records and their links in 3D" aria-describedby="space-help" onkeydown={key}></canvas>
		<div class="names" bind:this={names} aria-hidden="true"></div>
		<div class={['card glass', { on: pointed && pointed.id !== selected }]} bind:this={card} aria-hidden="true">
			{#if pointed}
				<strong>{pointed.label}</strong>
				<span class="small"><i data-area={drawn.areas[at]}></i>{pointed.kind}{#if pointed.detail}&ensp;{pointed.detail}{/if}</span>
				<span class="small muted">
					{linked(drawn.around[at]!.length)}{#if pointed.findings}&ensp;·&ensp;{pointed.findings} {pointed.findings === 1 ? 'finding' : 'findings'}{pointed.urgent ? ', urgent' : ''}{/if}
				</span>
			{/if}
		</div>
		{#if !placed}<p class="over small muted" role="status">Arranging {nodes.length} records…</p>
		{:else if empty}<p class="over small muted" role="status">Every kind is hidden.</p>{/if}

		<details class="legend glass" bind:open bind:this={legend}>
			<summary>Kinds{#if hidden.size}<span class="muted small">{hidden.size} hidden</span>{/if}</summary>
			<div class="kinds" role="group" aria-label="Kinds to show">
				{#each areas as { name, count } (name)}
					<button type="button" aria-pressed={!hidden.has(name)} onclick={() => toggle(name)}>
						<i data-area={name}></i><span>{name}</span><span class="number muted">{count}</span>
					</button>
				{/each}
			</div>
			{#if alone || findings || urgent}
				<div class="more">
					{#if alone}
						<label><input type="checkbox" bind:checked={linkedOnly} />Only linked records</label>
					{/if}
					{#if findings || urgent}
						<p class="small muted">
							{#if findings}<span><svg viewBox="0 0 16 16" class="warn" aria-hidden="true"><circle cx="8" cy="8" r="6" stroke-dasharray="3.6 2.7" /></svg>Finding</span>{/if}
							{#if urgent}<span><svg viewBox="0 0 16 16" class="danger" aria-hidden="true"><circle cx="8" cy="8" r="6" /><circle cx="12.4" cy="3.6" r="2" class="full" /></svg>Urgent</span>{/if}
						</p>
					{/if}
				</div>
			{/if}
		</details>
		<div class="controls">
			<div class="glass zoom">
				<button class="button icon" aria-label="Zoom out" onclick={() => scene?.zoom(1 / 1.5)}>−</button>
				<button class="button quiet" onclick={() => scene?.reset()}>Fit</button>
				<button class="button icon" aria-label="Zoom in" onclick={() => scene?.zoom(1.5)}>+</button>
			</div>
		</div>
		<p id="space-help" class="visually-hidden">
			The arrow keys go to the next record along the links, Enter selects it and Escape goes back. Plus, minus and 0 zoom. The List view has the same records.
		</p>
		<p class="visually-hidden" role="status">{pointed ? `${pointed.label}, ${pointed.kind}, ${linked(drawn.around[at]!.length)}` : ''}</p>
	</div>
{/if}

<style>
	.flat {
		display: grid;
		grid-template-rows: auto minmax(0, 1fr);
		height: 100%;
	}
	.flat p {
		padding: 0.75rem 1rem;
	}
	.space {
		position: relative;
		overflow: hidden;
		height: 100%;
		border-radius: var(--radius);
		background: radial-gradient(ellipse 75% 70% at 50% 46%, light-dark(rgb(255 255 255 / 0.62), rgb(86 150 160 / 0.13)), transparent),
			light-dark(rgb(255 255 255 / 0.2), rgb(3 10 14 / 0.42));
		box-shadow: var(--raise);
	}
	/* Calm colours beside the one accent. They name a kind and never a state. The legend and the names say the same. */
	.space :global([data-area]) {
		--hue: light-dark(#6d8591, #a5bac4);
	}
	.space :global(:is([data-area='Trips'], [data-area='Projects'])) {
		--hue: light-dark(#12757c, #7fe0dd);
	}
	.space :global(:is([data-area='Places'], [data-area='Devices'])) {
		--hue: light-dark(#478a62, #97d6a6);
	}
	.space :global([data-area='People']) {
		--hue: light-dark(#b5627d, #f2abc0);
	}
	.space :global(:is([data-area='Films'], [data-area='Technologies'])) {
		--hue: light-dark(#6f63b8, #b9aef5);
	}
	.space :global([data-area='Film locations']) {
		--hue: light-dark(#9187b0, #a79fc6);
	}
	.space :global(:is([data-area='Gear'], [data-area='Packages'])) {
		--hue: light-dark(#4a7fb0, #97c1ea);
	}
	.space :global([data-area='Rooms']) {
		--hue: light-dark(#a07a47, #dcbe90);
	}
	.space :global([data-area='Goals']) {
		--hue: light-dark(#b08222, #eccb7c);
	}
	.space :global([data-area='Tasks']) {
		--hue: light-dark(#76873a, #c5d48a);
	}
	.space :global([data-area='Events']) {
		--hue: light-dark(#a05a99, #dfa6da);
	}
	canvas {
		position: absolute;
		inset: 0;
		width: 100%;
		height: 100%;
		/* A finger turns the view. The page around it scrolls, and the stage always leaves some of it. */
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
		text-shadow: 0 0 3px var(--bg), 0 0 6px var(--bg), 0 0 10px var(--bg);
	}
	.names :global(span[data-on]) {
		opacity: 1;
	}
	.names :global(span[data-group]) {
		background: light-dark(rgb(250 253 253 / 0.72), rgb(10 20 25 / 0.62));
		color: color-mix(in oklab, var(--hue) 45%, var(--text));
		font-size: 0.875rem;
		font-weight: 640;
		line-height: 1.5rem;
		text-shadow: none;
	}
	.names :global(span[data-chosen]) {
		background: var(--accent);
		color: var(--on-accent);
		font-weight: 620;
		text-shadow: none;
	}
	i {
		display: inline-block;
		flex: none;
		width: 0.625rem;
		height: 0.625rem;
		border-radius: 50%;
		background: radial-gradient(circle at 34% 30%, color-mix(in oklab, var(--hue), white 55%), var(--hue) 62%);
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
	.legend {
		position: absolute;
		bottom: 0.625rem;
		left: 0.625rem;
		max-width: calc(100% - 1.25rem);
		max-height: calc(100% - 1.25rem);
		overflow: auto;
		border-radius: 1.375rem;
		background: var(--glass);
		box-shadow: var(--raise);
		font-size: 0.875rem;
	}
	summary {
		display: flex;
		align-items: center;
		gap: 0.375rem;
		min-height: 2.75rem;
		padding: 0 1rem 0 0.875rem;
		font-weight: 580;
		cursor: pointer;
	}
	.legend[open] {
		width: 12.5rem;
		background: var(--glass-strong);
	}
	.kinds {
		display: grid;
		padding: 0 0.375rem 0.375rem;
	}
	.kinds button {
		display: grid;
		grid-template-columns: auto minmax(0, 1fr) auto;
		align-items: center;
		gap: 0.625rem;
		min-height: max(1.75rem, calc(var(--target) - 0.5rem));
		padding: 0 0.625rem;
		border: 0;
		border-radius: 0.875rem;
		background: none;
		text-align: left;
		cursor: pointer;
	}
	.kinds button[aria-pressed='false'] {
		color: var(--muted);
	}
	.kinds button[aria-pressed='false'] i {
		background: none;
		box-shadow: inset 0 0 0 1.5px var(--control-line);
	}
	.kinds button[aria-pressed='false'] span:nth-child(2) {
		text-decoration: line-through;
		text-decoration-color: var(--control-line);
	}
	@media (hover: hover) {
		.kinds button:hover {
			background: var(--fill);
		}
	}
	.more {
		display: grid;
		gap: 0.375rem;
		margin: 0 1rem;
		padding: 0.625rem 0 0.75rem;
		border-top: 1px solid var(--line);
	}
	.more label {
		display: flex;
		align-items: center;
		gap: 0.5rem;
		min-height: calc(var(--target) - 0.5rem);
		cursor: pointer;
	}
	.more input {
		accent-color: var(--accent);
	}
	.more p {
		display: flex;
		gap: 1rem;
	}
	.more p span {
		display: inline-flex;
		align-items: center;
		gap: 0.375rem;
	}
	.more svg {
		width: 1rem;
		height: 1rem;
		fill: none;
		stroke: currentColor;
		stroke-width: 1.75;
	}
	.warn {
		color: var(--warn);
	}
	.danger {
		color: var(--danger);
	}
	.full {
		fill: currentColor;
	}
	.controls {
		position: absolute;
		right: 0.5rem;
		bottom: 0.5rem;
	}
	.zoom {
		display: flex;
		align-items: center;
		border-radius: 1.625rem;
		background: var(--glass-strong);
		box-shadow: var(--raise);
	}
	.zoom .button {
		min-width: var(--target);
		padding: 0 0.625rem;
	}
	.zoom .icon {
		font-size: 1.25rem;
	}
	.names :global(span),
	.card {
		transition: opacity 200ms ease-out;
	}
</style>
