<script lang="ts">
	import { tick, untrack } from 'svelte';
	import { goto } from '$app/navigation';
	import type { Focus, Region } from '#lib/server/map/map.js';
	import { someOf } from '#lib/ui/text.js';
	import {
		fit,
		fitText,
		focusScene,
		limit,
		linesFrom,
		NARROW,
		naturalHeight,
		next,
		overviewScene,
		READABLE,
		reveal,
		START,
		zoomAt,
		type Box,
		type Camera,
		type Direction,
		type Placed,
		type Scene
	} from './scene.js';

	type Props = {
		regions: Region[];
		links: [string, string][];
		focus: Focus | null;
		/** When set, dims overview nodes whose IDs are not in the set. */
		matched?: Set<string> | null;
		/** The address of one node, or of the whole drawing. */
		hrefOf: (id?: string) => string;
	};
	let { regions, links, focus, matched = null, hrefOf }: Props = $props();

	/** One node as it is drawn now. `s` is the size of its text, `o` how visible it is. */
	type Drawn = Box & { s: number; o: number; item: Placed };

	let svg = $state<SVGSVGElement>();
	let width = $state(0);
	let stageHeight = $state(0);
	let camera = $state.raw<Camera>({ x: 0, y: 0, k: 1 });
	let drawn = $state.raw<Drawn[]>([]);
	/** How far the change to a new scene is, from 0 to 1. The lines and titles follow the nodes. */
	let progress = $state(1);
	/** The one node that Tab reaches. The arrow keys move on from it. */
	let current = $state('');
	let gliding = 0;

	const DURATION = 420;
	const calm = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
	const mix = (a: number, b: number, t: number) => a + (b - a) * t;

	const coarse = typeof matchMedia === 'function' && matchMedia('(pointer: coarse)').matches;
	const narrow = $derived(width > 0 && width < NARROW);
	const scene = $derived<Scene | null>(
		width && stageHeight
			? focus
				? focusScene(focus, width)
				: overviewScene(regions, width, narrow ? 700 : stageHeight, coarse)
			: null
	);
	/** On a phone the map is as tall as its content, so the page is the only thing that scrolls. */
	const height = $derived(narrow && scene ? naturalHeight(scene, width) : stageHeight);
	/** The first view keeps the labels readable. The other one shows everything, however small. */
	const startView = $derived(
		scene ? fit(scene.bounds, width, height, focus ? 1 : START) : { x: 0, y: 0, k: 1 }
	);
	const wholeView = $derived(scene ? fit(scene.bounds, width, height) : startView);
	const readable = $derived(camera.k >= READABLE);
	const differs = (a: Camera, b: Camera) =>
		Math.abs(a.k - b.k) > 0.01 || Math.abs(a.x - b.x) + Math.abs(a.y - b.y) > 4;
	const moved = $derived(differs(camera, wholeView));

	// --- What one node of the overview connects to ---

	/** The node under the pointer, with the focus, or tapped once. */
	let lit = $state('');
	/** A tap has no pointer that stays, so a bar says what was tapped and opens it. */
	let tapped = $state(false);
	const ends = $derived(
		new Set(!focus && lit ? links.flatMap(([a, b]) => (a === lit ? [b] : b === lit ? [a] : [])) : [])
	);
	const litNode = $derived(focus ? undefined : scene?.placed.find((p) => p.id === lit)?.node);
	const litLines = $derived(scene && litNode ? linesFrom(scene, lit, ends) : []);
	/** The most used ones first, because on a phone they can be outside the screen. */
	const connected = $derived(
		(scene?.placed ?? [])
			.filter((p) => ends.has(p.id))
			.sort((a, b) => Number(b.count) - Number(a.count))
			.map((p) => p.node.label)
	);
	const isDim = (id: string) =>
		(Boolean(litNode) && id !== lit && !ends.has(id)) || (!focus && matched !== null && !matched.has(id));
	const hasAlert = (node: Placed['node']) =>
		node.findings > 0 ||
		('updates' in node && Number(node.updates) > 0) ||
		('decisions' in node && Number(node.decisions) > 0);
	function light(id: string, byTap = false) {
		lit = id;
		tapped = byTap && Boolean(id);
	}
	$effect(() => {
		if (focus) light('');
	});

	/** Runs `step` with an eased 0 to 1. A new run replaces the one before. */
	function glide(step: (t: number) => void, done?: () => void) {
		cancelAnimationFrame(gliding);
		if (calm() || document.hidden) {
			step(1);
			done?.();
			return;
		}
		let start = 0;
		const frame = (now: number) => {
			start ||= now;
			const t = Math.min(1, (now - start) / DURATION);
			step(1 - (1 - t) ** 3);
			if (t < 1) gliding = requestAnimationFrame(frame);
			else done?.();
		};
		gliding = requestAnimationFrame(frame);
	}

	const linkOf = (id: string) => svg?.querySelector<SVGAElement>(`[data-id="${CSS.escape(id)}"]`);

	// A new selection or a new size gives a new scene. The nodes glide from where they are on the screen.
	let shown: string | undefined;
	$effect(() => {
		if (!scene) return;
		const [target, view, selected] = [scene, startView, focus?.node.id ?? ''];
		untrack(() => {
			const before = drawn;
			const old = camera;
			const first = shown === undefined;
			const same = shown === selected;
			shown = selected;
			if (selected) current = selected;
			else if (!target.placed.some((p) => p.id === current)) current = target.placed[0]?.id ?? '';
			const settled = target.placed.map((item): Drawn => ({ ...item, s: 1, o: 1, item }));
			if (first || same) {
				cancelAnimationFrame(gliding);
				camera = view;
				drawn = settled;
				progress = 1;
				return;
			}
			/** The same place on the screen, seen with the new camera. */
			const carry = (d: Drawn): Box & { s: number } => ({
				x: (d.x * old.k + old.x - view.x) / view.k,
				y: (d.y * old.k + old.y - view.y) / view.k,
				w: (d.w * old.k) / view.k,
				h: (d.h * old.k) / view.k,
				s: (d.s * old.k) / view.k
			});
			const from = new Map(before.map((d) => [d.item.id, carry(d)]));
			const kept = new Set(target.placed.map((p) => p.id));
			const leaving = before.filter((d) => !kept.has(d.item.id));
			const source = from.get(selected);
			const hadFocus = Boolean(svg?.contains(document.activeElement));
			camera = view;
			glide(
				(t) => {
					progress = t;
					// The browser drops the focus when a node takes another place in the document.
					if (hadFocus && document.activeElement === document.body)
						tick().then(() => linkOf(current)?.focus({ preventScroll: true }));
					drawn = [
						...leaving.map((d) => ({
							...from.get(d.item.id)!,
							o: Math.max(0, 1 - 3 * t),
							item: d.item
						})),
						...settled.map((d) => {
							const start = from.get(d.item.id);
							// A node that was not there grows out of the selected one.
							const a = start ?? { ...d, x: source?.x ?? d.x, y: source?.y ?? d.y };
							return {
								item: d.item,
								x: mix(a.x, d.x, t),
								y: mix(a.y, d.y, t),
								w: mix(a.w, d.w, t),
								h: mix(a.h, d.h, t),
								s: mix(a.s, 1, t),
								o: start ? 1 : t
							};
						})
					];
				},
				() => {
					drawn = settled;
				}
			);
		});
	});
	$effect(() => () => cancelAnimationFrame(gliding));

	function look(to: Camera, smooth = true) {
		// A change of the scene owns the animation until it ends.
		if (!scene || progress < 1) return;
		const target = limit(to, scene.bounds, width, height);
		if (!smooth) {
			cancelAnimationFrame(gliding);
			camera = target;
			return;
		}
		const from = camera;
		glide((t) => {
			camera = {
				x: mix(from.x, target.x, t),
				y: mix(from.y, target.y, t),
				k: mix(from.k, target.k, t)
			};
		});
	}
	const zoom = (factor: number) => look(zoomAt(camera, factor, width / 2, height / 2));
	const openRegion = (region: number) => {
		const box = scene?.regions[region];
		if (box) look(fit(box, width, height, 1));
	};

	// --- Touch, mouse and trackpad ---

	const fingers = new Map<number, { x: number; y: number }>();
	let travelled = 0;
	let touch = false;
	const point = (event: PointerEvent | WheelEvent) => {
		const box = svg!.getBoundingClientRect();
		return { x: event.clientX - box.left, y: event.clientY - box.top };
	};
	function down(event: PointerEvent) {
		if (event.button !== 0) return;
		touch = event.pointerType === 'touch';
		if (!fingers.size) travelled = 0;
		fingers.set(event.pointerId, point(event));
	}
	function move(event: PointerEvent) {
		const before = fingers.get(event.pointerId);
		if (!before) return;
		const now = point(event);
		const other = [...fingers].find(([id]) => id !== event.pointerId)?.[1];
		travelled += Math.hypot(now.x - before.x, now.y - before.y);
		fingers.set(event.pointerId, now);
		if (travelled < 5) return;
		// Only now, because a captured pointer sends its click to the map and not to the node.
		if (!svg!.hasPointerCapture(event.pointerId)) svg!.setPointerCapture(event.pointerId);
		const [dx, dy] = [now.x - before.x, now.y - before.y];
		// One finger scrolls the page up and down, so it moves the map only sideways. Two fingers move it freely.
		if (!other) return look({ ...camera, x: camera.x + dx, y: camera.y + (touch ? 0 : dy) }, false);
		const spread = (p: typeof now) => Math.max(20, Math.hypot(p.x - other.x, p.y - other.y));
		const middle = { x: (now.x + other.x) / 2, y: (now.y + other.y) / 2 };
		const zoomed = zoomAt(camera, spread(now) / spread(before), middle.x, middle.y);
		look({ ...zoomed, x: zoomed.x + dx / 2, y: zoomed.y + dy / 2 }, false);
	}
	const up = (event: PointerEvent) => fingers.delete(event.pointerId);

	function wheel(event: WheelEvent) {
		// A pinch on a trackpad arrives as a wheel event with ctrlKey.
		if (event.ctrlKey || event.metaKey) {
			event.preventDefault();
			const at = point(event);
			const step = Math.max(-60, Math.min(60, event.deltaY));
			look(zoomAt(camera, Math.exp(-step * 0.01), at.x, at.y), false);
			return;
		}
		const before = camera;
		look({ ...camera, x: camera.x - event.deltaX, y: camera.y - event.deltaY }, false);
		// At the edge of the map the page scrolls on.
		if (Math.abs(camera.x - before.x) + Math.abs(camera.y - before.y) > 0.5) event.preventDefault();
	}
	const over = (event: PointerEvent) => {
		if (event.pointerType === 'touch' || fingers.size) return;
		light((event.target as Element).closest('[data-id]')?.getAttribute('data-id') ?? '');
	};
	function click(event: MouseEvent) {
		if (travelled >= 5) {
			event.preventDefault();
			event.stopPropagation();
			travelled = 0;
			return;
		}
		const target = event.target as Element;
		const id = target.closest('[data-id]')?.getAttribute('data-id') ?? '';
		// The first tap shows the connections, the second one opens the node. A key press has no pointer.
		if (!focus && touch && event.detail !== 0 && readable && id !== lit) {
			event.preventDefault();
			event.stopPropagation();
			light(id, true);
			return;
		}
		const region = target.closest('[data-region]')?.getAttribute('data-region');
		if (!region) return;
		// A node without a readable label opens its region first. A key press has no pointer and opens the node.
		if (target.closest('a') && (readable || event.detail === 0)) return;
		event.preventDefault();
		event.stopPropagation();
		openRegion(Number(region));
	}

	// --- Keyboard ---

	const DIRECTIONS: Record<string, Direction> = {
		ArrowUp: 'up',
		ArrowDown: 'down',
		ArrowLeft: 'left',
		ArrowRight: 'right'
	};
	const STEPS = { up: [0, 80], down: [0, -80], left: [80, 0], right: [-80, 0] } as const;
	function press(event: KeyboardEvent) {
		const { key } = event;
		if (!scene || event.ctrlKey || event.metaKey || event.altKey) return;
		const direction = DIRECTIONS[key];
		if (direction && event.shiftKey) {
			const [dx, dy] = STEPS[direction];
			look({ ...camera, x: camera.x + dx, y: camera.y + dy }, false);
		} else if (direction) {
			const from = scene.placed.find((p) => p.id === current) ?? scene.placed[0];
			const to = from && scene.placed[next(scene.placed, from, direction)];
			if (to) linkOf(to.id)?.focus({ preventScroll: true });
		} else if (key === '+' || key === '=') zoom(1.4);
		else if (key === '-') zoom(1 / 1.4);
		else if (key === '0') look(wholeView);
		else if (key === 'Escape' && !focus && lit) light('');
		else if (key === 'Escape' && focus) goto(hrefOf(), { reset: false });
		else return;
		event.preventDefault();
	}
	/** The keyboard never puts the focus on something outside the view. */
	function focused(event: FocusEvent) {
		const node = event.target as Element;
		const item = scene?.placed.find((p) => p.id === node.getAttribute('data-id'));
		if (!item || !node.matches(':focus-visible')) return;
		current = item.id;
		light(item.id);
		look(reveal(camera, item, width, height));
	}

	/** Attached by hand: the wheel must be able to stop the page, and the click must come before the link. */
	function controls(node: SVGSVGElement) {
		const stop = new AbortController();
		const { signal } = stop;
		node.addEventListener('wheel', wheel, { passive: false, signal });
		node.addEventListener('click', click, { capture: true, signal });
		node.addEventListener('pointerdown', down, { signal });
		node.addEventListener('pointermove', move, { signal });
		node.addEventListener('pointerover', over, { signal });
		node.addEventListener('pointerleave', () => !tapped && light(''), { signal });
		// Later, because a node also loses the focus while the map is being redrawn.
		const left = () => !tapped && !node.contains(document.activeElement) && light('');
		node.addEventListener('focusout', () => setTimeout(left), { signal });
		// Two fingers belong to the map. Without this the browser would scroll the page with them.
		node.addEventListener('touchmove', (event) => event.touches.length > 1 && event.preventDefault(), {
			passive: false,
			signal
		});
		for (const end of ['pointerup', 'pointercancel', 'lostpointercapture'] as const)
			node.addEventListener(end, up, { signal });
		node.addEventListener('dragstart', (event) => event.preventDefault(), { signal });
		node.addEventListener('keydown', press, { signal });
		node.addEventListener('focusin', focused, { signal });
		return () => stop.abort();
	}
	const describe = ({ node }: Placed) =>
		[
			node.label,
			node.kind === 'mac' ? '' : node.kind,
			node.detail,
			'version' in node && node.version ? String(node.version) : '',
			'uses' in node && node.kind === 'technology' && node.uses
				? `used in ${node.uses} ${node.uses === 1 ? 'project' : 'projects'}`
				: '',
			node.findings ? `${node.findings} open ${node.findings === 1 ? 'finding' : 'findings'}` : '',
			'updates' in node && Number(node.updates) > 0
				? `${node.updates} security ${node.updates === 1 ? 'update' : 'updates'}`
				: '',
			'decisions' in node && Number(node.decisions) > 0
				? `${node.decisions} open ${node.decisions === 1 ? 'decision' : 'decisions'}`
				: '',
			node.urgent ? 'urgent' : ''
		]
			.filter(Boolean)
			.join(', ');
	/** The title of a region keeps its size on the screen, so it can be read at every zoom. */
	const titleSize = $derived(focus ? 13 : Math.min(26, Math.max(14, 13 / camera.k)));
</script>

<div
	class={['map', { narrow }]}
	bind:clientWidth={width}
	bind:clientHeight={stageHeight}
	style:max-height={!narrow && focus && scene ? `max(18rem, ${naturalHeight(scene, width)}px)` : undefined}
>
	{#if scene}
		<svg
			bind:this={svg}
			{@attach controls}
			{width}
			{height}
			role="group"
			aria-label={focus ? `${focus.node.label} and what it connects to` : 'Map of projects and tools'}
			aria-describedby="map-help"
			data-sveltekit-reset="false"
		>
			<g transform="translate({camera.x} {camera.y}) scale({camera.k})">
				<g class="lines" opacity={Math.max(0, progress * 4 - 3)}>
					{#each scene.lines as line (line.id)}
						<path d={line.d} class={{ inferred: line.inferred }} />
					{/each}
				</g>
				<g class="lit">
					{#each litLines as line (line.id)}<path d={line.d} />{/each}
				</g>
				<g class="titles" opacity={Math.max(0, progress * 4 - 3)}>
					{#each scene.titles as title (`${title.region} ${title.text}`)}
						<g data-region={focus ? undefined : title.region} class={{ region: !focus }}>
							{#if !focus}<rect x={title.x} y={title.y - 8} width={title.w} height="38" />{/if}
							<text x={title.x + 1} y={title.y + 20} font-size={titleSize}
								>{fitText(title.text, title.w - (title.more ? 60 : 0), titleSize)}{#if title.more}<tspan
										class="more">&nbsp;· {title.more} more</tspan
									>{/if}</text
							>
						</g>
					{/each}
				</g>
				{#each drawn as { item, x, y, w, h, s, o } (item.id)}
					<g transform="translate({x} {y})" opacity={o}>
						<a
							href={hrefOf(item.id)}
							class={[item.role, { urgent: item.node.urgent, dim: isDim(item.id), lit: item.id === lit }]}
							data-id={item.id}
							data-region={item.region < 0 ? undefined : item.region}
							tabindex={item.id === current ? 0 : -1}
							aria-label={describe(item)}
							aria-current={item.role === 'centre' ? 'true' : undefined}
						>
							<title>{describe(item)}</title>
							<rect width={w} height={h} rx={item.detail ? 12 : 9} />
							{#if camera.k * s >= READABLE}
								<g transform="translate({item.detail ? 14 : 10} {h / 2}) scale({s})">
									{#if hasAlert(item.node)}<circle cx="3.5" cy={item.detail ? -9 : 0} r="3.5" />{/if}
									<text x={hasAlert(item.node) ? 13 : 0} y={item.detail ? -4 : item.font * 0.35} font-size={item.font}
										>{item.label}{#if item.count}<tspan class="uses" dx="6" font-size="12">{item.count}</tspan>{/if}</text
									>
									{#if item.detail}<text class="detail" y="14" font-size="12">{item.detail}</text>{/if}
								</g>
							{:else if hasAlert(item.node)}
								<circle cx={h / 2} cy={h / 2} r={h / 5} />
							{/if}
						</a>
					</g>
				{/each}
			</g>
		</svg>
		{#if focus}
			<a class="button whole" href={hrefOf()} data-sveltekit-reset="false">Whole map</a>
		{/if}
		<div class="tools">
			{#if moved}
				<button class="button icon" onclick={() => look(wholeView)} aria-label="Show everything">
					<svg viewBox="0 0 24 24" aria-hidden="true"
						><path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5" /></svg
					>
				</button>
			{/if}
			<button class="button icon" onclick={() => zoom(1 / 1.5)} aria-label="Zoom out">
				<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 12h14" /></svg>
			</button>
			<button class="button icon" onclick={() => zoom(1.5)} aria-label="Zoom in">
				<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 12h14M12 5v14" /></svg>
			</button>
		</div>
	{/if}
	{#if tapped && litNode}
		<p class="opened" role="status">
			<span><strong>{litNode.label}</strong> <span class="muted">{connected.length ? someOf(connected) : 'No connections'}</span></span>
			<a class="button primary" href={hrefOf(litNode.id)}>Open</a>
		</p>
	{/if}
	<p id="map-help" class="visually-hidden">
		The arrow keys go to the next item and show what it connects to. Return opens it. Shift and an arrow key move the map. Plus and
		minus zoom, 0 shows everything, Escape goes back to the overview. The text on this page has the same
		content.
	</p>
</div>

<style>
	.map {
		position: relative;
		height: clamp(21rem, 62dvh, 46rem);
		border-radius: var(--radius);
		background: var(--card);
		box-shadow: var(--raise);
		overflow: hidden;
	}
	@media (width >= 68rem) {
		.map {
			height: clamp(26rem, calc(100dvh - 12.5rem), 60rem);
		}
	}
	.map.narrow {
		height: auto;
		min-height: 21rem;
	}
	.map > svg {
		display: block;
		/* One finger scrolls the page. Two fingers are for the map. */
		touch-action: pan-y;
		cursor: grab;
		-webkit-user-select: none;
		user-select: none;
	}
	.map > svg:active {
		cursor: grabbing;
	}
	.lines path {
		fill: none;
		stroke: var(--control-line);
		stroke-opacity: 0.55;
		stroke-width: 1.25;
	}
	.lines .inferred {
		stroke-dasharray: 4 4;
	}
	.titles text {
		fill: var(--muted);
		font-weight: 600;
	}
	.titles .more {
		font-weight: 400;
	}
	.region {
		cursor: zoom-in;
	}
	.region rect {
		fill: transparent;
	}
	svg a {
		cursor: pointer;
		outline: none;
		text-decoration: none;
	}
	svg a {
		transition: opacity var(--quick);
	}
	svg a.dim {
		opacity: 0.22;
	}
	svg a rect {
		fill: var(--bg);
	}
	/* The projects are the anchor. What they are built with has no box until it matters. */
	svg a.project text {
		font-weight: 640;
	}
	svg a.overview rect {
		fill: transparent;
	}
	svg a .uses {
		fill: var(--muted);
		font-weight: 450;
	}
	svg a.lit rect {
		fill: var(--accent);
	}
	svg a.lit :is(text, .uses, circle) {
		fill: var(--on-accent);
	}
	.lit path {
		fill: none;
		stroke: var(--accent);
		stroke-opacity: 0.6;
		stroke-width: 1.25;
	}
	.opened > span {
		display: grid;
		min-width: 0;
		font-size: 0.875rem;
		line-height: 1.35;
	}
	.opened {
		position: fixed;
		z-index: 1;
		inset: auto var(--gutter) calc(var(--bar, 0px) + 0.75rem);
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 1rem;
		padding: 0.5rem 0.5rem 0.5rem 1rem;
		border-radius: var(--radius);
		background: var(--glass-strong);
		-webkit-backdrop-filter: blur(1.5rem) saturate(1.7);
		backdrop-filter: blur(1.5rem) saturate(1.7);
		box-shadow: var(--shadow);
	}
	svg a text {
		fill: var(--text);
		font-weight: 520;
	}
	svg a .detail {
		fill: var(--muted);
		font-weight: 400;
	}
	svg a circle {
		fill: var(--warn);
	}
	svg a.urgent circle {
		fill: var(--danger);
	}
	svg a.centre rect {
		fill: var(--accent);
	}
	svg a.centre :is(text, .detail, circle) {
		fill: var(--on-accent);
	}
	@media (hover: hover) {
		svg a:not(.centre, .lit):hover rect {
			fill: var(--accent-soft);
		}
	}
	svg a:focus-visible rect {
		stroke: var(--accent);
		stroke-width: 2.5;
	}
	svg a.centre:focus-visible rect {
		stroke: var(--text);
	}
	.whole {
		position: absolute;
		left: 0.5rem;
		bottom: 0.5rem;
		background: var(--glass-strong);
		-webkit-backdrop-filter: blur(1.5rem) saturate(1.7);
		backdrop-filter: blur(1.5rem) saturate(1.7);
		box-shadow: var(--shadow);
	}
	.tools {
		position: absolute;
		right: 0.5rem;
		bottom: 0.5rem;
		display: flex;
		border-radius: var(--radius-small);
		background: var(--glass-strong);
		-webkit-backdrop-filter: blur(1.5rem) saturate(1.7);
		backdrop-filter: blur(1.5rem) saturate(1.7);
		box-shadow: var(--shadow);
	}
</style>
